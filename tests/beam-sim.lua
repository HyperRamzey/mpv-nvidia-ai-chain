-- Unit tests for scripts/beam-sim.lua, run with plain lua5.1 / luajit:
--     lua5.1 tests/beam-sim.lua

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local script = root .. "/scripts/beam-sim.lua"

local function equal(actual, expected, label)
    assert(actual == expected, string.format("%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)))
end

local function near(actual, expected, label, eps)
    eps = eps or 1e-6
    assert(type(actual) == "number" and math.abs(actual - expected) < eps,
        string.format("%s: expected %.6f, got %s", label, expected, tostring(actual)))
end

local function contains(haystack, needle, label)
    assert(type(haystack) == "string" and haystack:find(needle, 1, true),
        string.format("%s: %q does not contain %q", label, tostring(haystack), needle))
end

local function missing(haystack, needle, label)
    assert(type(haystack) == "string" and not haystack:find(needle, 1, true),
        string.format("%s: %q must not contain %q", label, tostring(haystack), needle))
end

local function new_player(initial)
    local player = {
        props = {},
        calls = {},
        observed = {},
        events = {},
        bindings = {},
        messages = {},
        timers = {},
        osd = nil,
    }
    for k, v in pairs(initial or {}) do player.props[k] = v end

    local mp = {}
    function mp.get_property(name, default)
        local v = player.props[name]
        if v == nil then return default, "property unavailable" end
        return v
    end
    function mp.get_property_number(name, default)
        local v = tonumber(player.props[name])
        if v == nil then return default, "property unavailable" end
        return v
    end
    function mp.get_property_native(name, default)
        if player.native and player.native[name] ~= nil then
            return player.native[name]
        end
        return default
    end
    function mp.set_property(name, value)
        player.props[name] = value
        player.calls[#player.calls + 1] = { "set", name, value }
    end
    function mp.commandv(...)
        local args = { ... }
        player.calls[#player.calls + 1] = args
        if args[1] == "change-list" and args[2] == "glsl-shaders" then
            local op, path = args[3], args[4]
            local cur = player.props["glsl-shaders"] or ""
            local sep = player.shader_sep or (cur:find(":", 1, true) and ":" or ",")
            local list = {}
            for item in cur:gmatch("[^,:]+") do
                if item ~= path then list[#list + 1] = item end
            end
            if op == "append" then list[#list + 1] = path end
            player.props["glsl-shaders"] = table.concat(list, sep)
            if player.native and type(player.native["glsl-shaders"]) == "table" then
                player.native["glsl-shaders"] = list
            end
        end
    end
    function mp.osd_message(text, secs)
        player.osd = text
        player.osd_secs = secs
    end
    function mp.observe_property(name, _, callback)
        player.observed[name] = callback
    end
    function mp.unobserve_property(callback)
        for k, v in pairs(player.observed) do
            if v == callback then player.observed[k] = nil end
        end
    end
    function mp.get_property_bool(name, default)
        local v = player.props[name]
        if v == nil then return default, "property unavailable" end
        if type(v) == "boolean" then return v end
        return v == "yes" or v == "true" or v == 1
    end
    player.now = 0.0
    function mp.get_time() return player.now end
    function mp.add_periodic_timer(sec, callback)
        local timer = {
            sec = sec,
            killed = false,
            kill = function(self) self.killed = true end,
        }
        player.timers[#player.timers + 1] = { timer = timer, callback = callback }
        return timer
    end
    function mp.add_timeout(_, _) return { kill = function() end } end
    function mp.register_event(name, callback)
        player.events[name] = callback
    end
    function mp.add_key_binding(_, name, callback)
        player.bindings[name] = callback
    end
    function mp.register_script_message(name, callback)
        player.messages[name] = callback
    end

    _G.mp = mp
    player.api = dofile(script)

    function player.count(...)
        local wanted, n = { ... }, 0
        for _, call in ipairs(player.calls) do
            local match = #call >= #wanted
            for i = 1, #wanted do
                if call[i] ~= wanted[i] then match = false end
            end
            if match then n = n + 1 end
        end
        return n
    end

    return player
end

local function opts_of(player)
    return player.props["glsl-shader-opts"] or ""
end

local function last_out_fps(player)
    for i = #player.calls, 1, -1 do
        local c = player.calls[i]
        if c[1] == "vf-command" and c[2] == "vfg" and c[3] == "out-fps" then
            return tonumber(c[4])
        end
    end
end

local function sdr(refresh, fps, extra)
    local props = {
        ["display-fps"] = refresh,
        ["container-fps"] = fps,
        ["interpolation"] = "no",
        ["video-sync"] = "audio",
        ["temporal-dither"] = "no",
        ["video-out-params/gamma"] = "bt.1886",
        ["glsl-shaders"] = "",
        ["glsl-shader-opts"] = "",
        ["vf"] = "",
    }
    for k, v in pairs(extra or {}) do props[k] = v end
    return props
end

-- 1. Lazy lifecycle (DEAD-L3-08): 0 observers & 0 timers when OFF
do
    local player = new_player(sdr(240, 24))
    equal(#player.timers, 0, "lazy: no periodic timers created when beam is OFF")
    equal(next(player.observed), nil, "lazy: no property observers attached when beam is OFF")

    player.api.enable()
    assert(#player.timers >= 1 and not player.timers[1].timer.killed, "lazy: autotune timer starts on enable")
    assert(player.observed["display-fps"] ~= nil, "lazy: observers attach on enable")

    player.api.disable()
    assert(player.timers[1].timer.killed, "lazy: autotune timer killed on disable")
    equal(next(player.observed), nil, "lazy: observers detached on disable")
end

-- 2. MPRT math matching crt-beam-sim.glsl (BUG-L3-01)
do
    local api = new_player().api
    near(api.mprt({ subframes = 4, transfer = "sdr" }, 1.0, 4), 4.0, "mprt SDR white")
    near(api.mprt({ subframes = 4, transfer = "sdr" }, 0.216, 4), 0.864, "mprt SDR mid")
    -- PQ 350 nits on 700-nit display (mc = 0.5) MUST have MPRT < k (not 4.0!)
    local pq_mid = api.mprt({ subframes = 4, transfer = "pq", peak_nits = 700, beam_headroom = 1.0 }, 0.5, 4)
    assert(pq_mid < 3.2 and pq_mid > 2.5, "mprt PQ 350 nits compresses below full sweep: " .. tostring(pq_mid))
    -- ST.2084 10,000-nit ceiling clamp: peak=4000, headroom=4 -> effective max_flash=2.5
    near(api.headroom_of({ transfer = "pq", peak_nits = 4000, beam_headroom = 4.0 }), 2.5,
         "headroom: PQ clamps max_flash at 10000 / peak_nits")
    near(api.headroom_of({ transfer = "sdr", gain_vs_blur = 0.5 }), 0.5, "headroom SDR gain 0.5")
    near(api.headroom_of({ transfer = "scrgb", peak_nits = 1000, beam_headroom = 2.0 }), 2.0, "headroom scRGB")

    equal(api.subframes_for(240), 3, "subframes 240 Hz -> 3")
    equal(api.subframes_for(165), 2, "subframes 165 Hz -> 2")
    near(api.subframes_for(165, 143.856), 165 / 143.856, "subframes x6 fractional", 1e-9)
    near(api.strength_for(240), 1 / 3, "strength 240 Hz k=3")
    near(api.strength_for(240, 120), 1.0, "strength 240 Hz k=2")
    near(api.strength_for(165), 0.5, "strength 165 Hz k=2")
end

-- 3. Transfer detection: scRGB, HLG, SDR gamma auto-detect, TrueHDR peak fallback, levels_limited (BUG-L3-03)
do
    local player = new_player(sdr(165, 24, {
        ["video-target-params/gamma"] = "scrgb",
        ["video-target-params/max-luma"] = 800,
    }))
    local tr, peak, _, lim = player.api.detect_output()
    equal(tr, "scrgb", "detect_output: scRGB detected")
    equal(peak, 800, "detect_output: scRGB peak_nits")
    equal(lim, 0, "detect_output: scRGB always full range")

    player.props["video-target-params/gamma"] = "hlg"
    player.props["video-target-params/colorlevels"] = "limited"
    tr, _, _, lim = player.api.detect_output()
    equal(tr, "hlg", "detect_output: HLG detected")
    equal(lim, 1, "detect_output: limited TV range detected")

    -- TrueHDR fallback when target max-luma is 10000 and target-peak is 0
    player.props["video-target-params/gamma"] = "pq"
    player.props["video-target-params/max-luma"] = 10000
    player.props["target-peak"] = 0
    player.props["video-out-params/max-luma"] = 650
    tr, peak = player.api.detect_output()
    equal(tr, "pq", "detect_output: PQ TrueHDR fallback")
    equal(peak, 650, "detect_output: uses video-out-params/max-luma when target-peak=0 and target>=9900")

    -- SDR gamma auto-detection (bt.1886 -> 2.4)
    player.props["video-target-params/gamma"] = "bt.1886"
    player.props["video-target-params/colorlevels"] = "full"
    local tr_s, _, g_s, lim_s = player.api.detect_output()
    equal(tr_s, "sdr", "detect_output: SDR")
    near(g_s, 2.4, "detect_output: bt.1886 auto-detects gamma 2.4")
    equal(lim_s, 0, "detect_output: full range")

    -- User pre-configured crt-beam-sim/gamma=2.0 must NOT be clobbered on enable
    local p2 = new_player(sdr(240, 24, {
        ["video-target-params/gamma"] = "bt.1886",
        ["glsl-shader-opts"] = "crt-beam-sim/gamma=2.000,other/x=1",
    }))
    p2.api.enable()
    near(p2.api.state.gamma, 2.0, "user gamma preserved on enable")
    contains(opts_of(p2), "crt-beam-sim/gamma=2.000", "user gamma pushed")
    p2.messages["beam"]("gamma", "2.4")
    near(p2.api.state.gamma, 2.4, "beam gamma command updates gamma")
    p2.messages["beam"]("gamma", "auto")
    equal(p2.api.state.gamma_auto, true, "beam gamma auto re-enables detection")
end

-- 4. BUG-L3-05: retarget_vfg captures saved.vfg_out_fps even after vfg-off -> retarget
do
    local player = new_player(sdr(165, 24, {
        ["vf"] = "@hwup:hwup,@vfg:vfg:fps=auto:max-fps=165",
    }))
    local api = player.api
    api.enable()
    equal(player.count("vf-command", "vfg", "out-fps", "82.5"), 1, "initial retarget")
    player.messages["beam"]("vfg-off")
    player.messages["beam"]("retarget")
    equal(player.count("vf-command", "vfg", "out-fps", "82.5"), 2, "retarget after vfg-off")
    api.disable()
    equal(player.count("vf-command", "vfg", "out-fps", "0"), 1,
        "BUG-L3-05: disable restores out-fps 0 even after vfg-off -> retarget")
end

-- 5. BUG-L3-06: Playlist-safe restore & selective glsl-shader-opts stripping
do
    local player = new_player(sdr(240, 24, {
        ["hdr-compute-peak"] = "yes",
        ["blend-subtitles"] = "video",
        ["glsl-shader-opts"] = "other/a=1",
    }))
    local api = player.api
    api.enable()
    equal(player.props["hdr-compute-peak"], "no", "enable disables hdr-compute-peak")
    equal(player.props["temporal-dither"], "yes", "SOTA-L3-04: enables temporal-dither on OLED")

    -- Simulate live edit to another shader while Beam is ON
    player.props["glsl-shader-opts"] = player.props["glsl-shader-opts"] .. ",live_shader/k=9"

    -- Advance playlist to Dolby Vision file where auto-profile sets hdr-compute-peak=no
    player.events["file-loaded"]()
    player.props["hdr-compute-peak"] = "no"
    player.props["blend-subtitles"] = "no"

    api.disable()
    equal(player.props["hdr-compute-peak"], "no",
        "BUG-L3-06: disabling on next playlist file must NOT restore prior file's hdr-compute-peak=yes")
    equal(player.props["temporal-dither"], "no", "SOTA-L3-04: temporal-dither restored on disable")
    contains(opts_of(player), "other/a=1", "BUG-L3-06: prior other shader kept")
    contains(opts_of(player), "live_shader/k=9", "BUG-L3-06: live edit to other shader preserved")
    missing(opts_of(player), "crt-beam-sim/", "BUG-L3-06: all crt-beam-sim/* keys stripped")
end

-- 6. New keybindings + DIRECTIONS order (top2bottom first)
do
    local player = new_player(sdr(240, 24))
    local api = player.api
    api.enable()
    equal(api.state.scan_direction, "top2bottom", "default direction is top2bottom")
    player.bindings["beam-direction-cycle"]()
    equal(api.state.scan_direction, "bottom2top", "direction cycles top2bottom -> bottom2top")
    player.bindings["beam-headroom-up"]()
    near(api.state.beam_headroom, 1.25, "beam-headroom-up steps +0.25")
    player.bindings["beam-headroom-down"]()
    near(api.state.beam_headroom, 1.0, "beam-headroom-down steps -0.25")
    player.bindings["beam-strength-up"]()
    near(api.state.strength, 1 / 3 + 0.10, "beam-strength-up steps +0.10", 1e-4)
    player.bindings["beam-chroma-toggle"]()
    equal(api.state.chroma_balance, 0, "beam-chroma-toggle flips to 0")
    player.bindings["beam-anti-retention-toggle"]()
    equal(player.props["temporal-dither"], "no", "LCD anti-retention restores temporal-dither")
end

-- 7. Autotune cadence feedback + delayed-present ducking
do
    local player = new_player(sdr(165, 24, {
        ["vf"] = "@hwup:hwup,@vfg:vfg:fps=auto",
        ["estimated-display-fps"] = 165,
        ["estimated-vf-fps"] = 82.5,
        ["vo-delayed-frame-count"] = 2,
        ["frame-drop-count"] = 0,
        ["pause"] = false,
    }))
    local api = player.api
    api.enable()
    local before = player.count("vf-command", "vfg", "out-fps")
    player.props["estimated-vf-fps"] = 95.9
    player.now = player.now + 1; api.autotune_tick()
    equal(player.count("vf-command", "vfg", "out-fps"), before, "one bad tick waits")
    player.now = player.now + 1; api.autotune_tick()
    equal(player.count("vf-command", "vfg", "out-fps"), before + 1, "two bad ticks retarget")
    near(last_out_fps(player), 82.5, "autotune retargets display/k", 1e-6)

    player.observed["vo-delayed-frame-count"]("vo-delayed-frame-count", 3)
    for _ = 1, 3 do player.now = player.now + 0.05; api.duck_tick() end
    near(api.state.duck, 1.0, "duck fades to full mute")
    contains(opts_of(player), "crt-beam-sim/strength=0.000", "duck mutes strength")
end

print("beam-sim tests passed")
