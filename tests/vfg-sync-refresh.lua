local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local sync_script = root .. "/scripts/vfg-sync.lua"

local function equal(actual, expected, label)
    assert(actual == expected, string.format("%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)))
end

local function find_last(calls, label, cmd)
    for i = #calls, 1, -1 do
        local c = calls[i]
        if c[1] == "vf-command" and c[2] == label and c[3] == cmd then
            return c[4]
        end
    end
    return nil
end

local function count_calls(calls, label, cmd)
    local n = 0
    for _, c in ipairs(calls) do
        if c[1] == "vf-command" and c[2] == label and c[3] == cmd then
            n = n + 1
        end
    end
    return n
end

local function new_player(fps, extra)
    local observers, events, calls, cmdvs, bindings, messages, native = {}, {}, {}, {}, {}, {}, {}
    local props = {
        ["display-fps"] = fps,
        ["video-target-params/gamma"] = "bt.1886",
        ["video-target-params/max-luma"] = 100,
        ["target-peak"] = 0,
    }
    for k, v in pairs(extra or {}) do props[k] = v end

    local player = {
        props = props,
        calls = calls,
        cmdvs = cmdvs,
        native = native,
        observers = observers,
        events = events,
        bindings = bindings,
        messages = messages,
        osd = nil,
    }
    local mp = {}

    function mp.get_property(name, default)
        if player.props[name] == nil then return default end
        return player.props[name]
    end
    function mp.get_property_number(name, default)
        local v = tonumber(player.props[name])
        if v == nil then return default end
        return v
    end
    function mp.set_property_native(name, value)
        native[name] = value
    end
    function mp.observe_property(name, _, callback)
        observers[name] = callback
    end
    function mp.register_event(name, callback)
        events[name] = callback
    end
    function mp.add_key_binding(_, name, callback)
        bindings[name] = callback
    end
    function mp.register_script_message(name, callback)
        messages[name] = callback
    end
    function mp.osd_message(text)
        player.osd = text
    end
    function mp.commandv(...)
        cmdvs[#cmdvs + 1] = { ... }
    end
    function mp.command_native(args)
        calls[#calls + 1] = args
        if player.fail_next then
            player.fail_next = false
            return nil, "filter unavailable"
        end
        return {}
    end

    _G.mp = mp
    dofile(sync_script)

    function player.observe(name, value)
        observers[name](name, value)
    end
    function player.set_fps(value)
        player.props["display-fps"] = value
        observers["display-fps"]("display-fps", value)
    end

    return player
end

-- 1. VFG refresh sync + panel-aware auto-max + reactive user-data/ai/vfg-sync
do
    local player = new_player(165)
    assert(type(player.native["user-data/ai/vfg-sync"]) == "table", "user-data/ai/vfg-sync published at init")
    equal(player.native["user-data/ai/vfg-sync"]["active"], false, "vfg-sync active=false before vf")
    equal(player.native["user-data/ai/vfg-sync"]["max-fps"], 165, "vfg-sync max-fps=165")

    player.observe("vf", "@vfg:vfg:fps=auto")
    equal(tonumber(find_last(player.calls, "vfg", "max-fps")), 165, "initial max-fps 165")
    equal(tonumber(find_last(player.calls, "vfg", "auto-max")), 5, "165 Hz -> auto-max 5")
    equal(player.native["user-data/ai/vfg-sync"]["active"], true, "vfg-sync active=true when vfg in chain")
    equal(player.native["user-data/ai/vfg-sync"]["max-fps"], 165, "vfg-sync max-fps synced")

    -- Startup file-loaded + video-reconfig deduplication (zero duplicate vf-commands!)
    player.events["start-file"]()
    local before_start = count_calls(player.calls, "vfg", "max-fps")
    player.events["file-loaded"]()
    player.events["video-reconfig"]()
    equal(count_calls(player.calls, "vfg", "max-fps"), before_start + 1,
          "startup file-loaded + video-reconfig deduplicates to a single max-fps command")

    local n_before = #player.calls
    player.observe("display-fps", 165)
    equal(#player.calls, n_before, "unchanged refresh cached")

    player.set_fps(144)
    equal(tonumber(find_last(player.calls, "vfg", "max-fps")), 144, "144 Hz max-fps")
    equal(tonumber(find_last(player.calls, "vfg", "auto-max")), 6, "144 Hz -> auto-max 6")
    equal(player.native["user-data/ai/vfg-sync"]["max-fps"], 144, "vfg-sync max-fps updated to 144")

    player.set_fps(240)
    equal(tonumber(find_last(player.calls, "vfg", "max-fps")), 240, "240 Hz max-fps")
    equal(tonumber(find_last(player.calls, "vfg", "auto-max")), 5, "240 Hz -> auto-max 5")

    player.set_fps(59.94)
    assert(math.abs(tonumber(find_last(player.calls, "vfg", "max-fps")) - 59.94) < 1e-9, "fractional refresh")

    local retry = new_player(120)
    retry.fail_next = true
    retry.observe("vf", "@vfg:vfg:fps=auto")
    equal(#retry.calls, 1, "initial attempt")
    retry.observe("display-fps", 120)
    equal(tonumber(find_last(retry.calls, "vfg", "max-fps")), 120, "failed command retried")
end

-- 2. Display-aware TrueHDR auto-enable on HDR target + SDR disable + nr_toggle coordination
do
    local p = new_player(165, {
        ["video-target-params/gamma"] = "bt.1886",
        ["video-target-params/max-luma"] = 100,
    })
    p.observe("vf", "@truehdr:truehdr:enable=no:luminance=630,@vfg:vfg:fps=auto")
    equal(find_last(p.calls, "truehdr", "enable"), "no", "SDR target keeps truehdr disabled")

    p.props["video-target-params/gamma"] = "pq"
    p.props["video-target-params/max-luma"] = 850
    p.observe("video-target-params/gamma", "pq")
    equal(find_last(p.calls, "truehdr", "enable"), "yes", "HDR PQ target enables truehdr")
    equal(find_last(p.calls, "truehdr", "luminance"), "850", "HDR target syncs truehdr luminance")
    local last_sync = p.cmdvs[#p.cmdvs]
    equal(last_sync[2], "nr_toggle", "syncs auto TrueHDR state back to nr_toggle")
    equal(last_sync[4], "sync", "sync verb sent to nr_toggle")
    equal(last_sync[5], "yes", "sync enable=yes")
    equal(last_sync[6], "850", "sync lum=850")

    -- Manual luminance override from nr_toggle must NOT be overwritten on target peak change
    p.messages["truehdr"]("manual-lum", "1000")
    p.props["video-target-params/max-luma"] = 1200
    p.observe("video-target-params/max-luma", 1200)
    equal(find_last(p.calls, "truehdr", "luminance"), "850", "manual-lum override prevents auto clobber")

    -- Manual toggle overrides auto; truehdr auto clears both overrides
    p.bindings["truehdr-toggle"]()
    equal(find_last(p.calls, "truehdr", "enable"), "no", "manual toggle turns truehdr off on HDR target")
    p.messages["truehdr"]("auto")
    equal(find_last(p.calls, "truehdr", "enable"), "yes", "truehdr auto restores HDR target enable")
    -- Manual auto-max override from nr_toggle survives start-file + file-loaded without clobber
    p.messages["vfg"]("manual-automax", "8")
    p.events["start-file"]()
    p.events["file-loaded"]()
    equal(find_last(p.calls, "vfg", "auto-max"), "8", "manual-automax override survives playlist advance")
    p.messages["vfg"]("auto-automax")
    equal(find_last(p.calls, "vfg", "auto-max"), "5", "auto-automax restores panel-aware ceiling")
end

-- 3. Absent/disabled filters emit zero commands
do
    local absent = new_player(165)
    absent.observe("vf", "")
    absent.events["file-loaded"]()
    absent.set_fps(120)
    absent.observe("vf", "@hwup:hwup,!@vfg:vfg:fps=auto")
    equal(#absent.calls, 0, "no commands emitted when filters absent or disabled")
    equal(absent.native["user-data/ai/vfg-sync"]["active"], false, "vfg-sync active=false when disabled")
end

print("vfg-sync refresh & truehdr sync tests passed")
