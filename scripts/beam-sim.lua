-- beam-sim.lua -- CRT beam simulator (Blur Busters CRT Beam Simulation) for mpv.
--
-- Drives shaders/crt-beam-sim.glsl (HOOK OUTPUT) with live glsl-shader-opts,
-- float-timestep VFG pacing (display_hz / subframes), automatic output space
-- detection (SDR / PQ / HLG / scRGB + limited/full range + SDR gamma),
-- 10 Hz drop-counter ducking (zero MP_EVENT_TICK observers), event-driven vf
-- caching, and reactive user-data/ai/beam state for the RMB context menu.

local mp = _G.mp or require "mp"

local SHADER_PATH  = "~~/shaders/crt-beam-sim.glsl"
local SHADER_NAME  = "crt-beam-sim"
local PARAMS       = { "subframes", "gain_vs_blur", "gamma", "scan_direction",
                       "raster_mod", "anti_retention", "slew", "transfer",
                       "peak_nits", "beam_headroom", "chroma_balance", "strength",
                       "levels_limited" }
local SUBFRAME_STEPS = { 2, 3, 4, 5, 6, 8, 10, 12 }
-- Index 1 matches shader ENUM index 0 (top2bottom).
local DIRECTIONS  = { "top2bottom", "bottom2top", "global", "left2right", "right2left" }
local MAX_SUBFRAMES = 12
local MIN_SUBFRAMES = 1.001
local MIN_SWEEP_HZ = 48
local MAX_AUTO_SUBFRAMES = 32
local MID_LINEAR = 0.216
local TARGET_SWEEP_HZ = 72
local AUTO_GAIN = 1.0

local state = {
    on             = false,
    subframes      = 4.0,
    subframes_auto = true,
    gain_vs_blur   = AUTO_GAIN,
    gain_auto      = true,
    beam_headroom  = 1.0,
    chroma_balance = 1,
    strength       = 1.0,
    strength_auto  = true,
    gamma          = 2.2,
    gamma_auto     = true,
    scan_direction = "top2bottom",
    raster_mod     = 0.0,
    anti_retention = 0,
    slew           = 0.001,
    sweep_hz       = 72,
    transfer       = "sdr",
    peak_nits      = 700,
    levels_limited = 0,
    autotune       = true,
    duck           = 0.0,
    duck_until     = 0.0,
    sync_bad       = 0,
    sync_attempts  = 0,
    sync_last      = nil,
    display_bad    = 0,
}

-- Saved player state restored cleanly on disable().
local saved = {}
-- Saved pre-existing user `crt-beam-sim/*` shader options (so disable() never
-- clobbers live changes to other shaders).
local saved_beam_opts = {}
local last_vfg_out_fps = nil
local vfg_user_off = false

local SYNC_ERR_FRACTION  = 0.01
local SYNC_BAD_TICKS     = 2
local SYNC_RETRY_SEC     = 3.0
local SYNC_RETRY_MAX     = 5
local DUCK_HOLD_SEC      = 1.0
local DUCK_FADE_DOWN_SEC = 0.10
local DUCK_FADE_UP_SEC   = 0.40
local DUCK_TICK_SEC      = 0.05
local POLL_TICK_SEC      = 0.10
local AUTOTUNE_EVERY     = 10

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function effective_strength(st)
    return (st.strength or 1.0) * (1.0 - clamp(st.duck or 0.0, 0.0, 1.0))
end

local function now()
    return (type(mp.get_time) == "function") and mp.get_time() or 0.0
end

local function prop_number(name, default)
    local v = mp.get_property_number(name, default)
    if type(v) == "number" then return v end
    v = tonumber(v)
    return (type(v) == "number") and v or default
end

-- Publish reactive hyphenated menu state for etc/menu.conf (select.lua p[]
-- rewrites underscores to hyphens, so every key uses hyphens exclusively).
local function publish_menu_state()
    if type(mp.set_property_native) ~= "function" then return end
    mp.set_property_native("user-data/ai/loaded", true)
    mp.set_property_native("user-data/ai/beam", {
        ["on"]             = state.on,
        ["subframes"]      = state.subframes,
        ["subframes-auto"] = state.subframes_auto,
        ["direction"]      = state.scan_direction,
        ["headroom-x100"]  = math.floor((state.beam_headroom or 1.0) * 100 + 0.5),
        ["strength-auto"]  = state.strength_auto,
        ["strength-pct"]   = math.floor((state.strength or 1.0) * 100 + 0.5),
        ["gain-auto"]      = state.gain_auto,
        ["chroma-balance"] = (state.chroma_balance or 1) == 1,
        ["anti-retention"] = (state.anti_retention or 0) == 1,
        ["autotune"]       = state.autotune ~= false,
    })
end

-- Effective peak flash ceiling (normalised to display peak = 1.0).
-- Mirrors shaders/crt-beam-sim.glsl exactly, including the ST.2084 10,000-nit
-- encoding cap on PQ and scRGB outputs.
local function headroom_of(st)
    local gain = clamp(st.gain_vs_blur or 1.0, 0.01, 1.0)
    if st.transfer == "pq" or st.transfer == "scrgb" then
        local peak = math.max(st.peak_nits or 700, 1.0)
        local max_flash = math.min(clamp(st.beam_headroom or 1.0, 1.0, 8.0), 10000.0 / peak)
        return gain * max_flash
    end
    return gain
end

-- Exact per-pixel persistence (MPRT in refreshes) matching crt-beam-sim.glsl's
-- bbs_budget() across SDR, HLG, PQ, and scRGB.
local function mprt(st, linear_brightness, subframes)
    local p = clamp(linear_brightness, 0.0, 1.0)
    local k = subframes or st.subframes or 4.0
    local h_px
    if st.transfer == "pq" or st.transfer == "scrgb" then
        local peak = math.max(st.peak_nits or 700, 1.0)
        local max_flash = math.min(clamp(st.beam_headroom or 1.0, 1.0, 8.0), 10000.0 / peak)
        local diffuse = clamp(203.0 / peak, 0.01, 1.0)
        local h_want = (diffuse + (1.0 - diffuse) * p) * max_flash
        local h_peak = clamp(st.gain_vs_blur or 1.0, 0.01, 1.0) * max_flash
        h_px = math.max(math.min(h_want, h_peak), 1e-6)
    else
        h_px = math.max(clamp(st.gain_vs_blur or 1.0, 0.01, 1.0), 1e-6)
    end
    return math.min(k, p * k / h_px)
end

local function subframes_for(refresh, target_sweep)
    if type(refresh) ~= "number" or refresh < 20 then return 4.0 end
    target_sweep = tonumber(target_sweep) or TARGET_SWEEP_HZ
    if target_sweep < MIN_SWEEP_HZ then target_sweep = MIN_SWEEP_HZ end
    if target_sweep > 0.8 * refresh then
        return clamp(refresh / target_sweep, MIN_SUBFRAMES, 2.0)
    end
    local k_max = math.floor(refresh / MIN_SWEEP_HZ)
    local k = clamp(math.floor(refresh / target_sweep + 0.5), 2, MAX_AUTO_SUBFRAMES)
    if k > k_max and k_max >= 2 then k = k_max end
    return k + 0.0
end

local function pacing_ok(refresh, fps, k)
    if type(refresh) ~= "number" or type(fps) ~= "number" then return false, "unknown" end
    if fps <= 0 then return false, "no-fps" end
    if fps < MIN_SWEEP_HZ then return false, "slow-sweep" end
    local ratio = refresh / fps
    if type(k) == "number" and k > 0 then
        if math.abs(ratio - k) > 0.02 * k then return false, "mismatch" end
        return true, "locked"
    end
    if math.abs(ratio - math.floor(ratio + 0.5)) > 0.01 then
        return false, "noninteger"
    end
    return true, "locked"
end

local FULL_STRENGTH_SWEEP_HZ = 110
local LOW_HZ_STRENGTH        = 0.5
local MIN_AUTO_STRENGTH      = 0.25
local FAST_SWEEP_FRACTION    = 0.8
local function strength_for(refresh, sweep)
    if type(refresh) ~= "number" or refresh <= 0 then return LOW_HZ_STRENGTH end
    local k
    if type(sweep) == "number" and sweep > 0 then
        k = refresh / sweep
    else
        k = subframes_for(refresh)
        sweep = refresh / k
    end
    if sweep >= FULL_STRENGTH_SWEEP_HZ then return 1.0 end
    if sweep >= FAST_SWEEP_FRACTION * refresh then return 1.0 end
    return clamp(1.0 / math.max(k, 2.0), MIN_AUTO_STRENGTH, LOW_HZ_STRENGTH)
end

local function fmt(v, digits)
    return string.format("%." .. tostring(digits) .. "f", v)
end

local function fmt_subframes(v)
    if math.abs(v - math.floor(v + 0.5)) < 1e-4 then
        return tostring(math.floor(v + 0.5))
    end
    return fmt(v, 4)
end

local function transfer_label(tr)
    if tr == "pq" or tr == "hlg" or tr == "scrgb" then
        return tr
    end
    return "sdr"
end

local function merge_opts(existing, st)
    local ours = {
        subframes      = fmt_subframes(st.subframes),
        gain_vs_blur   = fmt(st.gain_vs_blur, 3),
        gamma          = fmt(st.gamma, 3),
        scan_direction = st.scan_direction,
        raster_mod     = fmt(st.raster_mod, 4),
        anti_retention = tostring(math.floor(st.anti_retention + 0.5)),
        slew           = fmt(st.slew, 4),
        transfer       = transfer_label(st.transfer),
        peak_nits      = fmt(st.peak_nits or 700, 1),
        beam_headroom  = fmt(st.beam_headroom or 1.0, 2),
        chroma_balance = tostring(math.floor((st.chroma_balance or 1) + 0.5)),
        strength       = fmt(effective_strength(st), 3),
        levels_limited = tostring(math.floor((st.levels_limited or 0) + 0.5)),
    }
    local out = {}
    local prefix = SHADER_NAME .. "/"
    if existing and existing ~= "" then
        for item in existing:gmatch("[^,]+") do
            local key = item:match("^([^=]+)=")
            local name = nil
            if key and key:sub(1, #prefix) == prefix then
                name = key:sub(#prefix + 1)
            end
            if not (name and ours[name] ~= nil) then
                out[#out + 1] = item
            end
        end
    end
    for _, name in ipairs(PARAMS) do
        out[#out + 1] = prefix .. name .. "=" .. ours[name]
    end
    return table.concat(out, ",")
end

-- Selectively strip crt-beam-sim/* keys while preserving any other shader's
-- live glsl-shader-opts edits, restoring any pre-existing user beam overrides.
local function strip_beam_opts(existing, restore_map)
    local out = {}
    local prefix = SHADER_NAME .. "/"
    if existing and existing ~= "" then
        for item in existing:gmatch("[^,]+") do
            local key = item:match("^([^=]+)=")
            if not (key and key:sub(1, #prefix) == prefix) then
                out[#out + 1] = item
            end
        end
    end
    if restore_map then
        for _, item in ipairs(restore_map) do
            out[#out + 1] = item
        end
    end
    return table.concat(out, ",")
end

local function capture_user_beam_opts(existing)
    local found = {}
    local prefix = SHADER_NAME .. "/"
    if existing and existing ~= "" then
        for item in existing:gmatch("[^,]+") do
            local key, val = item:match("^([^=]+)=(.*)$")
            if key and key:sub(1, #prefix) == prefix then
                found[#found + 1] = item
                local name = key:sub(#prefix + 1)
                if name == "gamma" then
                    local g = tonumber(val)
                    if g and g >= 1.0 and g <= 2.6 then
                        state.gamma = g
                        state.gamma_auto = false
                    end
                end
            end
        end
    end
    return found
end

local function transfer_summary(st)
    local rng = (st.levels_limited == 1) and " TV" or ""
    if st.transfer == "pq" then
        return string.format("PQ %gnits%s", st.peak_nits or 700, rng)
    elseif st.transfer == "scrgb" then
        return string.format("scRGB %gnits", st.peak_nits or 700)
    elseif st.transfer == "hlg" then
        return "HLG" .. rng
    end
    return string.format("SDR g%.2f%s", st.gamma or 2.2, rng)
end

local function status_line(refresh, fps)
    local white = mprt(state, 1.0, state.subframes)
    local mid = mprt(state, MID_LINEAR, state.subframes)
    local sweep = (refresh and refresh > 0) and (refresh / math.max(state.subframes, 1)) or 0
    local ok, why = pacing_ok(refresh, fps, state.subframes)
    return string.format(
        "Beam %s | %s subframes%s | gain %.2f strength %.2f headroom %.2fx | MPRT white %.2f /"
        .. " mid %.2f of %s | sweep %.1f Hz | %g fps | %s | %s",
        state.on and "ON" or "OFF", fmt_subframes(state.subframes),
        state.subframes_auto and " auto" or "",
        state.gain_vs_blur, state.strength, headroom_of(state), white, mid,
        fmt_subframes(state.subframes), sweep, fps or 0,
        ok and "pacing locked" or ("pacing " .. tostring(why)),
        transfer_summary(state))
end

-- Dirty-checked ASS OSD overlay card: vo_gpu_next caches pl_tex by change_id
-- (0 CPU raster / 0 GPU upload per frame while data is unchanged).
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
    local dur = secs or 2.5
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
            if ass_timer then ass_timer:kill() end
            ass_timer = mp.add_timeout(dur, hide_osd_card)
            return
        end
    end
    mp.osd_message(text, dur)
end

local function refresh_hz()
    local hz = mp.get_property_number("display-fps", 0)
    if type(hz) ~= "number" or hz < 20 then return nil end
    return hz
end

local function source_fps()
    local fps = mp.get_property_number("container-fps", 0)
    if type(fps) ~= "number" or fps <= 0 then return nil end
    return fps
end

local GAMMA_MAP = {
    ["linear"]   = 1.0,
    ["gamma1.8"] = 1.8,
    ["gamma2.0"] = 2.0,
    ["gamma2.2"] = 2.2,
    ["srgb"]     = 2.2,
    ["bt.1886"]  = 2.4,
    ["gamma2.4"] = 2.4,
    ["gamma2.6"] = 2.6,
}

-- Detect HOOK OUTPUT colour space: transfer (sdr/pq/hlg/scrgb), display peak
-- nits, SDR gamma, and TV limited-range encoding.
local function detect_output()
    local tgt_gamma = mp.get_property("video-target-params/gamma", "")
    local has_target = tgt_gamma ~= ""
    local prefix = has_target and "video-target-params/" or "video-out-params/"
    local out_gamma = has_target and tgt_gamma
                      or mp.get_property("video-out-params/gamma", "")

    local levels = mp.get_property(prefix .. "colorlevels", "")
    if levels == "" and has_target then
        levels = mp.get_property("video-out-params/colorlevels", "")
    end
    local limited = (levels == "limited") and 1 or 0

    if out_gamma == "pq" or out_gamma == "scrgb" then
        local peak = mp.get_property_number(prefix .. "max-luma", 0)
        if type(peak) ~= "number" or peak <= 0 or peak >= 9900 then
            local tp = mp.get_property_number("target-peak", 0)
            if type(tp) == "number" and tp > 0 and tp < 9900 then
                peak = tp
            else
                -- TrueHDR / HDR10 fallback when target-peak=0 and compositor reports 10000.
                local out_peak = mp.get_property_number("video-out-params/max-luma", 0)
                if type(out_peak) == "number" and out_peak > 0 and out_peak < 9900 then
                    peak = out_peak
                else
                    peak = 1000
                end
            end
        end
        if out_gamma == "scrgb" then
            limited = 0
        end
        return out_gamma, peak, nil, limited
    end

    if out_gamma == "hlg" then
        local peak = mp.get_property_number(prefix .. "max-luma", 0)
        if type(peak) ~= "number" or peak <= 0 or peak >= 9900 then
            peak = 1000
        end
        return "hlg", peak, nil, limited
    end

    local detected_gamma = GAMMA_MAP[out_gamma] or 2.2
    return "sdr", 100, detected_gamma, limited
end

local function render_fps()
    local fps = mp.get_property_number("estimated-vf-fps", 0)
    if type(fps) ~= "number" or fps <= 0 then return source_fps() end
    return fps
end

local function file_exists(path)
    local f = io.open(path, "r")
    if f then f:close(); return true end
    return false
end

local function present_shader_path()
    local native = (type(mp.get_property_native) == "function")
                   and mp.get_property_native("glsl-shaders", nil) or nil
    if type(native) == "table" then
        for _, item in ipairs(native) do
            if type(item) == "string" and item:find(SHADER_NAME, 1, true) then
                return item
            end
        end
        return nil
    end
    local list = (mp.get_property("glsl-shaders", "") or ""):gsub("%s+$", "")
    for group in list:gmatch("[^,;]+") do
        if group:match("^%a:[\\/]") then
            if group:find(SHADER_NAME, 1, true) then return group end
        else
            for item in group:gmatch("[^:]+") do
                if item:find(SHADER_NAME, 1, true) then return item end
            end
        end
    end
    return nil
end

local function shader_present()
    return present_shader_path() ~= nil
end

local active_shader_path = nil
local function resolve_shader_path()
    local expanded = SHADER_PATH
    if type(mp.command_native) == "function" then
        local ok, value = pcall(mp.command_native, { "expand-path", SHADER_PATH })
        if ok and type(value) == "string" and value ~= "" then expanded = value end
    end
    if file_exists(expanded) then return expanded end
    for _, cand in ipairs({
        "/usr/share/mpv-dovi-vfx/shaders/crt-beam-sim.glsl",
        "/etc/mpv/shaders/crt-beam-sim.glsl",
    }) do
        if file_exists(cand) then return cand end
    end
    return SHADER_PATH
end

local function apply_opts()
    local current = mp.get_property("glsl-shader-opts", "") or ""
    local merged = merge_opts(current, state)
    if merged ~= current then
        mp.set_property("glsl-shader-opts", merged)
    end
end

-- Event-driven vf cache (zero mp.get_property_native("vf") polling per second).
local vf_cache_valid = false
local cached_vfg_entry = nil

local function extract_vfg_from_table(vf)
    for _, entry in ipairs(vf) do
        if (entry.name == "vfg" or entry.label == "vfg") and entry.enabled ~= false then
            return entry
        end
    end
    return nil
end

local function extract_vfg_from_string(chain)
    for item in chain:gmatch("[^,]+") do
        if item:sub(1, 1) ~= "!" then
            local label = item:match("^@([^:]+):")
            local body = item:gsub("^@[^:]+:", "")
            if body == "vfg" or body:sub(1, 4) == "vfg:" or body:sub(1, 4) == "vfg=" then
                return { name = "vfg", label = label or "vfg", chain = item }
            end
        end
    end
    return nil
end

local function update_vf_cache(vf)
    if type(vf) == "table" then
        cached_vfg_entry = extract_vfg_from_table(vf)
        vf_cache_valid = true
        return cached_vfg_entry
    end
    local native = (type(mp.get_property_native) == "function")
                   and mp.get_property_native("vf", nil) or nil
    if type(native) == "table" then
        cached_vfg_entry = extract_vfg_from_table(native)
    else
        cached_vfg_entry = extract_vfg_from_string(mp.get_property("vf", "") or "")
    end
    vf_cache_valid = true
    return cached_vfg_entry
end

local function vfg_entry()
    if vf_cache_valid then
        return cached_vfg_entry
    end
    return update_vf_cache(nil)
end

-- Delayed-present ducking & 10 Hz active poll timer (zero MP_EVENT_TICK).
local duck_timer = nil
local active_timer = nil
local poll_ticks = 0
local observers_attached = false
local video_change_timer = nil
local video_change_pending = false
local last_drop = {}

local function duck_tick()
    if not state.on then
        if duck_timer then duck_timer:kill(); duck_timer = nil end
        state.duck = 0.0
        return
    end
    local target = (now() < (state.duck_until or 0.0)) and 1.0 or 0.0
    local old = state.duck or 0.0
    local duration = (target > old) and DUCK_FADE_DOWN_SEC or DUCK_FADE_UP_SEC
    local step = DUCK_TICK_SEC / math.max(duration, DUCK_TICK_SEC)
    if state.duck < target then
        state.duck = math.min(target, state.duck + step)
    elseif state.duck > target then
        state.duck = math.max(target, state.duck - step)
    end
    if state.duck ~= old then apply_opts() end
    if target == 0.0 and state.duck == 0.0 and duck_timer then
        duck_timer:kill()
        duck_timer = nil
    end
end

local function ensure_duck_timer()
    if duck_timer or not state.on then return end
    duck_timer = mp.add_periodic_timer(DUCK_TICK_SEC, duck_tick)
end

local function on_drop_counter(name, value)
    if not state.on or not state.autotune then return end
    if type(value) ~= "number" then return end
    local previous = last_drop[name]
    last_drop[name] = value
    if previous == nil or value <= previous then return end
    state.duck_until = math.max(state.duck_until or 0.0, now() + DUCK_HOLD_SEC)
    ensure_duck_timer()
end

local function poll_drops()
    if not state.on or not state.autotune then return end
    on_drop_counter("vo-delayed-frame-count", mp.get_property_number("vo-delayed-frame-count", nil))
    on_drop_counter("frame-drop-count", mp.get_property_number("frame-drop-count", nil))
end

local function recompute()
    local refresh, fps = refresh_hz(), render_fps()
    if state.subframes_auto then
        state.subframes = subframes_for(refresh, state.sweep_hz)
    end
    if state.gain_auto then
        state.gain_vs_blur = AUTO_GAIN
    end
    if state.strength_auto then
        local sweep = (type(refresh) == "number" and refresh > 0)
                      and refresh / math.max(state.subframes, MIN_SUBFRAMES)
                      or nil
        state.strength = strength_for(refresh, sweep)
    end
    local transfer, peak, detected_gamma, limited = detect_output()
    state.transfer = transfer
    state.peak_nits = peak
    state.levels_limited = limited or 0
    if state.gamma_auto and detected_gamma then
        state.gamma = detected_gamma
    end
    return refresh, fps
end

local function restore_property(name)
    local value = saved[name]
    if value ~= nil then
        mp.set_property(name, value)
        saved[name] = nil
    end
end

local function configured_vfg_out_fps()
    local entry = vfg_entry()
    if not entry then return "0" end
    local v = entry.params and entry.params["out-fps"]
    if v ~= nil then return tostring(v) end
    if type(entry.chain) == "string" then
        local m = entry.chain:match("out%-fps=([%d%.]+)")
        if m then return m end
    end
    return "0"
end

-- Point VFG at display/subframes fps (float timestep mode) and lazily capture
-- saved.vfg_out_fps whenever it is nil (covers early enable and vfg-toggle).
local function retarget_vfg(refresh, k)
    local entry = vfg_entry()
    if vfg_user_off or not entry then return false end
    if type(refresh) ~= "number" or refresh < 20 or not k or k < MIN_SUBFRAMES then
        return false
    end
    if saved.vfg_out_fps == nil then
        saved.vfg_out_fps = configured_vfg_out_fps()
    end
    local target = refresh / k
    local target_str = string.format("%.17g", target)
    if target_str ~= last_vfg_out_fps then
        last_vfg_out_fps = target_str
        mp.commandv("vf-command", entry.label or entry.name or "vfg", "out-fps", target_str)
    end
    return true
end

local function apply_targets(refresh_override)
    local refresh = refresh_override or refresh_hz()
    local k = state.subframes
    local retargeted = false
    if state.on then
        retargeted = retarget_vfg(refresh, k)
        apply_opts()
    end
    return refresh, retargeted
end

local function autotune_tick()
    if not state.on or not state.autotune then return end
    if mp.get_property_bool("pause", false) then return end
    if vfg_user_off or not vfg_entry() then return end
    local display = prop_number("estimated-display-fps", 0)
    local vf = prop_number("estimated-vf-fps", 0)
    local k = state.subframes
    if display < 20 or vf <= 0 or type(k) ~= "number" or k <= 0 then return end

    local nominal = refresh_hz()
    if nominal and math.abs(display - nominal) / nominal > 0.02 then
        state.display_bad = (state.display_bad or 0) + 1
    else
        state.display_bad = 0
    end
    if state.display_bad >= 3 and state.subframes_auto then
        local k2 = subframes_for(display, state.sweep_hz)
        if math.abs(k2 - state.subframes) >= 0.05 then
            state.subframes = k2
            if state.strength_auto then
                state.strength = strength_for(display, display / k2)
            end
            state.display_bad = 0
            last_vfg_out_fps = nil
            apply_targets(display)
            publish_menu_state()
            return
        end
    end

    local expected = display / k
    local err = math.abs(expected - vf) / expected
    if err <= SYNC_ERR_FRACTION then
        state.sync_bad = 0
        state.sync_attempts = 0
        state.sync_last = nil
        return
    end
    state.sync_bad = (state.sync_bad or 0) + 1
    if state.sync_bad < SYNC_BAD_TICKS then return end
    local t = now()
    if state.sync_last and (t - state.sync_last) < SYNC_RETRY_SEC then return end
    if (state.sync_attempts or 0) >= SYNC_RETRY_MAX then return end
    state.sync_attempts = (state.sync_attempts or 0) + 1
    state.sync_last = t
    last_vfg_out_fps = nil
    retarget_vfg(display, k)
end

local function active_poll_tick()
    if not state.on then return end
    poll_drops()
    poll_ticks = poll_ticks + 1
    if poll_ticks >= AUTOTUNE_EVERY then
        poll_ticks = 0
        autotune_tick()
    end
end

local function sync_temporal_dither()
    if not state.on then return end
    -- OLED (anti_retention == 0) benefits from temporal dithering during rolling
    -- scans to prevent static spatial dither pattern lock; LCD keeps user setting.
    if state.anti_retention == 0 then
        if mp.get_property("temporal-dither", "no") ~= "yes" then
            if saved["temporal-dither"] == nil then
                saved["temporal-dither"] = mp.get_property("temporal-dither", "no")
            end
            mp.set_property("temporal-dither", "yes")
        end
    else
        restore_property("temporal-dither")
    end
end

local function ensure_subframes_rendered()
    if mp.get_property("interpolation", "no") ~= "yes" then
        if saved.interpolation == nil then
            saved.interpolation = mp.get_property("interpolation", "no")
        end
        mp.set_property("interpolation", "yes")
    end
    if mp.get_property("video-sync", "") ~= "display-resample" then
        if saved["video-sync"] == nil then
            saved["video-sync"] = mp.get_property("video-sync", "")
        end
        mp.set_property("video-sync", "display-resample")
    end
    if mp.get_property("tscale", "") ~= "oversample" then
        if saved.tscale == nil then
            saved.tscale = mp.get_property("tscale", "")
        end
        mp.set_property("tscale", "oversample")
    end
    local vo = mp.get_property("current-vo", "")
    local vo_opt = mp.get_property("vo", "")
    if vo ~= "" and vo ~= "gpu-next" and vo_opt ~= "" then
        if saved.vo == nil then saved.vo = vo_opt end
        mp.set_property("vo", "gpu-next")
    end
    if mp.get_property("hdr-compute-peak", "auto") ~= "no" then
        if saved["hdr-compute-peak"] == nil then
            saved["hdr-compute-peak"] = mp.get_property("hdr-compute-peak", "auto")
        end
        mp.set_property("hdr-compute-peak", "no")
    end
    if mp.get_property("blend-subtitles", "no") ~= "no" then
        if saved["blend-subtitles"] == nil then
            saved["blend-subtitles"] = mp.get_property("blend-subtitles", "no")
        end
        mp.set_property("blend-subtitles", "no")
    end
    sync_temporal_dither()
end

local function cancel_pending_video_change()
    if video_change_timer then
        video_change_timer:kill()
        video_change_timer = nil
    end
    video_change_pending = false
end

-- Dynamic observers (attached ONLY while Beam is enabled -> zero idle overhead).
local function flush_video_change()
    cancel_pending_video_change()
    if not state.on then return end
    state.sync_bad = 0
    state.sync_attempts = 0
    state.sync_last = nil
    state.display_bad = 0
    active_shader_path = active_shader_path or present_shader_path() or resolve_shader_path()
    if not shader_present() then
        mp.commandv("change-list", "glsl-shaders", "append", active_shader_path)
    end
    ensure_subframes_rendered()
    recompute()
    apply_targets()
    publish_menu_state()
end

-- Coalesce burst property notifications (file open / HDR reconfig) into one microtask.
local function schedule_video_change()
    if not state.on or video_change_pending then return end
    video_change_pending = true
    video_change_timer = mp.add_timeout(0, flush_video_change)
end

local function on_guarded_property()
    if not state.on then return end
    ensure_subframes_rendered()
end

local function on_vf_change(_, vf)
    update_vf_cache(vf)
end

local function attach_observers()
    if observers_attached then return end
    observers_attached = true
    poll_ticks = 0
    update_vf_cache(nil)
    mp.observe_property("video-target-params/gamma", "string", schedule_video_change)
    mp.observe_property("video-target-params/max-luma", "number", schedule_video_change)
    mp.observe_property("video-target-params/colorlevels", "string", schedule_video_change)
    mp.observe_property("video-out-params/gamma", "string", schedule_video_change)
    mp.observe_property("video-out-params/colorlevels", "string", schedule_video_change)
    mp.observe_property("display-fps", "number", schedule_video_change)
    mp.observe_property("blend-subtitles", "string", on_guarded_property)
    mp.observe_property("hdr-compute-peak", "string", on_guarded_property)
    mp.observe_property("video-sync", "string", on_guarded_property)
    mp.observe_property("interpolation", "string", on_guarded_property)
    mp.observe_property("tscale", "string", on_guarded_property)
    mp.observe_property("vf", "native", on_vf_change)
    if not active_timer then
        active_timer = mp.add_periodic_timer(POLL_TICK_SEC, active_poll_tick)
    end
end

local function detach_observers()
    if not observers_attached then return end
    observers_attached = false
    cancel_pending_video_change()
    vf_cache_valid = false
    cached_vfg_entry = nil
    if active_timer then
        active_timer:kill()
        active_timer = nil
    end
    if type(mp.unobserve_property) == "function" then
        mp.unobserve_property(schedule_video_change)
        mp.unobserve_property(on_guarded_property)
        mp.unobserve_property(on_vf_change)
    end
end

local function enable()
    if state.on then return end
    state.on = true
    last_vfg_out_fps = nil
    state.duck = 0.0
    state.duck_until = 0.0
    state.sync_bad = 0
    state.sync_attempts = 0
    state.sync_last = nil
    state.display_bad = 0
    last_drop = {
        ["vo-delayed-frame-count"] = mp.get_property_number("vo-delayed-frame-count", 0) or 0,
        ["frame-drop-count"] = mp.get_property_number("frame-drop-count", 0) or 0,
    }

    saved_beam_opts = capture_user_beam_opts(mp.get_property("glsl-shader-opts", ""))
    update_vf_cache(nil)
    if not vfg_user_off and vfg_entry() and saved.vfg_out_fps == nil then
        saved.vfg_out_fps = configured_vfg_out_fps()
    end
    ensure_subframes_rendered()
    active_shader_path = present_shader_path() or resolve_shader_path()
    if not shader_present() then
        mp.commandv("change-list", "glsl-shaders", "append", active_shader_path)
    end

    attach_observers()

    local refresh, fps = recompute()
    local _, retargeted = apply_targets()
    if retargeted and refresh and state.subframes and state.subframes >= MIN_SUBFRAMES then
        fps = refresh / state.subframes
    end
    publish_menu_state()

    local text = status_line(refresh, fps)
    if not refresh then
        text = text .. "\nrefresh unknown: assuming 4 subframes"
    end
    if state.transfer == "pq" or state.transfer == "scrgb" then
        text = text .. string.format("\n%s output: linear-light budget, peak %g nits",
                                     state.transfer:upper(), state.peak_nits or 700)
    end
    osd(text, 3.5)
end

local function disable()
    if not state.on then return end
    local vfg = vfg_entry()
    state.on = false
    detach_observers()
    if duck_timer then duck_timer:kill(); duck_timer = nil end
    state.duck = 0.0
    state.duck_until = 0.0
    last_drop = {}
    state.sync_bad = 0
    state.sync_attempts = 0
    state.sync_last = nil
    state.display_bad = 0

    local loaded = present_shader_path() or active_shader_path
    if loaded then
        mp.commandv("change-list", "glsl-shaders", "remove", loaded)
    end
    active_shader_path = nil

    -- Strip only crt-beam-sim/* keys so other shaders' live options survive.
    local current_opts = mp.get_property("glsl-shader-opts", "") or ""
    local cleaned = strip_beam_opts(current_opts, saved_beam_opts)
    if cleaned ~= current_opts then
        mp.set_property("glsl-shader-opts", cleaned)
    end
    saved_beam_opts = {}

    restore_property("interpolation")
    restore_property("video-sync")
    restore_property("tscale")
    restore_property("hdr-compute-peak")
    restore_property("blend-subtitles")
    restore_property("temporal-dither")
    restore_property("vo")
    if saved.vfg_out_fps and vfg then
        mp.commandv("vf-command", vfg.label or vfg.name or "vfg", "out-fps", saved.vfg_out_fps)
    end
    saved = {}
    last_vfg_out_fps = nil
    publish_menu_state()
    osd("Beam OFF", 1.5)
end

local function toggle()
    if state.on then disable() else enable() end
end

local function tuned(message, retarget)
    if state.on then
        if retarget then
            recompute()
            apply_targets()
        else
            apply_opts()
        end
    end
    publish_menu_state()
    osd(message .. "\n" .. status_line(refresh_hz(), render_fps()), 2.5)
end

local function set_sweep_hz(hz)
    local refresh = refresh_hz()
    if not refresh then return false end
    if hz < MIN_SWEEP_HZ then hz = MIN_SWEEP_HZ end
    local k = subframes_for(refresh, hz)
    state.sweep_hz = refresh / k
    state.subframes_auto = false
    state.subframes = k
    tuned(string.format("Beam sweep: %.1f Hz (k=%s of %.1f Hz)",
        refresh / k, fmt_subframes(k), refresh), true)
    return true
end

local function cycle_subframes()
    state.subframes_auto = false
    local next_k = SUBFRAME_STEPS[1]
    for _, k in ipairs(SUBFRAME_STEPS) do
        if k > state.subframes + 0.5 then
            next_k = k
            break
        end
    end
    state.subframes = clamp(next_k, 2, MAX_SUBFRAMES) + 0.0
    tuned("Beam subframes: " .. fmt_subframes(state.subframes), true)
end

local function toggle_subframes_auto()
    state.subframes_auto = not state.subframes_auto
    if state.subframes_auto then
        state.subframes = subframes_for(refresh_hz(), state.sweep_hz)
    end
    tuned("Beam subframes: " .. (state.subframes_auto and "auto" or "manual"), true)
end

local function toggle_gain_auto()
    state.gain_auto = not state.gain_auto
    if state.gain_auto then
        state.gain_vs_blur = AUTO_GAIN
    end
    tuned(string.format("Beam gain vs blur: %.3f (%s)",
        state.gain_vs_blur, state.gain_auto and "auto" or "manual"))
end

local function reset_auto()
    state.subframes_auto = true
    state.gain_auto = true
    state.gain_vs_blur = AUTO_GAIN
    state.strength_auto = true
    recompute()
    tuned("Beam: subframes, gain, and strength reset to auto", true)
end

local function adjust_gain(delta)
    state.gain_auto = false
    state.gain_vs_blur = clamp(state.gain_vs_blur + delta, 0.01, 1.0)
    tuned(string.format("Beam gain vs blur: %.3f", state.gain_vs_blur))
end

local function adjust_headroom(delta)
    state.beam_headroom = clamp(state.beam_headroom + delta, 1.0, 8.0)
    tuned(string.format("Beam headroom: %.2fx%s", state.beam_headroom,
        (state.transfer == "pq" or state.transfer == "scrgb") and "" or " (SDR/HLG ignores it)"))
end

local function adjust_strength(delta)
    state.strength_auto = false
    state.strength = clamp(state.strength + delta, 0.0, 1.0)
    tuned(string.format("Beam strength: %.2f (%.0f%% modulation)",
        state.strength, state.strength * 100))
end

local function toggle_chroma_balance()
    state.chroma_balance = (state.chroma_balance == 1) and 0 or 1
    tuned("Beam chroma balance: " .. ((state.chroma_balance == 1)
        and "on (one window, no colour fringing)"
        or "off (per-channel windows, shortest MPRT)"))
end

local function cycle_direction()
    for i, name in ipairs(DIRECTIONS) do
        if name == state.scan_direction then
            state.scan_direction = DIRECTIONS[(i % #DIRECTIONS) + 1]
            tuned("Beam sweep: " .. state.scan_direction)
            return
        end
    end
    state.scan_direction = DIRECTIONS[1]
    tuned("Beam sweep: " .. state.scan_direction)
end

local function toggle_anti_retention()
    state.anti_retention = (state.anti_retention == 0) and 1 or 0
    sync_temporal_dither()
    tuned("Beam anti-retention: " .. (state.anti_retention == 1 and "on (LCD)" or "off (OLED)"))
end

local function set_autotune(enabled)
    state.autotune = enabled == true
    if not state.autotune then
        if duck_timer then duck_timer:kill(); duck_timer = nil end
        state.duck = 0.0
        state.duck_until = 0.0
        state.sync_bad = 0
        state.sync_attempts = 0
        state.sync_last = nil
        state.display_bad = 0
        if state.on then apply_opts() end
    end
    publish_menu_state()
    osd(state.autotune and "Beam autotune: on" or "Beam autotune: off (drop muting disabled)", 2.5)
end

local function toggle_autotune()
    set_autotune(not state.autotune)
end

local function adjust_raster(delta)
    state.raster_mod = clamp(state.raster_mod + delta, -1.0, 1.0)
    tuned(string.format("Beam raster shift: %.2f sweep", state.raster_mod))
end

local function show_status()
    recompute()
    if state.on then apply_opts() end
    publish_menu_state()
    local r = refresh_hz()
    local f = render_fps()
    local src = source_fps()
    local health = ""
    if src and f then
        health = string.format("\nPipeline: source %.2f fps -> render %.2f fps | dir=%s | chroma=%s | dither=%s",
            src, f, state.scan_direction,
            state.chroma_balance == 1 and "locked" or "per-ch",
            mp.get_property("temporal-dither", "no"))
    end
    osd(status_line(r, f) .. health, 3.5)
end

local function on_video_reconfig()
    if not state.on then return end
    last_vfg_out_fps = nil
    update_vf_cache(nil)
    flush_video_change()
end

local function on_file_loaded()
    vfg_user_off = false
    -- Clear per-file auto-profile snapshots (e.g. [HDR] hdr-compute-peak /
    -- blend-subtitles) so disabling Beam on a later Dolby Vision file never
    -- restores a prior static-HDR10 file's hdr-compute-peak=yes.
    if state.on then
        saved["hdr-compute-peak"] = nil
        saved["blend-subtitles"] = nil
    end
    on_video_reconfig()
end

mp.register_event("file-loaded", on_file_loaded)
mp.register_event("video-reconfig", on_video_reconfig)

-- Zero-overlap default hotkeys matching input.conf & etc/menu.conf shortcuts.
mp.add_key_binding("Ctrl+Alt+b",       "beam-toggle",                toggle)
mp.add_key_binding(nil,                "beam-on",                    enable)
mp.add_key_binding(nil,                "beam-off",                   disable)
mp.add_key_binding("Ctrl+Alt+Shift+b", "beam-subframes-cycle",       cycle_subframes)
mp.add_key_binding("Ctrl+Alt+r",       "beam-reset-auto",            reset_auto)
mp.add_key_binding("Ctrl+Alt+4",       "beam-subframes-auto",        toggle_subframes_auto)
mp.add_key_binding("Ctrl+Alt+3",       "beam-gain-auto",             toggle_gain_auto)
mp.add_key_binding("Ctrl+Alt+w",       "beam-headroom-up",           function() adjust_headroom(0.25) end)
mp.add_key_binding("Ctrl+Alt+Shift+w", "beam-headroom-down",         function() adjust_headroom(-0.25) end)
mp.add_key_binding("Ctrl+Alt+g",       "beam-gain-up",               function() adjust_gain(0.025) end)
mp.add_key_binding("Ctrl+Alt+Shift+g", "beam-gain-down",             function() adjust_gain(-0.025) end)
mp.add_key_binding("Ctrl+Alt+z",       "beam-strength-up",           function() adjust_strength(0.05) end)
mp.add_key_binding("Ctrl+Alt+Shift+z", "beam-strength-down",         function() adjust_strength(-0.05) end)
mp.add_key_binding("Ctrl+Alt+y",       "beam-direction-cycle",       cycle_direction)
mp.add_key_binding("Ctrl+Alt+Shift+c", "beam-chroma-toggle",         toggle_chroma_balance)
mp.add_key_binding("Ctrl+Alt+Shift+v", "beam-anti-retention-toggle", toggle_anti_retention)
mp.add_key_binding("Ctrl+Alt+j",       "beam-raster-up",             function() adjust_raster(0.05) end)
mp.add_key_binding("Ctrl+Alt+Shift+j", "beam-raster-down",           function() adjust_raster(-0.05) end)
mp.add_key_binding(nil,                "beam-autotune-toggle",       toggle_autotune)
mp.add_key_binding("Ctrl+Alt+v",       "beam-status",                show_status)

mp.register_script_message("beam", function(cmd, arg1)
    cmd = (cmd or ""):lower()
    if cmd == "toggle" then
        toggle()
    elseif cmd == "on" then
        enable()
    elseif cmd == "off" then
        disable()
    elseif cmd == "vfg-off" then
        vfg_user_off = true
        saved.vfg_out_fps = nil
        last_vfg_out_fps = nil
    elseif cmd == "retarget" then
        vfg_user_off = false
        on_video_reconfig()
    elseif cmd == "reset-auto" then
        reset_auto()
    elseif cmd == "sweep" then
        local hz = tonumber(arg1)
        if hz and hz > 0 then
            set_sweep_hz(hz)
        else
            osd("beam sweep: need Hz, e.g. script-message beam sweep 60", 3)
        end
    elseif cmd == "k" then
        local k = tonumber(arg1)
        if k then
            state.subframes_auto = false
            state.subframes = clamp(k, MIN_SUBFRAMES, MAX_AUTO_SUBFRAMES) + 0.0
            tuned("Beam subframes: " .. fmt_subframes(state.subframes), true)
        end
    elseif cmd == "subframes" then
        local k = tonumber(arg1)
        if k then
            state.subframes_auto = false
            state.subframes = clamp(k, MIN_SUBFRAMES, MAX_SUBFRAMES) + 0.0
            tuned("Beam subframes: " .. fmt_subframes(state.subframes), true)
        else
            cycle_subframes()
        end
    elseif cmd == "gain" or cmd == "gain_vs_blur" then
        if arg1 == "auto" then
            state.gain_auto = true
            state.gain_vs_blur = AUTO_GAIN
            tuned(string.format("Beam gain vs blur: %.3f (auto)", state.gain_vs_blur))
        else
            local v = tonumber(arg1)
            if v then
                state.gain_auto = false
                state.gain_vs_blur = clamp(v, 0.01, 1.0)
                tuned(string.format("Beam gain vs blur: %.3f", state.gain_vs_blur))
            end
        end
    elseif cmd == "gain-auto" then
        toggle_gain_auto()
    elseif cmd == "gamma" then
        if arg1 == "auto" then
            state.gamma_auto = true
            recompute()
            tuned(string.format("Beam gamma: %.2f (auto)", state.gamma))
        else
            local g = tonumber(arg1)
            if g then
                state.gamma_auto = false
                state.gamma = clamp(g, 1.0, 2.6)
                tuned(string.format("Beam gamma: %.2f", state.gamma))
            else
                osd("beam gamma: need 1.0..2.6 or auto", 3)
            end
        end
    elseif cmd == "chroma" or cmd == "chroma_balance" then
        local v = tonumber(arg1)
        if v ~= nil then
            state.chroma_balance = (v >= 0.5) and 1 or 0
            tuned("Beam chroma balance: " .. ((state.chroma_balance == 1)
                and "on (one window, no colour fringing)"
                or "off (per-channel windows, shortest MPRT)"))
        else
            toggle_chroma_balance()
        end
    elseif cmd == "strength" then
        local v = tonumber(arg1)
        if v then
            state.strength = clamp(v, 0.0, 1.0)
            state.strength_auto = false
            tuned(string.format("Beam strength: %.2f (%.0f%% modulation)",
                state.strength, state.strength * 100))
        else
            state.strength_auto = true
            local refresh = refresh_hz()
            local sweep = refresh and refresh / math.max(state.subframes, MIN_SUBFRAMES) or nil
            state.strength = strength_for(refresh, sweep)
            tuned(string.format("Beam strength: %.2f (auto)", state.strength))
        end
    elseif cmd == "headroom" or cmd == "beam_headroom" then
        local v = tonumber(arg1)
        if v then
            state.beam_headroom = clamp(v, 1.0, 8.0)
            tuned(string.format("Beam headroom: %.2fx%s", state.beam_headroom,
                (state.transfer == "pq" or state.transfer == "scrgb") and "" or " (SDR/HLG ignores it)"))
        end
    elseif cmd == "direction" then
        local found = false
        for _, name in ipairs(DIRECTIONS) do
            if name == arg1 then found = true end
        end
        if found then
            state.scan_direction = arg1
            tuned("Beam sweep: " .. state.scan_direction)
        else
            cycle_direction()
        end
    elseif cmd == "raster" then
        local v = tonumber(arg1)
        if v then
            state.raster_mod = clamp(v, -1.0, 1.0)
            tuned(string.format("Beam raster shift: %.2f sweep", state.raster_mod))
        end
    elseif cmd == "slew" then
        local v = tonumber(arg1)
        if v then
            state.slew = clamp(v, 0.0, 0.02)
            state.anti_retention = (state.slew > 0) and 1 or 0
            sync_temporal_dither()
            tuned(string.format("Beam slew: %.3f sweep%s", state.slew,
                state.anti_retention == 1 and " (band rolls)" or ""), true)
        else
            osd("beam slew: need a value, e.g. script-message beam slew 0.02", 3)
        end
    elseif cmd == "autotune-toggle" then
        toggle_autotune()
    elseif cmd == "autotune" then
        if arg1 == "off" or arg1 == "0" then
            set_autotune(false)
        elseif arg1 == "toggle" then
            toggle_autotune()
        else
            set_autotune(true)
        end
    elseif cmd == "status" or cmd == "info" then
        show_status()
    else
        osd("beam: toggle, on, off, reset-auto, k <n>, sweep <hz>, subframes <n>, gain <f|auto>, headroom <f>, strength [f], gamma <f|auto>, chroma [0|1], direction <name>, raster <f>, slew <f>, autotune [on|off|toggle], status", 4)
    end
end)

-- Publish initial state once at script load (zero timers, zero observers).
publish_menu_state()

-- Exposed for tests/beam-sim.lua; mpv ignores the return value.
return {
    state = state,
    saved = saved,
    mprt = mprt,
    headroom_of = headroom_of,
    subframes_for = subframes_for,
    pacing_ok = pacing_ok,
    render_fps = render_fps,
    detect_output = detect_output,
    retarget_vfg = retarget_vfg,
    set_sweep_hz = set_sweep_hz,
    apply_targets = apply_targets,
    strength_for = strength_for,
    merge_opts = merge_opts,
    strip_beam_opts = strip_beam_opts,
    status_line = status_line,
    enable = enable,
    disable = disable,
    toggle = toggle,
    reset_auto = reset_auto,
    toggle_gain_auto = toggle_gain_auto,
    toggle_autotune = toggle_autotune,
    recompute = recompute,
    on_video_change = flush_video_change,
    schedule_video_change = schedule_video_change,
    on_file_loaded = on_file_loaded,
    autotune_tick = autotune_tick,
    poll_drops = poll_drops,
    on_drop_counter = on_drop_counter,
    duck_tick = duck_tick,
    effective_strength = effective_strength,
    publish_menu_state = publish_menu_state,
}
