-- Unit tests for scripts/nr-toggle.lua, run with plain lua/luajit:
--     lua tests/nr-toggle.lua

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local script = root .. "/scripts/nr-toggle.lua"

local function equal(actual, expected, label)
    assert(actual == expected, string.format("%s: expected %s, got %s",
        label, tostring(expected), tostring(actual)))
end

local function u32le(n)
    local b1 = n % 256
    local b2 = math.floor(n / 256) % 256
    local b3 = math.floor(n / 65536) % 256
    local b4 = math.floor(n / 16777216) % 256
    return string.char(b1, b2, b3, b4)
end

local function write_shm(path, magic, ver, hstate)
    local buf = {}
    for i = 1, 180 do buf[i] = "\0" end
    local s = table.concat(buf)
    s = u32le(magic) .. u32le(ver) .. s:sub(9, 176) .. u32le(hstate)
    local f = assert(io.open(path, "wb"))
    f:write(s)
    f:close()
end

local function make_tmp_shm()
    local p = os.tmpname()
    write_shm(p, 0, 0, 0)
    return p
end

local current_test_shm = nil
local test_state_home = os.tmpname()
os.remove(test_state_home)
os.execute(string.format("mkdir -p %q", test_state_home))

local real_getenv = os.getenv
os.getenv = function(k)
    if k == "DLSSNR_SHM" and current_test_shm then return current_test_shm end
    if (k == "HOME" or k == "XDG_STATE_HOME") then return test_state_home end
    return real_getenv(k)
end

local function new_player(shm_path)
    current_test_shm = shm_path
    local player = {
        now = 10.0,
        calls = {},
        cmdv_calls = {},
        pending_async = {},
        timers = {},
        osds = {},
        events = {},
        bindings = {},
        messages = {},
        helper_verbs = {},
    }

    local mp = {}
    function mp.get_time() return player.now end
    function mp.get_property_native(name, default)
        if name == "vf" then
            return { { name = "dlssnr", label = "dlssnr", enabled = true, params = { passes = "0" } } }
        end
        return default
    end
    function mp.get_property_bool(name, default) return false end
    function mp.osd_message(text, secs)
        player.osds[#player.osds + 1] = text
    end
    function mp.observe_property() end
    function mp.register_event(name, cb) player.events[name] = cb end
    function mp.add_key_binding(_, name, cb) player.bindings[name] = cb end
    function mp.register_script_message(name, cb) player.messages[name] = cb end
    function mp.commandv(...)
        player.cmdv_calls[#player.cmdv_calls + 1] = { ... }
    end
    function mp.add_timeout() return { kill = function() end } end
    function mp.add_periodic_timer(_, cb)
        local t = { cb = cb, alive = true }
        function t:kill() self.alive = false end
        player.timers[#player.timers + 1] = t
        return t
    end
    function mp.command_native(t)
        if t.name == "subprocess" then
            return { status = 0, stdout = "1000\n", stderr = "" }
        end
        return nil
    end
    function mp.command_native_async(t, cb)
        if t.name == "subprocess" then
            local args = t.args
            local verb = args[2] == "-c" and args[5] or args[2]
            player.helper_verbs[#player.helper_verbs + 1] = verb
            player.pending_async[#player.pending_async + 1] = { kind = "helper", verb = verb, cb = cb }
            return
        end
        player.calls[#player.calls + 1] = t
        if cb then cb(true, nil, nil) end
    end

    package.loaded["mp"] = mp
    package.loaded["mp.msg"] = { info = function() end, warn = function() end, error = function() end }
    package.loaded["mp.utils"] = {
        getpid = function() return 424242 end,
        readdir = function() return {} end,
    }
    _G.mp = mp
    player.api = dofile(script)

    function player.flush_helper(ok, out)
        local item = table.remove(player.pending_async, 1)
        assert(item and item.kind == "helper", "expected pending helper subprocess")
        local success = (ok ~= false)
        local msg = out or ("shm: " .. shm_path .. "\n")
        if item.cb then
            item.cb(success, {
                status = success and 0 or 1,
                stdout = msg,
                stderr = "",
            })
        end
    end

    function player.tick_timers(dt)
        player.now = player.now + (dt or 0.1)
        for i = 1, #player.timers do
            local t = player.timers[i]
            if t.alive then t.cb() end
        end
    end

    function player.count_vf(param, val)
        local n = 0
        for _, c in ipairs(player.calls) do
            if c[1] == "vf-command" and c[2] == "dlssnr" and c[3] == param and
               (val == nil or c[4] == tostring(val)) then
                n = n + 1
            end
        end
        return n
    end

    return player
end

-- 1. Cold start: helper start exits 0 BEFORE SHM reaches HELPER_RUNNING(4).
-- Must NOT send `passes 1` until SHM reports magic=0x32524E47, version=20, state=4.
do
    local shm = make_tmp_shm()
    local p = new_player(shm)
    p.api.toggle()
    equal(#p.helper_verbs, 1, "cold start launches helper start")
    equal(p.helper_verbs[1], "start", "verb is start")
    p.flush_helper(true, "helper started\n  shm: " .. shm .. "\n")
    equal(p.count_vf("passes", 1), 0, "must wait for SHM ready before passes=1")

    -- Helper partially booted (state=2): still must wait
    write_shm(shm, 0x32524E47, 20, 2)
    p.tick_timers(0.2)
    equal(p.count_vf("passes", 1), 0, "state=2 still not ready")

    -- Helper reaches HELPER_RUNNING(4): now enables NR
    write_shm(shm, 0x32524E47, 20, 4)
    p.tick_timers(0.1)
    equal(p.count_vf("passes", 1), 1, "passes=1 sent once SHM is RUNNING")
    equal(p.api.status().nr_on, true, "nr_on is true")

    -- 2. Cycle passes 1 -> 2 when SHM is ready: must NOT respawn helper
    p.api.cycle_passes()
    equal(#p.helper_verbs, 1, "cycle_passes 1->2 skips redundant helper start")
    equal(p.count_vf("passes", 2), 1, "passes=2 sent directly")
    os.remove(shm)
end

-- 3. Cold start timeout: if helper never reaches HELPER_RUNNING, abort cleanly
do
    local shm = make_tmp_shm()
    local p = new_player(shm)
    p.api.enable(2)
    p.flush_helper(true, "shm: " .. shm .. "\n")
    for _ = 1, 16 do
        p.tick_timers(1.0)
    end
    equal(p.count_vf("passes", 2), 0, "timed out helper never sends passes>0")
    equal(p.api.status().nr_on, false, "nr_on stays false on timeout")
    equal(p.api.status().in_flight, false, "in_flight cleared after timeout")
    os.remove(shm)
end

-- 4. Rapid disable -> enable while `helper stop` is in flight: must NOT drop enable
do
    local shm = make_tmp_shm()
    write_shm(shm, 0x32524E47, 20, 4)
    local p = new_player(shm)
    p.api.enable(1) -- synchronous finish since SHM is already ready
    equal(p.api.status().nr_on, true, "initially on")

    p.api.disable(false) -- starts async `helper stop`
    equal(p.api.status().nr_on, false, "nr_on becomes false immediately")
    equal(#p.pending_async, 1, "stop subprocess in flight")

    -- User immediately toggles NR back ON before stop finishes:
    p.api.enable(2)
    -- Stop completes (SHM cleared to 0); reconcile must queue start -> poll -> enable:
    write_shm(shm, 0x32524E47, 20, 0)
    p.flush_helper(true, "") -- stop finishes -> reconcile triggers start
    equal(#p.pending_async, 1, "queued enable launches start after stop")
    p.flush_helper(true, "shm: " .. shm .. "\n")
    write_shm(shm, 0x32524E47, 20, 4)
    p.tick_timers(0.1)
    equal(p.count_vf("passes", 2), 1, "queued enable applies passes=2")
    equal(p.api.status().nr_on, true, "nr_on restored after stop->enable")
    os.remove(shm)
end

-- 5. toggle_vfg() clears out-fps on OFF (+ signals beam vfg-off) and triggers beam retarget on ON
do
    local shm = make_tmp_shm()
    local p = new_player(shm)
    p.api.toggle_vfg() -- OFF
    local saw_outfps0, saw_off, saw_vfg_off, saw_auto, saw_retarget = false, false, false, false, false
    for _, c in ipairs(p.calls) do
        if c[2] == "vfg" and c[3] == "out-fps" and c[4] == "0" then saw_outfps0 = true end
        if c[2] == "vfg" and c[3] == "fps" and c[4] == "off" then saw_off = true end
    end
    for _, c in ipairs(p.cmdv_calls) do
        if c[1] == "script-message" and c[2] == "beam" and c[3] == "vfg-off" then saw_vfg_off = true end
    end
    assert(saw_outfps0 and saw_off and saw_vfg_off,
        "vfg OFF clears out-fps 0, sets fps off, and notifies beam vfg-off")

    p.api.toggle_vfg() -- ON
    for _, c in ipairs(p.calls) do
        if c[2] == "vfg" and c[3] == "fps" and c[4] == "auto" then saw_auto = true end
    end
    for _, c in ipairs(p.cmdv_calls) do
        if c[1] == "script-message" and c[2] == "beam" and c[3] == "retarget" then saw_retarget = true end
    end
    assert(saw_auto and saw_retarget, "vfg ON sets fps auto and notifies beam retarget")
    os.remove(shm)
end

-- 6. Cancelling cold start via toggle() must stop the helper once started
do
    local shm = make_tmp_shm()
    local p = new_player(shm)
    p.api.toggle() -- begins async start
    equal(#p.helper_verbs, 1, "cancel: start launched")
    p.api.toggle() -- user cancels during cold start!
    p.flush_helper(true, "shm: " .. shm .. "\n")
    equal(#p.helper_verbs, 2, "cancel: stop issued after start finishes")
    equal(p.helper_verbs[2], "stop", "cancel: second verb is stop")
    p.flush_helper(true, "")
    equal(p.api.status().nr_on, false, "cancel: stays off")
    equal(p.api.status().in_flight, false, "cancel: not stuck in_flight")
    os.remove(shm)
end

-- 7. Windows raw helper mode: uses %LOCALAPPDATA%\dlssnr\shm.bin and signals SHM_QUIT
do
    local shm = make_tmp_shm()
    write_shm(shm, 0x32524E47, 20, 4)
    local orig_cfg = package.config
    local orig_env = os.getenv

    package.config = "\\\n;\n?\n!\n-\n"
    os.getenv = function(k)
        if k == "LOCALAPPDATA" then return test_state_home end
        if k == "DLSSNR_HELPER" then return "C:\\dlssnr\\dlssnr_helper.exe" end
        if k == "DLSSNR_SHM" then return shm end
        return real_getenv(k)
    end
    -- Raw helper (dlssnr_helper.exe) takes no verb on Windows: force-off must
    -- signal SHM_QUIT instead of spawning `cmd /c ... stop`.
    local p = new_player(nil)
    local f = assert(io.open(shm, "rb"))
    f:seek("set", 28)
    local quit_before = f:read(4)
    f:close()
    equal(quit_before, "\0\0\0\0", "win raw helper: quit initially 0")

    p.bindings["dlssnr-on"]()
    equal(p.api.status().nr_on, true, "win raw helper: SHM ready adopts NR immediately")
    p.bindings["dlssnr-force-off"]()
    local f2 = assert(io.open(shm, "rb"))
    f2:seek("set", 28)
    local quit_after = f2:read(4)
    f2:close()
    equal(quit_after, "\1\0\0\0", "win raw helper: force-off sets SHM_QUIT=1")

    package.config = orig_cfg
    os.getenv = orig_env
    os.remove(shm)
end

os.execute(string.format("rm -rf %q", test_state_home))
print("nr-toggle tests passed")
