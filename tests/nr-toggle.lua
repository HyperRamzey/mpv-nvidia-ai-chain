-- Unit tests for scripts/nr-toggle.lua, run with plain lua5.1 / luajit:
--     lua5.1 tests/nr-toggle.lua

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

local test_state_home = os.tmpname()
os.remove(test_state_home)
os.execute(string.format("mkdir -p %q", test_state_home))

local real_getenv = os.getenv
local current_test_shm = nil

local function run_all_tests()
    os.getenv = function(k)
        if k == "DLSSNR_SHM" and current_test_shm then return current_test_shm end
        if k == "HOME" or k == "XDG_STATE_HOME" then return test_state_home end
        return real_getenv(k)
    end

    local function new_player(shm_path, vf_override)
        current_test_shm = shm_path
        local player = {
            now = 10.0,
            calls = {},
            cmdv_calls = {},
            sync_subprocs = {},
            pending_async = {},
            timers = {},
            osds = {},
            events = {},
            bindings = {},
            messages = {},
            helper_verbs = {},
            order_log = {},
        }

        local vf_list = vf_override or {
            { name = "dlssnr", label = "dlssnr", enabled = true, params = { passes = "0" } },
            { name = "vfg", label = "vfg", enabled = true, params = { fps = "auto" } },
        }

        local mp = {}
        function mp.get_time() return player.now end
        function mp.get_property_native(name, default)
            if name == "vf" then return vf_list end
            return default
        end
        function mp.get_property_number(_, default) return default or 0 end
        function mp.get_property_bool() return false end
        function mp.osd_message(text) player.osds[#player.osds + 1] = text end
        function mp.observe_property() end
        function mp.register_event(name, cb) player.events[name] = cb end
        function mp.add_key_binding(_, name, cb) player.bindings[name] = cb end
        function mp.register_script_message(name, cb) player.messages[name] = cb end
        function mp.commandv(...)
            local c = { ... }
            player.cmdv_calls[#player.cmdv_calls + 1] = c
            player.order_log[#player.order_log + 1] = table.concat(c, " ")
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
                player.sync_subprocs[#player.sync_subprocs + 1] = t.args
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
            player.order_log[#player.order_log + 1] = table.concat(t, " ")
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
            local msg = out or ("shm: " .. tostring(shm_path) .. "\n")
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

    -- 1. BUG-L3-08a: Zero synchronous mkdir subprocesses at script load time!
    do
        local shm = make_tmp_shm()
        local p = new_player(shm)
        equal(#p.sync_subprocs, 0, "deferred mkdir: zero subprocesses at startup")
        equal(p.api.status().current_passes, 2, "BUG-L3-07e: default passes is 2 (sdr16Multipass)")
        os.remove(shm)
    end

    -- 2. BUG-L3-07a: Hydrates existing ai.conf vf params (passes=2, profile=faithful)
    do
        local shm = make_tmp_shm()
        local p = new_player(shm, {
            {
                name = "dlssnr", label = "dlssnr", enabled = true,
                params = { passes = "2", profile = "faithful", work_scale = "0.75" },
            },
            { name = "vfg", label = "vfg", enabled = true, params = { fps = "off" } },
        })
        equal(p.api.status().nr_on, true, "hydrate: nr_on=true from passes=2")
        equal(p.api.status().current_passes, 2, "hydrate: passes=2")
        equal(p.api.state.profile, "faithful", "hydrate: profile=faithful")
        equal(p.api.state.work_scale, 0.75, "hydrate: work_scale=0.75")
        equal(p.api.state.vfg, "off", "hydrate: vfg=off")
        os.remove(shm)
    end

    -- 3. Cold start waits for SHM HELPER_RUNNING(4), then sends passes=2
    do
        local shm = make_tmp_shm()
        local p = new_player(shm)
        p.api.toggle()
        equal(#p.helper_verbs, 1, "cold start launches helper start")
        p.flush_helper(true, "helper started\n  shm: " .. shm .. "\n")
        equal(p.count_vf("passes", 2), 0, "must wait for SHM ready before passes=2")

        write_shm(shm, 0x32524E47, 20, 2)
        p.tick_timers(0.2)
        equal(p.count_vf("passes", 2), 0, "state=2 still not ready")

        write_shm(shm, 0x32524E47, 20, 4)
        p.tick_timers(0.1)
        equal(p.count_vf("passes", 2), 1, "passes=2 sent once SHM is RUNNING")
        equal(p.api.status().nr_on, true, "nr_on is true")
        os.remove(shm)
    end

    -- 4. BUG-L3-07c: toggle_vfg() OFF notifies beam vfg-off FIRST, then fps off, then out-fps 0
    do
        local shm = make_tmp_shm()
        local p = new_player(shm)
        p.api.toggle_vfg()
        equal(p.order_log[1], "script-message beam vfg-off", "vfg OFF: beam vfg-off first (sync)")
        equal(p.order_log[2], "vf-command vfg fps off", "vfg OFF: fps off BEFORE out-fps 0 (no 218MB reload)")
        equal(p.order_log[3], "vf-command vfg out-fps 0", "vfg OFF: out-fps 0 last")

        p.order_log = {}
        p.api.toggle_vfg()
        equal(p.order_log[1], "vf-command vfg fps auto", "vfg ON: fps auto")
        equal(p.order_log[2], "script-message beam retarget", "vfg ON: beam retarget")
        os.remove(shm)
    end

    -- 5. BUG-L3-07d/f: `preset` forwards NGX preset integer (not profile) & skin=-1 labeled Auto
    do
        local shm = make_tmp_shm()
        local p = new_player(shm)
        p.messages["dlssnr"]("preset", "3")
        equal(p.count_vf("preset", 3), 1, "dlssnr preset 3 sends vf-command dlssnr preset 3")
        p.api.state.skin = 2.0
        p.bindings["dlssnr-skin-cycle"]() -- wraps to -1.0
        assert(p.osds[#p.osds]:find("Auto", 1, true), "skin=-1 labeled Auto, got: " .. tostring(p.osds[#p.osds]))
        os.remove(shm)
    end

    -- 6. BUG-L3-08e: signal_shm_quit validates SHM magic/version and honors custom :shm=
    do
        local bad_shm = make_tmp_shm()
        write_shm(bad_shm, 0xDEADBEEF, 99, 0)
        local p = new_player(bad_shm)
        equal(p.api.signal_shm_quit(), false, "signal_shm_quit refuses corrupt magic/version")

        local custom_shm = make_tmp_shm()
        write_shm(custom_shm, 0x32524E47, 20, 4)
        local p2 = new_player(bad_shm, {
            { name = "dlssnr", label = "dlssnr", enabled = true, params = { passes = "0", shm = custom_shm } },
        })
        equal(p2.api.resolve_shm_path(), custom_shm, "resolve_shm_path honors vf :shm= param")
        equal(p2.api.signal_shm_quit(), true, "signal_shm_quit writes SHM_QUIT on valid SHM")
        local f = assert(io.open(custom_shm, "rb"))
        f:seek("set", 28)
        equal(f:read(4), "\1\0\0\0", "SHM_QUIT set to 1")
        f:close()
        os.remove(bad_shm)
        os.remove(custom_shm)
    end

    -- 7. DEAD-L3-06: no un-namespaced "refresh" message or duplicate *-default keybindings
    do
        local shm = make_tmp_shm()
        local p = new_player(shm)
        equal(p.messages["refresh"], nil, "no un-namespaced refresh message collision")
        equal(p.bindings["dlssnr-toggle-default"], nil, "no duplicate dlssnr-toggle-default binding")
        os.remove(shm)
    end

    -- 8. BUG-P2-01: profile switch while NR active pushes profile tuning overrides to C filter
    do
        local shm = make_tmp_shm()
        write_shm(shm, 0x32524E47, 20, 4)
        local p = new_player(shm, {
            { name = "dlssnr", label = "dlssnr", enabled = true, params = { passes = "2", profile = "cinematic" } },
            { name = "vfg", label = "vfg", enabled = true, params = { fps = "auto" } },
        })
        p.calls = {}
        p.messages["dlssnr"]("profile", "faithful")
        equal(p.count_vf("profile", "faithful"), 1, "profile command sent")
        equal(p.count_vf("intensity", 0.70), 1, "BUG-P2-01: faithful intensity synced")
        equal(p.count_vf("localtone", 0.25), 1, "BUG-P2-01: faithful localtone synced")
        os.remove(shm)
    end
end

local ok, err = pcall(run_all_tests)
os.getenv = real_getenv
os.execute(string.format("rm -rf %q", test_state_home))
assert(ok, err)
print("nr-toggle tests passed")
