-- nr-toggle.lua -- Full runtime control, zero-overlap hotkeys, and reactive
-- RMB context-menu state for DLSS 5 Neural Render, VSR, TrueHDR, and VFG.
-- Modelled after NeuralScreen (https://github.com/perseval-BLR/NeuralScreen).

local mp    = _G.mp or require "mp"
local msg   = require "mp.msg"
local utils = require "mp.utils"

local IS_WIN  = package.config:sub(1, 1) == "\\"
local DIR_SEP = IS_WIN and "\\" or "/"
local HOME    = IS_WIN
    and (os.getenv("USERPROFILE") or os.getenv("HOME") or "")
    or  (os.getenv("HOME") or "")
local STATE   = IS_WIN
    and ((os.getenv("LOCALAPPDATA") or (HOME ~= "" and (HOME .. "\\AppData\\Local") or ".")) .. "\\mpv-ai-nr")
    or  ((os.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")) .. "/mpv-ai-nr")
local USERS   = STATE .. DIR_SEP .. "users"
local PID     = tostring(utils.getpid())

-- Active state (default 2 passes matches vf_dlssnr.c and preserves sdr16Multipass).
local nr_on = false
local current_passes = 2
local want_on = false
local want_passes = 2
local want_force_stop = false
local in_flight = false
local helper_started = false
local users_dir_ready = false
local poll_timer = nil
local last_cmd = -10
local cached_shm_path = nil
local cached_helper_path = nil
local cached_vf = nil

local PROFILES        = { "faithful", "natural", "cinematic", "extreme" }
local SCALES          = { 0.25, 0.50, 0.65, 0.75, 1.00 }
local SKINS           = { -1.0, 0.0, 0.5, 1.0, 1.5, 2.0 }
local VSR_SCALES      = { "auto", "4/3", "1.5", "2", "off" }
local VSR_VALID_SCALE = { off = true, auto = true, ["4/3"] = true, ["1.5"] = true, ["2"] = true, ["3"] = true, ["4"] = true }
local VSR_MODES       = { "standard", "high-bitrate", "streaming", "denoise", "deblur" }
local VSR_VALID_MODE  = { standard = true, ["high-bitrate"] = true, streaming = true, denoise = true, deblur = true }
local VSR_VALID_QUAL  = { low = true, medium = true, high = true, ultra = true }
local TRUEHDR_LUMS    = { 400, 630, 800, 1000, 1500, 2000 }
local VFG_FPS_STEPS   = { "auto", "2", "3", "4", "6", "8" }
local VFG_VALID_FPS   = { off = true, auto = true, ["2"] = true, ["3"] = true, ["4"] = true, ["6"] = true, ["8"] = true }

local PROFILE_DEFS = {
    faithful  = { intensity = 0.70, localtone = 0.25, localstructure = 0.75, skin = -1.0, automask = 1, sharpness = 0.0 },
    natural   = { intensity = 1.00, localtone = 0.50, localstructure = 1.00, skin = -1.0, automask = 1, sharpness = 0.0 },
    cinematic = { intensity = 1.00, localtone = 0.90, localstructure = 1.50, skin =  1.0, automask = 1, sharpness = 0.0 },
    extreme   = { intensity = 1.00, localtone = 1.50, localstructure = 1.50, skin =  1.5, automask = 1, sharpness = 0.0 },
}

local SHM_MAGIC          = 0x32524E47
local SHM_VERSION        = 20
local SHM_HELPER_RUNNING = 4
local HELPER_POLL_SEC    = 0.1
local HELPER_WAIT_MAX    = 15.0

local seek_timer = nil
local function refresh_if_paused()
    if mp.get_property_bool("pause") then
        if seek_timer then seek_timer:kill() end
        seek_timer = mp.add_timeout(0.03, function()
            seek_timer = nil
            if mp.get_property_bool("pause") then
                mp.commandv("seek", "0", "relative+exact")
            end
        end)
    end
end

local state = {
    profile        = "cinematic",
    work_scale     = 0.50,
    intensity      = 1.00,
    localtone      = 0.90,
    localstructure = 1.50,
    skin           = 1.0,
    sharpness      = 0.00,
    automask       = 1,
    vsr_scale      = "off",
    vsr_mode       = "standard",
    vsr_quality    = "high",
    vsr_strength   = 1.00,
    truehdr_on     = false,
    truehdr_lum    = 630,
    vfg            = "off",
    vfg_automax    = 5,
    vfg_autocap    = 0,
    vfg_scenecut   = false,
}

-- Dirty-checked ASS OSD overlay card (vo_gpu_next caches pl_tex by change_id).
local ass_overlay = nil
local ass_timer = nil
local ass_visible = false
local ass_last_data = nil

local function hide_osd_card()
    if ass_timer then
        ass_timer:kill()
        ass_timer = nil
    end
    if ass_overlay and ass_visible then
        ass_overlay:remove()
    end
    ass_visible = false
    ass_last_data = nil
end

local function ass_escape(s)
    return (tostring(s):gsub("\\", "\\\\"):gsub("{", "\\{"):gsub("}", "\\}"):gsub("\n", "\\N"))
end

local function osd(text, secs)
    local dur = secs
    if dur == nil then dur = 2.5 end
    if type(mp.create_osd_overlay) == "function" then
        if not ass_overlay then
            ass_overlay = mp.create_osd_overlay("ass-events")
        end
        if ass_overlay then
            local style = "{\\an7\\pos(24,24)\\fs18\\bord2\\shad1\\1c&HFFFFFF&\\3c&H141414&\\4c&H80000000&}"
            local new_data = style .. ass_escape(text)
            if not ass_visible or ass_last_data ~= new_data then
                ass_overlay.data = new_data
                ass_overlay:update()
                ass_visible = true
                ass_last_data = new_data
            end
            if ass_timer then ass_timer:kill(); ass_timer = nil end
            if dur > 0 then
                ass_timer = mp.add_timeout(dur, hide_osd_card)
            end
            return
        end
    end
    mp.osd_message(text, dur)
end

local function file_exists(path)
    local f = io.open(path, "r")
    if f then
        f:close()
        return true
    end
    return false
end

local function read_all(path)
    local f = io.open(path, "r")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

-- Lazy helper resolution: zero filesystem / subprocess probes at mpv startup.
local function resolve_helper_path()
    local env_h = os.getenv("DLSSNR_HELPER")
    if env_h and env_h ~= "" then return env_h end
    if not IS_WIN then
        return HOME .. "/.local/bin/dlssnr-helper"
    end
    local cands = {}
    if mp.find_config_file then
        for _, name in ipairs({ "dlssnr-helper.exe", "dlssnr-helper.cmd", "dlssnr_helper.exe" }) do
            local p = mp.find_config_file(name)
            if p and p ~= "" then cands[#cands + 1] = p end
        end
    end
    if mp.command_native then
        for _, name in ipairs({ "~~/dlssnr-helper.exe", "~~/dlssnr-helper.cmd", "~~/dlssnr_helper.exe" }) do
            local p = mp.command_native({ "expand-path", name })
            if type(p) == "string" and p ~= "" and p ~= name then cands[#cands + 1] = p end
        end
    end
    local localapp = os.getenv("LOCALAPPDATA")
    if localapp and localapp ~= "" then
        cands[#cands + 1] = localapp .. "\\dlssnr\\dlssnr-helper.exe"
        cands[#cands + 1] = localapp .. "\\dlssnr\\dlssnr-helper.cmd"
        cands[#cands + 1] = localapp .. "\\dlssnr\\dlssnr_helper.exe"
    end
    if HOME ~= "" then
        cands[#cands + 1] = HOME .. "\\.local\\bin\\dlssnr-helper.exe"
        cands[#cands + 1] = HOME .. "\\.local\\bin\\dlssnr-helper.cmd"
        cands[#cands + 1] = HOME .. "\\.local\\bin\\dlssnr_helper.exe"
    end
    for _, p in ipairs(cands) do
        if file_exists(p) then return p end
    end
    if localapp and localapp ~= "" then
        return localapp .. "\\dlssnr\\dlssnr-helper.exe"
    end
    return HOME .. "\\.local\\bin\\dlssnr-helper.exe"
end

local function get_helper()
    if not cached_helper_path then
        cached_helper_path = resolve_helper_path()
    end
    return cached_helper_path
end

local function write_all(path, text)
    local f = io.open(path, "w")
    if not f then return false end
    f:write(text or "")
    f:close()
    return true
end

local function ensure_users_dir()
    if users_dir_ready then return end
    if mp.command_native then
        mp.command_native({
            name          = "subprocess",
            args          = IS_WIN
                and { "cmd", "/d", "/c", 'if not exist "' .. USERS .. '" mkdir "' .. USERS .. '"' }
                or  { "mkdir", "-p", USERS },
            playback_only = false,
        })
    end
    users_dir_ready = true
end

local function is_me(pid)
    return tostring(tonumber(pid) or pid) == PID
end

local function linux_mpv_pid_alive(pid_str)
    local comm = read_all("/proc/" .. pid_str .. "/comm")
    if not comm then return false end
    return comm:lower():find("mpv", 1, true) ~= nil
end

-- Batched Win32 tasklist snapshot (1 subprocess instead of N, validates image name).
local function win32_live_mpv_pids()
    local live = {}
    if not mp.command_native then return live end
    local res = mp.command_native({
        name           = "subprocess",
        args           = { "tasklist", "/FO", "CSV", "/NH" },
        playback_only  = false,
        capture_stdout = true,
        capture_stderr = false,
    })
    if not res or res.status ~= 0 or type(res.stdout) ~= "string" then
        return live
    end
    for line in res.stdout:gmatch("[^\r\n]+") do
        local img, pid = line:match('^"([^"]+)","(%d+)"')
        if img and pid and img:lower():find("mpv", 1, true) then
            live[pid] = true
        end
    end
    return live
end

local function mark_active()
    ensure_users_dir()
    write_all(USERS .. DIR_SEP .. PID, "")
end

local function unmark_active()
    os.remove(USERS .. DIR_SEP .. PID)
end

local function other_users()
    local entries = utils.readdir(USERS)
    if not entries or #entries == 0 then return 0 end
    local win_live = IS_WIN and win32_live_mpv_pids() or nil
    local count = 0
    for _, name in ipairs(entries) do
        local pid = name:match("^(%d+)$")
        if pid and not is_me(pid) then
            local alive = IS_WIN and (win_live ~= nil and win_live[pid] == true)
                or linux_mpv_pid_alive(pid)
            if alive then
                count = count + 1
            else
                os.remove(USERS .. DIR_SEP .. name)
            end
        end
    end
    return count
end

-- ── Filter lookup & reactive RMB context-menu state publication ───────────

local function current_vf_list()
    if cached_vf ~= nil then return cached_vf end
    cached_vf = mp.get_property_native("vf") or {}
    return cached_vf
end

local function find_filter(label, name)
    for _, f in ipairs(current_vf_list()) do
        if f.enabled ~= false and (f.label == label or (name and f.name == name)) then
            return f
        end
    end
    return nil
end

local function find_dlssnr()  return find_filter("dlssnr", "dlssnr") end
local function find_vsr()     return find_filter("vsr", "vsr") end
local function find_truehdr() return find_filter("truehdr", "truehdr") end
local function find_vfg()     return find_filter("vfg", "vfg") end

local function filter_label(entry, fallback)
    if entry and type(entry.label) == "string" and entry.label ~= "" then
        return entry.label
    end
    if entry and type(entry.name) == "string" and entry.name ~= "" then
        return entry.name
    end
    return fallback
end

local function publish_menu_state()
    if type(mp.set_property_native) ~= "function" then return end
    mp.set_property_native("user-data/ai/loaded", true)
    mp.set_property_native("user-data/ai/nr", {
        ["has-dlssnr"]     = find_dlssnr() ~= nil,
        ["has-vsr"]        = find_vsr() ~= nil,
        ["has-truehdr"]    = find_truehdr() ~= nil,
        ["has-vfg"]        = find_vfg() ~= nil,
        ["on"]             = nr_on or want_on,
        ["in-flight"]      = in_flight,
        ["active-passes"]  = (nr_on or want_on) and (want_on and want_passes or current_passes) or 0,
        ["profile"]        = state.profile,
        ["work-scale-pct"] = math.floor(state.work_scale * 100 + 0.5),
        ["automask"]       = state.automask == 1,
        ["skin-off"]       = state.skin < 0,
        ["vsr-scale"]      = state.vsr_scale,
        ["vsr-mode"]       = state.vsr_mode,
        ["vsr-quality"]    = state.vsr_quality,
        ["vsr-strength"]   = math.floor(state.vsr_strength * 100 + 0.5),
        ["truehdr-on"]     = state.truehdr_on,
        ["truehdr-lum"]    = state.truehdr_lum,
        ["vfg-fps"]        = state.vfg,
        ["vfg-automax"]    = state.vfg_automax,
        ["vfg-autocap"]    = state.vfg_autocap,
        ["vfg-scenecut"]   = state.vfg_scenecut,
    })
end

local last_vf_sig = nil

local function vf_signature(list)
    local parts = {}
    for _, f in ipairs(list or {}) do
        local key = f.label or f.name
        if key == "dlssnr" or f.name == "dlssnr"
            or key == "vsr" or f.name == "vsr"
            or key == "truehdr" or f.name == "truehdr"
            or key == "vfg" or f.name == "vfg" then
            local p = f.params or {}
            parts[#parts + 1] = string.format("%s:%s:%s:%s:%s:%s:%s:%s:%s:%s",
                tostring(key),
                tostring(f.enabled),
                tostring(p.passes),
                tostring(p.profile),
                tostring(p.scale),
                tostring(p.mode),
                tostring(p.enable),
                tostring(p.luminance),
                tostring(p.fps),
                tostring(p["auto-max"]) .. "/" .. tostring(p["auto-cap"]) .. "/" .. tostring(p["scene-cut"]))
        end
    end
    return table.concat(parts, "|")
end

local function parse_bool_param(v, default)
    if v == nil then return default end
    local s = tostring(v):lower()
    if s == "yes" or s == "true" or s == "1" then return true end
    if s == "no" or s == "false" or s == "0" then return false end
    return default
end

-- Hydrate Lua state from the live vf property ONLY on startup or when the
-- vf filter declaration itself changed (never clobbering live vf-command state).
local function hydrate_from_vf(vf, force)
    local list = vf or mp.get_property_native("vf") or {}
    cached_vf = list
    local sig = vf_signature(list)
    if not force and sig == last_vf_sig then return end
    last_vf_sig = sig
    local found_vsr = nil
    local found_truehdr = nil
    local found_vfg = nil
    for _, f in ipairs(list) do
        if f.enabled ~= false then
            if f.label == "dlssnr" or f.name == "dlssnr" then
                local params = f.params or {}
                local p = tonumber(params.passes)
                if p ~= nil then
                    if p > 0 then
                        nr_on = true
                        want_on = true
                        current_passes = math.floor(p)
                        want_passes = current_passes
                    elseif not in_flight then
                        nr_on = false
                        want_on = false
                    end
                end
                if params.profile and PROFILE_DEFS[params.profile:lower()] then
                    local pr = params.profile:lower()
                    local def = PROFILE_DEFS[pr]
                    state.profile = pr
                    state.intensity = def.intensity
                    state.localtone = def.localtone
                    state.localstructure = def.localstructure
                    state.skin = def.skin
                    state.sharpness = def.sharpness
                    state.automask = def.automask
                end
                if tonumber(params.work_scale) then state.work_scale = tonumber(params.work_scale) end
                if tonumber(params.intensity) then state.intensity = tonumber(params.intensity) end
                if tonumber(params.localtone) then state.localtone = tonumber(params.localtone) end
                if tonumber(params.localstructure) then state.localstructure = tonumber(params.localstructure) end
                if tonumber(params.skin) then state.skin = tonumber(params.skin) end
                if tonumber(params.sharpness) then state.sharpness = tonumber(params.sharpness) end
                if tonumber(params.automask) then state.automask = tonumber(params.automask) ~= 0 and 1 or 0 end
            elseif f.label == "vsr" or f.name == "vsr" then
                found_vsr = f
            elseif f.label == "truehdr" or f.name == "truehdr" then
                found_truehdr = f
            elseif f.label == "vfg" or f.name == "vfg" then
                found_vfg = f
            end
        end
    end

    if found_vsr then
        local p = found_vsr.params or {}
        if p.scale ~= nil and p.scale ~= "" then
            local sc = tostring(p.scale):lower()
            state.vsr_scale = (sc == "-1") and "off" or sc
        else
            state.vsr_scale = "auto"
        end
        if p.mode and VSR_VALID_MODE[tostring(p.mode):lower()] then
            state.vsr_mode = tostring(p.mode):lower()
        end
        if p.quality and VSR_VALID_QUAL[tostring(p.quality):lower()] then
            state.vsr_quality = tostring(p.quality):lower()
        end
        local str = tonumber(p.strength)
        if str then
            state.vsr_strength = math.max(0.0, math.min(1.0, str))
        end
    else
        state.vsr_scale = "off"
    end

    if found_truehdr then
        local p = found_truehdr.params or {}
        state.truehdr_on = parse_bool_param(p.enable, false)
        local lum = tonumber(p.luminance)
        if lum then
            state.truehdr_lum = math.floor(math.max(400, math.min(2000, lum)) + 0.5)
        end
    else
        state.truehdr_on = false
    end

    if found_vfg then
        local p = found_vfg.params or {}
        local fps_param = p.fps
        if fps_param == "off" or fps_param == "-1" then
            state.vfg = "off"
        elseif fps_param ~= nil then
            state.vfg = tostring(fps_param)
        else
            state.vfg = "auto"
        end
        local amax = tonumber(p["auto-max"])
        if amax then state.vfg_automax = math.floor(amax + 0.5) end
        local acap = tonumber(p["auto-cap"])
        if acap then state.vfg_autocap = math.floor(acap + 0.5) end
        state.vfg_scenecut = parse_bool_param(p["scene-cut"], false)
    else
        state.vfg = "off"
    end

    publish_menu_state()
end

-- ── SHM path resolution & protocol validation ─────────────────────────────

local function read_u32le(s, off1)
    local b1, b2, b3, b4 = s:byte(off1, off1 + 3)
    if not b4 then return nil end
    return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

local function linux_uid()
    local status = read_all("/proc/self/status")
    if status then
        local uid = status:match("\nUid:%s*(%d+)") or status:match("^Uid:%s*(%d+)")
        if uid then return uid end
    end
    local uid = os.getenv("UID")
    if uid and uid ~= "" then return uid end
    local rt = os.getenv("XDG_RUNTIME_DIR") or ""
    uid = rt:match("/run/user/(%d+)$")
    if uid and uid ~= "" then return uid end
    if mp.command_native then
        local res = mp.command_native({
            name           = "subprocess",
            args           = { "id", "-u" },
            playback_only  = false,
            capture_stdout = true,
            capture_stderr = false,
        })
        if res and res.status == 0 and res.stdout then
            uid = res.stdout:match("(%d+)")
            if uid and uid ~= "" then return uid end
        end
    end
    return nil
end

local function resolve_shm_path()
    local f = find_dlssnr()
    if f and f.params and f.params.shm and f.params.shm ~= "" then
        cached_shm_path = f.params.shm
        return cached_shm_path
    end
    local env_shm = os.getenv("DLSSNR_SHM")
    if env_shm and env_shm ~= "" then
        cached_shm_path = env_shm
        return cached_shm_path
    end
    if cached_shm_path then return cached_shm_path end
    if IS_WIN then
        local base = os.getenv("LOCALAPPDATA") or os.getenv("TEMP") or os.getenv("TMP")
        if base and base ~= "" then
            cached_shm_path = base .. "\\dlssnr\\shm.bin"
            return cached_shm_path
        end
        return "dlssnr-shm.bin"
    end
    local uid = linux_uid()
    if uid and uid ~= "" then
        cached_shm_path = "/tmp/dlssnr-" .. uid .. "/shm.bin"
        return cached_shm_path
    end
    return nil
end

local function helper_shm_ready()
    local path = resolve_shm_path()
    if not path then return false end
    local f = io.open(path, "rb")
    if not f then return false end
    local hdr = f:read(180)
    f:close()
    if not hdr or #hdr < 180 then return false end
    local magic  = read_u32le(hdr, 1)
    local ver    = read_u32le(hdr, 5)
    local hstate = read_u32le(hdr, 177)
    return magic == SHM_MAGIC and ver == SHM_VERSION and hstate == SHM_HELPER_RUNNING
end

local function signal_shm_quit()
    local path = resolve_shm_path()
    if not path then return false end
    local f = io.open(path, "r+b")
    if not f then return false end
    local hdr = f:read(8)
    if not hdr or #hdr < 8 or read_u32le(hdr, 1) ~= SHM_MAGIC or read_u32le(hdr, 5) ~= SHM_VERSION then
        f:close()
        return false
    end
    f:seek("set", 28)   -- SHM_QUIT offset in vf_dlssnr.c
    f:write("\1\0\0\0")
    f:close()
    return true
end

local function is_raw_win_helper()
    return IS_WIN and get_helper():lower():match("dlssnr_helper%.exe$") ~= nil
end

local function build_helper_args(verb)
    local h = get_helper()
    if not IS_WIN then
        return { h, verb }
    end
    if is_raw_win_helper() then
        return { h }
    end
    if h:lower():match("%.cmd$") or h:lower():match("%.bat$") then
        return { "cmd", "/d", "/c", h, verb }
    end
    return { h, verb }
end

local function helper(verb, opts, cb)
    opts = opts or {}
    local capture = opts.capture == true
    if is_raw_win_helper() and verb == "stop" then
        local ok = signal_shm_quit()
        if cb then cb(ok, "") end
        return
    end
    local h = get_helper()
    local args = (IS_WIN or capture)
        and build_helper_args(verb)
        or  { "/bin/sh", "-c", 'exec "$0" "$1" >/dev/null 2>&1', h, verb }
    local t = {
        name           = "subprocess",
        args           = args,
        playback_only  = false,
        capture_stdout = capture,
        capture_stderr = capture,
        detach         = opts.detach == true,
    }
    if opts.detach then
        mp.command_native(t)
        if cb then cb(true) end
        return
    end
    mp.command_native_async(t, function(ok, res)
        local code = res and res.status or -1
        local out = ""
        if capture then
            out = (res and res.stdout or "") .. (res and res.stderr or "")
        end
        if cb then cb(ok and code == 0, out) end
    end)
end

local function send_vf_cmd(target_label, param, val, cb)
    mp.command_native_async(
        { "vf-command", target_label, param, tostring(val) },
        function(ok, _, err)
            if not ok then
                msg.warn("vf-command " .. target_label .. " " .. param .. " " .. tostring(val) .. ": " .. tostring(err))
            end
            if cb then cb(ok) end
        end
    )
end

local function send_dlssnr(param, val, cb)
    last_cmd = mp.get_time()
    send_vf_cmd(filter_label(find_dlssnr(), "dlssnr"), param, val, cb)
end

local function sync_all_settings()
    send_dlssnr("profile", state.profile)
    send_dlssnr("work_scale", state.work_scale)
    send_dlssnr("intensity", state.intensity)
    send_dlssnr("localtone", state.localtone)
    send_dlssnr("localstructure", state.localstructure)
    send_dlssnr("skin", state.skin)
    send_dlssnr("sharpness", state.sharpness)
    send_dlssnr("automask", state.automask)
end

local function stop_poll()
    if poll_timer then
        poll_timer:kill()
        poll_timer = nil
    end
end

local reconcile

local function apply_passes_and_sync()
    local applied = want_passes
    send_dlssnr("passes", applied, function()
        sync_all_settings()
        in_flight = false
        publish_menu_state()
        if not want_on or want_passes ~= applied then
            reconcile()
            return
        end
        osd(string.format("DLSS 5 NR: ON (%d pass%s)", applied, applied > 1 and "es" or ""))
        refresh_if_paused()
    end)
end

local function finish_enable()
    if not want_on then
        in_flight = false
        publish_menu_state()
        reconcile()
        return
    end
    if not find_dlssnr() then
        in_flight = false
        want_on = false
        nr_on = false
        unmark_active()
        publish_menu_state()
        osd("DLSS 5 NR: filter not in this chain (use mpv-ai)", 3)
        return
    end
    mark_active()
    nr_on = true
    publish_menu_state()
    apply_passes_and_sync()
end

reconcile = function()
    if in_flight then return end

    if want_on then
        if nr_on and helper_shm_ready() then
            in_flight = true
            publish_menu_state()
            apply_passes_and_sync()
            return
        end

        if helper_shm_ready() then
            in_flight = true
            publish_menu_state()
            finish_enable()
            return
        end

        in_flight = true
        helper_started = true
        publish_menu_state()
        osd("DLSS 5 NR: starting helper...", 0)
        helper("start", { capture = true }, function(ok, out)
            if not ok then
                in_flight = false
                helper_started = false
                if want_on then
                    want_on = false
                    nr_on = false
                    unmark_active()
                    publish_menu_state()
                    osd("DLSS 5 NR: helper failed to start", 3)
                    msg.error(out)
                else
                    publish_menu_state()
                    reconcile()
                end
                return
            end
            local parsed_shm = (out or ""):match("shm:%s*([^\r\n]+)")
            if parsed_shm and parsed_shm ~= "" then
                cached_shm_path = parsed_shm:gsub("%s+$", "")
            end
            if not want_on then
                in_flight = false
                publish_menu_state()
                reconcile()
                return
            end
            if helper_shm_ready() then
                finish_enable()
                return
            end
            local deadline = mp.get_time() + HELPER_WAIT_MAX
            stop_poll()
            poll_timer = mp.add_periodic_timer(HELPER_POLL_SEC, function()
                if not want_on then
                    stop_poll()
                    in_flight = false
                    publish_menu_state()
                    reconcile()
                    return
                end
                if helper_shm_ready() then
                    stop_poll()
                    finish_enable()
                    return
                end
                if mp.get_time() >= deadline then
                    stop_poll()
                    in_flight = false
                    want_on = false
                    nr_on = false
                    unmark_active()
                    publish_menu_state()
                    osd("DLSS 5 NR: helper timed out starting", 3)
                    msg.error("dlssnr-helper did not reach HELPER_RUNNING within " .. tostring(HELPER_WAIT_MAX) .. "s")
                end
            end)
        end)
        return
    end

    -- Target state is OFF.
    local was_active = nr_on or helper_started
    local force = want_force_stop
    want_force_stop = false
    nr_on = false
    unmark_active()
    if find_dlssnr() then
        send_dlssnr("passes", 0)
    end

    local others = other_users()
    if (was_active or force) and others == 0 then
        in_flight = true
        publish_menu_state()
        osd(force and "DLSS 5 NR: OFF (stopping helper)" or "DLSS 5 NR: OFF")
        refresh_if_paused()
        helper("stop", {}, function()
            in_flight = false
            helper_started = false
            publish_menu_state()
            if want_on or want_force_stop then
                reconcile()
            end
        end)
    else
        helper_started = false
        publish_menu_state()
        if others > 0 then
            osd("DLSS 5 NR: OFF (helper kept for another player)")
        else
            osd("DLSS 5 NR: OFF")
        end
        refresh_if_paused()
    end
end

local function enable(passes_target)
    local p = passes_target or current_passes
    if p <= 0 then p = 2 end
    current_passes = p

    if not find_dlssnr() then
        want_on = false
        publish_menu_state()
        osd("DLSS 5 NR: filter not in this chain (use mpv-ai)", 3)
        return
    end

    want_on = true
    want_passes = p
    want_force_stop = false
    publish_menu_state()
    reconcile()
end

local function disable(force_stop)
    want_on = false
    want_passes = 0
    if force_stop then
        want_force_stop = true
    end
    publish_menu_state()
    reconcile()
end

local function toggle()
    if nr_on or want_on then
        disable()
    else
        enable(current_passes)
    end
end

local function cycle_passes()
    if not (nr_on or want_on) then
        enable(1)
    elseif current_passes == 1 then
        enable(2)
    else
        disable()
    end
end

local function set_profile(name)
    local n = (name or ""):lower()
    local def = PROFILE_DEFS[n]
    if not def then
        osd("Unknown profile: " .. tostring(name), 2)
        return
    end
    state.profile = n
    state.intensity = def.intensity
    state.localtone = def.localtone
    state.localstructure = def.localstructure
    state.skin = def.skin
    state.sharpness = def.sharpness
    state.automask = def.automask
    if nr_on then
        sync_all_settings()
    end
    publish_menu_state()
    osd(string.format("DLSS 5 Profile: %s", state.profile:upper()))
    refresh_if_paused()
end

local function cycle_profile()
    local idx = 1
    for i, name in ipairs(PROFILES) do
        if name == state.profile then
            idx = i
            break
        end
    end
    idx = (idx % #PROFILES) + 1
    set_profile(PROFILES[idx])
end

local function adjust_work_scale(dir)
    local cur_idx = 2
    for i, s in ipairs(SCALES) do
        if math.abs(s - state.work_scale) < 0.01 then
            cur_idx = i
            break
        end
    end
    local new_idx = math.max(1, math.min(#SCALES, cur_idx + dir))
    state.work_scale = SCALES[new_idx]
    if nr_on then
        send_dlssnr("work_scale", state.work_scale)
    end
    publish_menu_state()
    local label = state.work_scale == 1.0 and "100% (Native)" or string.format("%d%% (Boost)", math.floor(state.work_scale * 100 + 0.5))
    osd(string.format("DLSS 5 Working Scale: %s", label))
    refresh_if_paused()
end

local function adjust_intensity(delta)
    state.intensity = math.max(0.0, math.min(1.0, state.intensity + delta))
    if nr_on then
        send_dlssnr("intensity", state.intensity)
    end
    publish_menu_state()
    osd(string.format("DLSS 5 Intensity: %.2f", state.intensity))
    refresh_if_paused()
end

local function adjust_localtone(delta)
    state.localtone = math.max(0.0, math.min(2.0, state.localtone + delta))
    if nr_on then
        send_dlssnr("localtone", state.localtone)
    end
    publish_menu_state()
    osd(string.format("DLSS 5 Local Tone: %.2f", state.localtone))
    refresh_if_paused()
end

local function adjust_localstructure(delta)
    state.localstructure = math.max(0.0, math.min(2.0, state.localstructure + delta))
    if nr_on then
        send_dlssnr("localstructure", state.localstructure)
    end
    publish_menu_state()
    osd(string.format("DLSS 5 Local Structure: %.2f", state.localstructure))
    refresh_if_paused()
end

local function adjust_sharpness(delta)
    state.sharpness = math.max(0.0, math.min(1.0, state.sharpness + delta))
    if nr_on then
        send_dlssnr("sharpness", state.sharpness)
    end
    publish_menu_state()
    osd(string.format("DLSS 5 Sharpness: %.2f", state.sharpness))
    refresh_if_paused()
end

local function cycle_skin()
    local idx = 1
    for i, s in ipairs(SKINS) do
        if math.abs(s - state.skin) < 0.01 then
            idx = i
            break
        end
    end
    idx = (idx % #SKINS) + 1
    state.skin = SKINS[idx]
    if nr_on then
        send_dlssnr("skin", state.skin)
    end
    publish_menu_state()
    local label = state.skin < 0 and "Auto (follow local structure)" or string.format("%.1f", state.skin)
    osd(string.format("DLSS 5 Skin Protection: %s", label))
    refresh_if_paused()
end

local function toggle_automask()
    state.automask = state.automask == 1 and 0 or 1
    if nr_on then
        send_dlssnr("automask", state.automask)
    end
    publish_menu_state()
    osd(string.format("DLSS 5 AutoMask (UI/Text): %s", state.automask == 1 and "ON" or "OFF"))
    refresh_if_paused()
end

-- ── VSR (Video Super Resolution) live control ─────────────────────────────

local function set_vsr_scale(val)
    local entry = find_vsr()
    if not entry then
        osd("VSR: filter not in chain (use mpv-ai)", 3)
        return
    end
    local sc = tostring(val or ""):lower()
    if not VSR_VALID_SCALE[sc] then
        osd("VSR scale: use off, auto, 4/3, 1.5, 2, 3, or 4", 3)
        return
    end
    state.vsr_scale = sc
    send_vf_cmd(filter_label(entry, "vsr"), "scale", sc)
    publish_menu_state()
    osd("VSR Scale: " .. sc:upper())
    refresh_if_paused()
end

local function cycle_vsr_scale()
    local idx = 0
    for i, v in ipairs(VSR_SCALES) do
        if v == state.vsr_scale then
            idx = i
            break
        end
    end
    set_vsr_scale(VSR_SCALES[(idx % #VSR_SCALES) + 1])
end

local function set_vsr_mode(val)
    local entry = find_vsr()
    if not entry then
        osd("VSR: filter not in chain (use mpv-ai)", 3)
        return
    end
    local mode = tostring(val or ""):lower()
    if not VSR_VALID_MODE[mode] then
        osd("VSR mode: use standard, high-bitrate, streaming, denoise, or deblur", 3)
        return
    end
    state.vsr_mode = mode
    send_vf_cmd(filter_label(entry, "vsr"), "mode", mode)
    publish_menu_state()
    osd("VSR Mode: " .. mode:upper())
    refresh_if_paused()
end

local function cycle_vsr_mode()
    local idx = 0
    for i, v in ipairs(VSR_MODES) do
        if v == state.vsr_mode then
            idx = i
            break
        end
    end
    set_vsr_mode(VSR_MODES[(idx % #VSR_MODES) + 1])
end

local function set_vsr_quality(val)
    local entry = find_vsr()
    if not entry then
        osd("VSR: filter not in chain (use mpv-ai)", 3)
        return
    end
    local q = tostring(val or ""):lower()
    if not VSR_VALID_QUAL[q] then
        osd("VSR quality: use low, medium, high, or ultra", 3)
        return
    end
    state.vsr_quality = q
    send_vf_cmd(filter_label(entry, "vsr"), "quality", q)
    publish_menu_state()
    osd("VSR Quality: " .. q:upper())
    refresh_if_paused()
end

local function set_vsr_strength(val)
    local entry = find_vsr()
    if not entry then
        osd("VSR: filter not in chain (use mpv-ai)", 3)
        return
    end
    local s = tonumber(val)
    if not s then
        osd("VSR strength: need number 0.0..1.0", 3)
        return
    end
    s = math.max(0.0, math.min(1.0, math.floor(s * 100 + 0.5) / 100))
    state.vsr_strength = s
    send_vf_cmd(filter_label(entry, "vsr"), "strength", string.format("%.2f", s))
    publish_menu_state()
    osd(string.format("VSR Strength: %d%%", math.floor(s * 100 + 0.5)))
    refresh_if_paused()
end

local function adjust_vsr_strength(delta)
    set_vsr_strength(state.vsr_strength + delta)
end

-- ── TrueHDR (SDR -> HDR10) live control ───────────────────────────────────

local function set_truehdr_enable(want_on_flag)
    local entry = find_truehdr()
    if not entry then
        osd("TrueHDR: filter not in chain (use mpv-ai)", 3)
        return
    end
    state.truehdr_on = want_on_flag == true
    local arg = state.truehdr_on and "yes" or "no"
    send_vf_cmd(filter_label(entry, "truehdr"), "enable", arg)
    if type(mp.commandv) == "function" then
        mp.commandv("script-message-to", "vfg_sync", "truehdr", "manual-enable", arg)
    end
    publish_menu_state()
    osd("TrueHDR: " .. (state.truehdr_on and "ON" or "OFF"))
    refresh_if_paused()
end

local function toggle_truehdr()
    set_truehdr_enable(not state.truehdr_on)
end

local function set_truehdr_lum(val)
    local entry = find_truehdr()
    if not entry then
        osd("TrueHDR: filter not in chain (use mpv-ai)", 3)
        return
    end
    local lum = tonumber(val)
    if not lum then
        osd("TrueHDR luminance: need 400..2000 nits", 3)
        return
    end
    lum = math.floor(math.max(400, math.min(2000, lum)) + 0.5)
    state.truehdr_lum = lum
    send_vf_cmd(filter_label(entry, "truehdr"), "luminance", lum)
    if type(mp.commandv) == "function" then
        mp.commandv("script-message-to", "vfg_sync", "truehdr", "manual-lum", tostring(lum))
    end
    publish_menu_state()
    osd(string.format("TrueHDR Peak Luminance: %d nits", lum))
    refresh_if_paused()
end

local function cycle_truehdr_lum()
    local idx = 0
    for i, lum in ipairs(TRUEHDR_LUMS) do
        if lum == state.truehdr_lum then
            idx = i
            break
        end
    end
    set_truehdr_lum(TRUEHDR_LUMS[(idx % #TRUEHDR_LUMS) + 1])
end

-- ── VFG (Video Frame Generation) live control ─────────────────────────────

local function set_vfg_fps(val)
    local entry = find_vfg()
    if not entry then
        osd("DLSS Frame Gen (VFG): not in chain (use mpv-ai)", 3)
        return
    end
    local v = tostring(val or ""):lower()
    if not VFG_VALID_FPS[v] then
        osd("VFG fps: use off, auto, 2, 3, 4, 6, or 8", 3)
        return
    end
    local label = filter_label(entry, "vfg")
    state.vfg = v
    if v == "off" then
        -- Notify beam-sim synchronously FIRST to prevent 1 Hz autotune race,
        -- then set fps=off BEFORE clearing out-fps so VFG tears down cleanly
        -- without triggering a 218 MB NGX integer-mode reload spike.
        mp.commandv("script-message", "beam", "vfg-off")
        send_vf_cmd(label, "fps", "off", function()
            send_vf_cmd(label, "out-fps", "0")
        end)
    else
        send_vf_cmd(label, "fps", v, function()
            if v == "auto" then
                mp.commandv("script-message", "beam", "retarget")
            end
        end)
    end
    publish_menu_state()
    osd(string.format("DLSS Frame Gen (VFG): %s", v == "off" and "OFF" or (v == "auto" and "AUTO" or (v .. "x"))))
    refresh_if_paused()
end

local function toggle_vfg()
    if state.vfg ~= "off" then
        set_vfg_fps("off")
    else
        set_vfg_fps("auto")
    end
end

local function cycle_vfg_fps()
    local idx = 0
    for i, v in ipairs(VFG_FPS_STEPS) do
        if v == state.vfg then
            idx = i
            break
        end
    end
    set_vfg_fps(VFG_FPS_STEPS[(idx % #VFG_FPS_STEPS) + 1])
end

local function set_vfg_automax(val)
    local entry = find_vfg()
    if not entry then
        osd("DLSS Frame Gen (VFG): not in chain (use mpv-ai)", 3)
        return
    end
    local n = tonumber(val)
    if not n then return end
    n = math.floor(math.max(2, math.min(8, n)) + 0.5)
    state.vfg_automax = n
    send_vf_cmd(filter_label(entry, "vfg"), "auto-max", n)
    if type(mp.commandv) == "function" then
        mp.commandv("script-message-to", "vfg_sync", "vfg", "manual-automax", tostring(n))
    end
    publish_menu_state()
    osd(string.format("VFG Auto-Max Ceiling: %dx", n))
    refresh_if_paused()
end

local function set_vfg_autocap(val)
    local entry = find_vfg()
    if not entry then
        osd("DLSS Frame Gen (VFG): not in chain (use mpv-ai)", 3)
        return
    end
    local n = tonumber(val)
    if not n then return end
    n = math.floor(math.max(0, math.min(1000, n)) + 0.5)
    state.vfg_autocap = n
    send_vf_cmd(filter_label(entry, "vfg"), "auto-cap", n)
    publish_menu_state()
    osd(n == 0 and "VFG Auto-Cap: Follow Display Refresh" or string.format("VFG Auto-Cap: %d fps", n))
    refresh_if_paused()
end

local function set_vfg_scenecut(enabled)
    local entry = find_vfg()
    if not entry then
        osd("DLSS Frame Gen (VFG): not in chain (use mpv-ai)", 3)
        return
    end
    state.vfg_scenecut = enabled == true
    send_vf_cmd(filter_label(entry, "vfg"), "scene-cut", state.vfg_scenecut and "yes" or "no")
    publish_menu_state()
    osd("VFG Scene-Cut Detection: " .. (state.vfg_scenecut and "ON" or "OFF"))
    refresh_if_paused()
end

local function toggle_vfg_scenecut()
    set_vfg_scenecut(not state.vfg_scenecut)
end

-- ── Unified AI Chain & DLSS 5 HUD Status Dashboard ───────────────────────

local function show_status()
    local status_str
    if in_flight and want_on and not nr_on then
        status_str = string.format("STARTING (%d pass%s)", want_passes, want_passes > 1 and "es" or "")
    elseif nr_on then
        status_str = string.format("ON (%d pass%s)", current_passes, current_passes > 1 and "es" or "")
    else
        status_str = "OFF"
    end
    local scale_str = state.work_scale == 1.0 and "100% (Native)" or string.format("%d%% (Boost)", math.floor(state.work_scale * 100 + 0.5))
    local skin_str  = state.skin < 0 and "Auto" or string.format("%.1f", state.skin)
    local src_fps   = mp.get_property_number and mp.get_property_number("container-fps", 0) or 0
    local vf_fps    = mp.get_property_number and mp.get_property_number("estimated-vf-fps", 0) or 0
    local health    = (src_fps > 0 and vf_fps > 0)
        and string.format("%.2f -> %.2f fps", src_fps, vf_fps)
        or  "idle"
    local vsr_str   = find_vsr()
        and string.format("%s | %s | %s (%d%%)", state.vsr_scale:upper(), state.vsr_mode,
                          state.vsr_quality, math.floor(state.vsr_strength * 100 + 0.5))
        or  "N/A"
    local hdr_str   = find_truehdr()
        and string.format("%s (%d nits)", state.truehdr_on and "ON" or "OFF", state.truehdr_lum)
        or  "N/A"
    local vfg_str   = find_vfg()
        and string.format("%s (max %dx, cap %s, cut %s)",
                          state.vfg:upper(), state.vfg_automax,
                          state.vfg_autocap == 0 and "disp" or tostring(state.vfg_autocap),
                          state.vfg_scenecut and "ON" or "OFF")
        or  "N/A"

    local txt = string.format(
        "[ NVIDIA DLSS 5 & VFX AI Chain ]\n" ..
        "- DLSS 5 NR: %s | Health: %s\n" ..
        "- Profile: %s | Work Scale: %s\n" ..
        "- Intensity: %.2f | Sharpness: %.2f\n" ..
        "- Local Tone: %.2f | Structure: %.2f\n" ..
        "- Skin Protection: %s | AutoMask: %s\n" ..
        "- VSR: %s\n" ..
        "- TrueHDR: %s\n" ..
        "- Frame Gen (VFG): %s",
        status_str, health, state.profile:upper(), scale_str,
        state.intensity, state.sharpness,
        state.localtone, state.localstructure,
        skin_str, state.automask == 1 and "ON" or "OFF",
        vsr_str, hdr_str, vfg_str
    )
    osd(txt, 4)
end

-- Hydrate initial state from configured vf chain and publish menu state.
hydrate_from_vf(nil, true)

mp.observe_property("vf", "native", function(_, vf)
    cached_vf = vf or {}
    local sig = vf_signature(vf)
    if sig == last_vf_sig then return end
    if not nr_on then
        hydrate_from_vf(vf)
        return
    end
    last_vf_sig = sig
    publish_menu_state()
    if in_flight or (mp.get_time() - last_cmd) < 2 then return end
    for _, f in ipairs(vf or {}) do
        if f.label == "dlssnr" or f.name == "dlssnr" then
            local passes = tonumber(f.params and f.params.passes)
            if passes ~= current_passes then
                mp.add_timeout(0, function()
                    if nr_on and not in_flight then
                        send_dlssnr("passes", current_passes)
                        sync_all_settings()
                    end
                end)
            end
            return
        end
    end
end)

mp.register_event("file-loaded", function()
    cached_vf = nil
    if nr_on then
        publish_menu_state()
        mp.add_timeout(0.3, function()
            if nr_on and not in_flight and find_dlssnr() then
                send_dlssnr("passes", current_passes)
                sync_all_settings()
            end
        end)
    else
        hydrate_from_vf()
    end
end)

mp.register_event("shutdown", function()
    stop_poll()
    hide_osd_card()
    if not nr_on and not in_flight then return end
    unmark_active()
    if other_users() > 0 then return end
    local h = get_helper()
    if in_flight then
        if IS_WIN then
            if is_raw_win_helper() then
                signal_shm_quit()
            else
                -- 15 s reaper window covers cold helper launch without leaking ~800 MB,
                -- stopping early if another mpv instance registers in USERS.
                mp.command_native({
                    name          = "subprocess",
                    args          = {
                        "cmd", "/d", "/c",
                        'for /L %i in (1,1,15) do (ping -n 2 127.0.0.1 >nul & if exist "' .. USERS .. '\\*" exit /b 0 & "' .. h .. '" stop >nul 2>&1)',
                    },
                    playback_only  = false,
                    detach         = true,
                    capture_stdout = false,
                    capture_stderr = false,
                })
            end
        else
            -- 15 s reaper loop covers cold Wine/Proton startup without leaking helper.
            mp.command_native({
                name          = "subprocess",
                args          = {
                    "/bin/sh", "-c",
                    'i=0; while [ "$i" -lt 15 ]; do sleep 1; i=$((i+1)); '
                    .. 'for f in "$1"/*; do [ -f "$f" ] && grep -qi mpv "/proc/${f##*/}/comm" 2>/dev/null && exit 0; done; '
                    .. '"$0" stop >/dev/null 2>&1 || true; done',
                    h, USERS,
                },
                playback_only  = false,
                detach         = true,
                capture_stdout = false,
                capture_stderr = false,
            })
        end
    else
        helper("stop", { detach = true })
    end
end)

-- Zero-overlap default hotkeys matching input.conf & etc/menu.conf shortcuts.
mp.add_key_binding("Ctrl+Alt+n",       "dlssnr-toggle",              toggle)
mp.add_key_binding("Ctrl+Alt+1",       "dlssnr-on",                  function() enable(1) end)
mp.add_key_binding("Ctrl+Alt+2",       "dlssnr-on-2pass",            function() enable(2) end)
mp.add_key_binding("Ctrl+Alt+0",       "dlssnr-off",                 function() disable(false) end)
mp.add_key_binding("Ctrl+Alt+Shift+n", "dlssnr-force-off",           function() disable(true) end)
mp.add_key_binding("Ctrl+Alt+c",       "dlssnr-passes-cycle",        cycle_passes)
mp.add_key_binding("Ctrl+Alt+p",       "dlssnr-profile-cycle",       cycle_profile)
mp.add_key_binding("Ctrl+Alt+]",       "dlssnr-scale-up",            function() adjust_work_scale(1) end)
mp.add_key_binding("Ctrl+Alt+[",       "dlssnr-scale-down",          function() adjust_work_scale(-1) end)
mp.add_key_binding("Ctrl+Alt+i",       "dlssnr-intensity-up",        function() adjust_intensity(0.05) end)
mp.add_key_binding("Ctrl+Alt+Shift+i", "dlssnr-intensity-down",      function() adjust_intensity(-0.05) end)
mp.add_key_binding("Ctrl+Alt+o",       "dlssnr-localtone-up",        function() adjust_localtone(0.10) end)
mp.add_key_binding("Ctrl+Alt+Shift+o", "dlssnr-localtone-down",      function() adjust_localtone(-0.10) end)
mp.add_key_binding("Ctrl+Alt+e",       "dlssnr-localstructure-up",   function() adjust_localstructure(0.10) end)
mp.add_key_binding("Ctrl+Alt+Shift+e", "dlssnr-localstructure-down", function() adjust_localstructure(-0.10) end)
mp.add_key_binding("Ctrl+Alt+x",       "dlssnr-sharpness-up",        function() adjust_sharpness(0.10) end)
mp.add_key_binding("Ctrl+Alt+Shift+x", "dlssnr-sharpness-down",      function() adjust_sharpness(-0.10) end)
mp.add_key_binding("Ctrl+Alt+k",       "dlssnr-skin-cycle",          cycle_skin)
mp.add_key_binding("Ctrl+Alt+Shift+k", "dlssnr-automask-toggle",     toggle_automask)

mp.add_key_binding("Ctrl+Alt+u",       "vsr-scale-cycle",            cycle_vsr_scale)
mp.add_key_binding("Ctrl+Alt+q",       "vsr-mode-cycle",             cycle_vsr_mode)
mp.add_key_binding("Ctrl+Alt+.",       "vsr-strength-up",            function() adjust_vsr_strength(0.10) end)
mp.add_key_binding("Ctrl+Alt+,",       "vsr-strength-down",          function() adjust_vsr_strength(-0.10) end)

mp.add_key_binding("Ctrl+Alt+Shift+h", "truehdr-toggle",             toggle_truehdr)
mp.add_key_binding("Ctrl+Alt+Shift+p", "truehdr-lum-cycle",          cycle_truehdr_lum)

mp.add_key_binding("Ctrl+Alt+f",       "vfg-toggle",                 toggle_vfg)
mp.add_key_binding("Ctrl+Alt+Shift+f", "vfg-fps-cycle",              cycle_vfg_fps)
mp.add_key_binding("Ctrl+Alt+Shift+q", "vfg-scenecut-toggle",        toggle_vfg_scenecut)

mp.add_key_binding("Ctrl+Alt+h",       "dlssnr-status",              show_status)

-- Console & RMB context-menu script-message dispatchers.
mp.register_script_message("dlssnr", function(cmd, arg1)
    cmd = (cmd or ""):lower()
    if cmd == "toggle" then
        toggle()
    elseif cmd == "on" then
        enable(tonumber(arg1) or current_passes)
    elseif cmd == "off" then
        disable(false)
    elseif cmd == "profile" then
        if arg1 and arg1 ~= "" then
            set_profile(arg1)
        else
            cycle_profile()
        end
    elseif cmd == "preset" then
        local n = tonumber(arg1)
        if n and n >= -1 and n <= 15 then
            send_dlssnr("preset", math.floor(n))
            osd(string.format("DLSS 5 NGX Preset: %d", math.floor(n)))
            refresh_if_paused()
        else
            osd("dlssnr preset: need NGX preset integer -1..15 (use 'profile' for faithful/natural/cinematic/extreme)", 3)
        end
    elseif cmd == "passes" then
        local p = tonumber(arg1)
        if p and p > 0 then
            enable(math.floor(p))
        else
            disable(false)
        end
    elseif cmd == "scale" or cmd == "work_scale" then
        local s = tonumber(arg1)
        if s then
            s = math.max(0.25, math.min(1.0, s))
            state.work_scale = s
            if nr_on then send_dlssnr("work_scale", s) end
            publish_menu_state()
            osd(string.format("DLSS 5 Work Scale: %.2f", s))
            refresh_if_paused()
        end
    elseif cmd == "intensity" then
        local v = tonumber(arg1)
        if v then
            v = math.max(0.0, math.min(1.0, v))
            state.intensity = v
            if nr_on then send_dlssnr("intensity", v) end
            publish_menu_state()
            osd(string.format("DLSS 5 Intensity: %.2f", v))
            refresh_if_paused()
        end
    elseif cmd == "status" or cmd == "info" then
        show_status()
    elseif cmd == "refresh" then
        refresh_if_paused()
    else
        osd("dlssnr: toggle, on [passes], off, profile <name>, preset <-1..15>, scale <0.25..1.0>, intensity <0..1>, status", 4)
    end
end)

mp.register_script_message("vsr", function(cmd, arg1)
    cmd = (cmd or ""):lower()
    if cmd == "scale" then
        if arg1 and arg1 ~= "" then set_vsr_scale(arg1) else cycle_vsr_scale() end
    elseif cmd == "mode" then
        if arg1 and arg1 ~= "" then set_vsr_mode(arg1) else cycle_vsr_mode() end
    elseif cmd == "quality" then
        set_vsr_quality(arg1)
    elseif cmd == "strength" then
        set_vsr_strength(arg1)
    else
        osd("vsr: scale <off|auto|4/3|1.5|2|3|4>, mode <standard|high-bitrate|streaming|denoise|deblur>, quality <low|medium|high|ultra>, strength <0..1>", 4)
    end
end)

mp.register_script_message("truehdr", function(cmd, arg1, arg2)
    cmd = (cmd or ""):lower()
    if cmd == "enable" then
        local v = (arg1 or ""):lower()
        if v == "" or v == "toggle" then
            toggle_truehdr()
        else
            set_truehdr_enable(parse_bool_param(v, false))
        end
    elseif cmd == "luminance" then
        if arg1 and arg1 ~= "" then set_truehdr_lum(arg1) else cycle_truehdr_lum() end
    elseif cmd == "sync" then
        state.truehdr_on = parse_bool_param(arg1, state.truehdr_on)
        local lum = tonumber(arg2)
        if lum then
            state.truehdr_lum = math.floor(math.max(400, math.min(2000, lum)) + 0.5)
        end
        publish_menu_state()
    else
        osd("truehdr: enable <yes|no|toggle>, luminance <400..2000>", 4)
    end
end)

mp.register_script_message("vfg", function(cmd, arg1)
    cmd = (cmd or ""):lower()
    if cmd == "fps" then
        if arg1 and arg1 ~= "" then set_vfg_fps(arg1) else cycle_vfg_fps() end
    elseif cmd == "auto-max" then
        set_vfg_automax(arg1)
    elseif cmd == "sync-automax" then
        local n = tonumber(arg1)
        if n then
            state.vfg_automax = math.floor(math.max(2, math.min(8, n)) + 0.5)
            publish_menu_state()
        end
    elseif cmd == "auto-cap" then
        set_vfg_autocap(arg1)
    elseif cmd == "scene-cut" then
        local v = (arg1 or ""):lower()
        if v == "" or v == "toggle" then
            toggle_vfg_scenecut()
        else
            set_vfg_scenecut(parse_bool_param(v, true))
        end
    else
        osd("vfg: fps <off|auto|2|3|4|6|8>, auto-max <2..8>, auto-cap <0..1000>, scene-cut <yes|no|toggle>", 4)
    end
end)

-- Exposed for tests/nr-toggle.lua; mpv ignores the return value.
return {
    state = state,
    helper_shm_ready = helper_shm_ready,
    signal_shm_quit = signal_shm_quit,
    resolve_shm_path = resolve_shm_path,
    hydrate_from_vf = hydrate_from_vf,
    publish_menu_state = publish_menu_state,
    enable = enable,
    disable = disable,
    toggle = toggle,
    cycle_passes = cycle_passes,
    toggle_vfg = toggle_vfg,
    toggle_truehdr = toggle_truehdr,
    status = function()
        return {
            nr_on = nr_on,
            want_on = want_on,
            current_passes = current_passes,
            want_passes = want_passes,
            in_flight = in_flight,
        }
    end,
}
