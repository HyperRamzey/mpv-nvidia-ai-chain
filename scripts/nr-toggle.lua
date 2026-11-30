-- nr-toggle.lua -- full control & keybinds for DLSS 5 Neural Render (and VFG).
-- Modelled after NeuralScreen (https://github.com/perseval-BLR/NeuralScreen).

local mp    = require "mp"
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

-- Active state
local nr_on = false
local current_passes = 1
local want_on = false
local want_passes = 1
local want_force_stop = false
local in_flight = false
local helper_started = false
local poll_timer = nil
local last_cmd = -10
local cached_shm_path = nil

local PROFILES = { "faithful", "natural", "cinematic", "extreme" }
local SCALES   = { 0.25, 0.50, 0.65, 0.75, 1.00 }
local SKINS    = { -1.0, 0.0, 0.5, 1.0, 1.5, 2.0 }

local PROFILE_DEFS = {
    faithful  = { style = 0, intensity = 0.70, localtone = 0.25, localstructure = 0.75, skin = -1.0, automask = 1, sharpness = 0.0 },
    natural   = { style = 1, intensity = 1.00, localtone = 0.50, localstructure = 1.00, skin = -1.0, automask = 1, sharpness = 0.0 },
    cinematic = { style = 2, intensity = 1.00, localtone = 0.90, localstructure = 1.50, skin =  1.0, automask = 1, sharpness = 0.0 },
    extreme   = { style = 2, intensity = 1.00, localtone = 1.50, localstructure = 1.50, skin =  1.5, automask = 1, sharpness = 0.0 },
}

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
    vfg            = "auto",
}

local function osd(text, secs)
    mp.osd_message(text, secs or 2.5)
end

local function file_exists(path)
    local f = io.open(path, "r")
    if f then
        f:close()
        return true
    end
    return false
end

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

local HELPER = resolve_helper_path()

local function write_all(path, text)
    local f = io.open(path, "w")
    if not f then return false end
    f:write(text or "")
    f:close()
    return true
end

local function pid_alive(pid)
    local n = tonumber(pid)
    if not n then return false end
    if not IS_WIN then
        return file_exists("/proc/" .. n .. "/stat")
    end
    if not mp.command_native then return false end
    local res = mp.command_native({
        name           = "subprocess",
        args           = { "tasklist", "/FI", "PID eq " .. n, "/FO", "CSV", "/NH" },
        playback_only  = false,
        capture_stdout = true,
        capture_stderr = false,
    })
    return res and res.status == 0 and res.stdout and res.stdout:find('"' .. n .. '"', 1, true) ~= nil
end

local function is_me(pid)
    return tostring(tonumber(pid) or pid) == PID
end

mp.command_native({
    name          = "subprocess",
    args          = IS_WIN
        and { "cmd", "/d", "/c", 'if not exist "' .. USERS .. '" mkdir "' .. USERS .. '"' }
        or  { "mkdir", "-p", USERS },
    playback_only = false,
})

local function mark_active()
    write_all(USERS .. DIR_SEP .. PID, "")
end

local function unmark_active()
    os.remove(USERS .. DIR_SEP .. PID)
end

local function other_users()
    local count = 0
    for _, name in ipairs(utils.readdir(USERS) or {}) do
        local pid = name:match("^(%d+)$")
        if pid and not is_me(pid) then
            if pid_alive(pid) then
                count = count + 1
            else
                os.remove(USERS .. DIR_SEP .. name)
            end
        end
    end
    return count
end

local function find_dlssnr()
    for _, f in ipairs(mp.get_property_native("vf") or {}) do
        if f.label == "dlssnr" then
            return f
        end
    end
    return nil
end

local function is_raw_win_helper()
    return IS_WIN and HELPER:lower():match("dlssnr_helper%.exe$") ~= nil
end

local function build_helper_args(verb)
    if not IS_WIN then
        return { HELPER, verb }
    end
    if is_raw_win_helper() then
        return { HELPER }
    end
    if HELPER:lower():match("%.cmd$") or HELPER:lower():match("%.bat$") then
        return { "cmd", "/d", "/c", HELPER, verb }
    end
    return { HELPER, verb }
end

local resolve_shm_path
local helper_shm_ready

local function signal_shm_quit()
    local path = resolve_shm_path and resolve_shm_path() or nil
    if not path then return false end
    local f = io.open(path, "r+b")
    if not f then return false end
    f:seek("set", 28)   -- SHM_QUIT offset in vf_dlssnr.c
    f:write("\1\0\0\0")
    f:close()
    return true
end

local function helper(verb, opts, cb)
    opts = opts or {}
    local capture = opts.capture == true
    if is_raw_win_helper() then
        if verb == "status" then
            local ok = helper_shm_ready and helper_shm_ready() or false
            if cb then cb(ok, ok and ("shm: " .. (resolve_shm_path() or "") .. "\n") or "") end
            return
        elseif verb == "stop" then
            local ok = signal_shm_quit()
            if cb then cb(ok, "") end
            return
        end
    end
    local args = (IS_WIN or capture)
        and build_helper_args(verb)
        or  { "/bin/sh", "-c", 'exec "$0" "$1" >/dev/null 2>&1', HELPER, verb }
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

local function send_dlssnr(param, val, cb)
    last_cmd = mp.get_time()
    mp.command_native_async(
        { "vf-command", "dlssnr", param, tostring(val) },
        function(ok, _res, err)
            if not ok then
                msg.warn("vf-command dlssnr " .. param .. " " .. tostring(val) .. ": " .. tostring(err))
            end
            if cb then cb(ok) end
        end
    )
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

local SHM_MAGIC          = 0x32524E47
local SHM_VERSION        = 20
local SHM_HELPER_RUNNING = 4
local HELPER_POLL_SEC    = 0.1
local HELPER_WAIT_MAX    = 15.0

local function read_u32le(s, off1)
    local b1, b2, b3, b4 = s:byte(off1, off1 + 3)
    if not b4 then return nil end
    return b1 + b2 * 256 + b3 * 65536 + b4 * 16777216
end

resolve_shm_path = function()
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
    local uid = os.getenv("UID")
    if not uid or uid == "" then
        local rt = os.getenv("XDG_RUNTIME_DIR") or ""
        uid = rt:match("/run/user/(%d+)$")
    end
    if (not uid or uid == "") and mp.command_native then
        local res = mp.command_native({
            name           = "subprocess",
            args           = { "id", "-u" },
            playback_only  = false,
            capture_stdout = true,
            capture_stderr = false,
        })
        if res and res.status == 0 and res.stdout then
            uid = res.stdout:match("(%d+)")
        end
    end
    if uid and uid ~= "" then
        cached_shm_path = "/tmp/dlssnr-" .. uid .. "/shm.bin"
        return cached_shm_path
    end
    return nil
end

helper_shm_ready = function()
    local path = resolve_shm_path()
    if not path then return false end
    local f = io.open(path, "rb")
    if not f then return false end
    local hdr = f:read(180)
    f:close()
    if not hdr or #hdr < 180 then return false end
    -- Offsets match vf_dlssnr.c: SHM_MAGIC=0, SHM_VERSION=4, SHM_HELPER_STATE=176
    local magic  = read_u32le(hdr, 1)
    local ver    = read_u32le(hdr, 5)
    local hstate = read_u32le(hdr, 177)
    return magic == SHM_MAGIC and ver == SHM_VERSION and hstate == SHM_HELPER_RUNNING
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
        reconcile()
        return
    end
    if not find_dlssnr() then
        in_flight = false
        want_on = false
        nr_on = false
        unmark_active()
        osd("DLSS 5 NR: filter not in this chain (use mpv-ai)", 3)
        return
    end
    mark_active()
    nr_on = true
    apply_passes_and_sync()
end

reconcile = function()
    if in_flight then return end

    if want_on then
        if nr_on and helper_shm_ready() then
            in_flight = true
            apply_passes_and_sync()
            return
        end

        if helper_shm_ready() then
            in_flight = true
            finish_enable()
            return
        end

        in_flight = true
        helper_started = true
        osd("DLSS 5 NR: starting helper...", 0)
        helper("start", { capture = true }, function(ok, out)
            if not ok then
                in_flight = false
                helper_started = false
                if want_on then
                    want_on = false
                    nr_on = false
                    unmark_active()
                    osd("DLSS 5 NR: helper failed to start", 3)
                    msg.error(out)
                else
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
                    osd("DLSS 5 NR: helper timed out starting", 3)
                    msg.error("dlssnr-helper did not reach HELPER_RUNNING within " .. tostring(HELPER_WAIT_MAX) .. "s")
                end
            end)
        end)
        return
    end

    -- Target state is OFF.
    local was_active = nr_on or helper_started
    local force  = want_force_stop
    want_force_stop = false
    nr_on = false
    unmark_active()
    if find_dlssnr() then
        send_dlssnr("passes", 0)
    end

    local others = other_users()
    if (was_active or force) and others == 0 then
        in_flight = true
        osd(force and "DLSS 5 NR: OFF (stopping helper)" or "DLSS 5 NR: OFF")
        refresh_if_paused()
        helper("stop", {}, function()
            in_flight = false
            helper_started = false
            if want_on or want_force_stop then
                reconcile()
            end
        end)
    else
        helper_started = false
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
    if p <= 0 then p = 1 end
    current_passes = p

    if not find_dlssnr() then
        want_on = false
        osd("DLSS 5 NR: filter not in this chain (use mpv-ai)", 3)
        return
    end

    want_on = true
    want_passes = p
    want_force_stop = false
    reconcile()
end

local function disable(force_stop)
    want_on = false
    want_passes = 0
    if force_stop then
        want_force_stop = true
    end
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
        send_dlssnr("profile", state.profile)
    end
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
    local label = state.work_scale == 1.0 and "100% (Native)" or string.format("%d%% (Boost)", math.floor(state.work_scale * 100 + 0.5))
    osd(string.format("DLSS 5 Working Scale: %s", label))
    refresh_if_paused()
end

local function adjust_intensity(delta)
    state.intensity = math.max(0.0, math.min(1.0, state.intensity + delta))
    if nr_on then
        send_dlssnr("intensity", state.intensity)
    end
    osd(string.format("DLSS 5 Intensity: %.2f", state.intensity))
    refresh_if_paused()
end

local function adjust_localtone(delta)
    state.localtone = math.max(0.0, math.min(2.0, state.localtone + delta))
    if nr_on then
        send_dlssnr("localtone", state.localtone)
    end
    osd(string.format("DLSS 5 Local Tone: %.2f", state.localtone))
    refresh_if_paused()
end

local function adjust_localstructure(delta)
    state.localstructure = math.max(0.0, math.min(2.0, state.localstructure + delta))
    if nr_on then
        send_dlssnr("localstructure", state.localstructure)
    end
    osd(string.format("DLSS 5 Local Structure: %.2f", state.localstructure))
    refresh_if_paused()
end

local function adjust_sharpness(delta)
    state.sharpness = math.max(0.0, math.min(1.0, state.sharpness + delta))
    if nr_on then
        send_dlssnr("sharpness", state.sharpness)
    end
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
    local label = state.skin < 0 and "Off" or string.format("%.1f", state.skin)
    osd(string.format("DLSS 5 Skin Protection: %s", label))
    refresh_if_paused()
end

local function toggle_automask()
    state.automask = state.automask == 1 and 0 or 1
    if nr_on then
        send_dlssnr("automask", state.automask)
    end
    osd(string.format("DLSS 5 AutoMask (UI/Text): %s", state.automask == 1 and "ON" or "OFF"))
    refresh_if_paused()
end

local function toggle_vfg()
    if state.vfg == "auto" then
        state.vfg = "off"
        -- Beam Sim drives VFG through out-fps, and timestep mode owns the rate:
        -- fps=off alone does not stop the engine while out-fps > 0, so the OSD
        -- said "OFF" while VFG kept generating. Clear the target as well.
        mp.command_native_async({ "vf-command", "vfg", "out-fps", "0" })
        mp.command_native_async({ "vf-command", "vfg", "fps", state.vfg }, function()
            -- Tell beam-sim not to re-enable VFG via background retarget events.
            mp.commandv("script-message", "beam", "vfg-off")
        end)
    else
        state.vfg = "auto"
        mp.command_native_async({ "vf-command", "vfg", "fps", state.vfg }, function()
            -- If CRT beam sim is active, let it re-apply float timestep out-fps.
            mp.commandv("script-message", "beam", "retarget")
        end)
    end
    osd(string.format("DLSS Frame Gen (VFG): %s", state.vfg:upper()))
    refresh_if_paused()
end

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
    local skin_str  = state.skin < 0 and "Off" or string.format("%.1f", state.skin)

    local txt = string.format(
        "【 NVIDIA DLSS 5 Neural Render 】\n" ..
        "• State: %s\n" ..
        "• Profile: %s | Work Scale: %s\n" ..
        "• Intensity: %.2f | Sharpness: %.2f\n" ..
        "• Local Tone: %.2f | Structure: %.2f\n" ..
        "• Skin Protection: %s | AutoMask: %s\n" ..
        "• Frame Gen (VFG): %s",
        status_str, state.profile:upper(), scale_str,
        state.intensity, state.sharpness,
        state.localtone, state.localstructure,
        skin_str, state.automask == 1 and "ON" or "OFF",
        state.vfg:upper()
    )
    osd(txt, 4)
end

-- Re-apply on profile/file changes
mp.observe_property("vf", "native", function(_, vf)
    if not nr_on or in_flight or (mp.get_time() - last_cmd) < 2 then return end
    for _, f in ipairs(vf or {}) do
        if f.label == "dlssnr" then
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
    if nr_on then
        mp.add_timeout(0.3, function()
            if nr_on and not in_flight and find_dlssnr() then
                send_dlssnr("passes", current_passes)
                sync_all_settings()
            end
        end)
    end
end)

mp.register_event("shutdown", function()
    stop_poll()
    if not nr_on and not in_flight then return end
    unmark_active()
    if other_users() > 0 then return end
    if in_flight then
        if IS_WIN then
            if is_raw_win_helper() then
                signal_shm_quit()
            else
                mp.command_native({
                    name          = "subprocess",
                    args          = {
                        "cmd", "/d", "/c",
                        'ping -n 3 127.0.0.1 >nul && "' .. HELPER .. '" stop >nul 2>&1',
                    },
                    playback_only  = false,
                    detach         = true,
                    capture_stdout = false,
                    capture_stderr = false,
                })
            end
        else
            mp.command_native({
                name          = "subprocess",
                args          = {
                    "/bin/sh", "-c",
                    'sleep 2; for f in "$1"/*; do [ -f "$f" ] && [ -r "/proc/${f##*/}/stat" ] && exit 0; done; exec "$0" stop >/dev/null 2>&1',
                    HELPER, USERS,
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

-- Script bindings (can be called by input.conf)
mp.add_key_binding(nil, "dlssnr-toggle", toggle)
mp.add_key_binding(nil, "dlssnr-on", function() enable(1) end)
mp.add_key_binding(nil, "dlssnr-on-2pass", function() enable(2) end)
mp.add_key_binding(nil, "dlssnr-off", function() disable(false) end)
mp.add_key_binding(nil, "dlssnr-force-off", function() disable(true) end)
mp.add_key_binding(nil, "dlssnr-passes-cycle", cycle_passes)
mp.add_key_binding(nil, "dlssnr-profile-cycle", cycle_profile)
mp.add_key_binding(nil, "dlssnr-scale-up", function() adjust_work_scale(1) end)
mp.add_key_binding(nil, "dlssnr-scale-down", function() adjust_work_scale(-1) end)
mp.add_key_binding(nil, "dlssnr-intensity-up", function() adjust_intensity(0.05) end)
mp.add_key_binding(nil, "dlssnr-intensity-down", function() adjust_intensity(-0.05) end)
mp.add_key_binding(nil, "dlssnr-localtone-up", function() adjust_localtone(0.10) end)
mp.add_key_binding(nil, "dlssnr-localtone-down", function() adjust_localtone(-0.10) end)
mp.add_key_binding(nil, "dlssnr-localstructure-up", function() adjust_localstructure(0.10) end)
mp.add_key_binding(nil, "dlssnr-localstructure-down", function() adjust_localstructure(-0.10) end)
mp.add_key_binding(nil, "dlssnr-sharpness-up", function() adjust_sharpness(0.10) end)
mp.add_key_binding(nil, "dlssnr-sharpness-down", function() adjust_sharpness(-0.10) end)
mp.add_key_binding(nil, "dlssnr-skin-cycle", cycle_skin)
mp.add_key_binding(nil, "dlssnr-automask-toggle", toggle_automask)
mp.add_key_binding(nil, "vfg-toggle", toggle_vfg)
mp.add_key_binding(nil, "dlssnr-status", show_status)

-- Script messages (console support)
mp.register_script_message("dlssnr", function(cmd, arg1)
    cmd = (cmd or ""):lower()
    if cmd == "toggle" then
        toggle()
    elseif cmd == "on" then
        enable(tonumber(arg1) or 2)
    elseif cmd == "off" then
        disable(false)
    elseif cmd == "profile" or cmd == "preset" then
        if arg1 and arg1 ~= "" then
            set_profile(arg1)
        else
            cycle_profile()
        end
    elseif cmd == "passes" then
        local p = tonumber(arg1)
        if p and p > 0 then
            enable(p)
        else
            disable(false)
        end
    elseif cmd == "scale" or cmd == "work_scale" then
        local s = tonumber(arg1)
        if s then
            s = math.max(0.25, math.min(1.0, s))
            state.work_scale = s
            if nr_on then send_dlssnr("work_scale", s) end
            osd(string.format("DLSS 5 Work Scale: %.2f", s))
            refresh_if_paused()
        end
    elseif cmd == "intensity" then
        local v = tonumber(arg1)
        if v then
            v = math.max(0.0, math.min(1.0, v))
            state.intensity = v
            if nr_on then send_dlssnr("intensity", v) end
            osd(string.format("DLSS 5 Intensity: %.2f", v))
            refresh_if_paused()
        end
    elseif cmd == "status" or cmd == "info" then
        show_status()
    elseif cmd == "refresh" then
        refresh_if_paused()
    else
        osd("dlssnr commands: toggle, on, off, profile <name>, scale <0.25..1.0>, status", 4)
    end
end)

mp.register_script_message("dlssnr-toggle", toggle)
mp.register_script_message("dlssnr-on", function(p) enable(tonumber(p) or 1) end)
mp.register_script_message("dlssnr-on-2pass", function() enable(2) end)
mp.register_script_message("dlssnr-off", function() disable(false) end)
mp.register_script_message("dlssnr-force-off", function() disable(true) end)
mp.register_script_message("dlssnr-profile", set_profile)
mp.register_script_message("dlssnr-profile-cycle", cycle_profile)
mp.register_script_message("dlssnr-status", show_status)
mp.register_script_message("vfg-toggle", toggle_vfg)
mp.register_script_message("refresh", refresh_if_paused)

-- Default direct hotkeys
mp.add_key_binding("Ctrl+Alt+n", "dlssnr-toggle-default", toggle)
mp.add_key_binding("Ctrl+Alt+Shift+n", "dlssnr-off-default", function() disable(true) end)

-- Exposed for tests/nr-toggle.lua; mpv ignores the return value.
return {
    state = state,
    helper_shm_ready = helper_shm_ready,
    enable = enable,
    disable = disable,
    toggle = toggle,
    cycle_passes = cycle_passes,
    toggle_vfg = toggle_vfg,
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
