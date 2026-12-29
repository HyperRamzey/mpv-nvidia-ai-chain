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
            binding_keys = {},
            messages = {},
            native = {},
            observed = {},
            helper_verbs = {},
            order_log = {},
        }

        local vf_list = vf_override or {
            { name = "dlssnr", label = "dlssnr", enabled = true, params = { passes = "0" } },
            { name = "vsr", label = "vsr", enabled = true, params = { scale = "auto" } },
            { name = "truehdr", label = "truehdr", enabled = true, params = { enable = "no", luminance = "630" } },
            { name = "vfg", label = "vfg", enabled = true, params = { fps = "auto", ["auto-max"] = "5", ["auto-cap"] = "144" } },
        }

        local mp = {}
        function mp.get_time() return player.now end
        function mp.get_property_native(name, default)
            if name == "vf" then return vf_list end
            if player.native[name] ~= nil then return player.native[name] end
            return default
        end
        function mp.set_property_native(name, value)
            player.native[name] = value
        end
        function mp.get_property_number(_, default) return default or 0 end
        function mp.get_property_bool() return false end
        function mp.osd_message(text) player.osds[#player.osds + 1] = text end
        function mp.observe_property(name, _, cb) player.observed[name] = cb end
        function mp.register_event(name, cb) player.events[name] = cb end
        function mp.add_key_binding(key, name, cb)
            player.bindings[name] = cb
            player.binding_keys[name] = key
        end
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

        function player.count_vf_target(target, param, val)
            local n = 0
            for _, c in ipairs(player.calls) do
                if c[1] == "vf-command" and c[2] == target and c[3] == param and
                   (val == nil or c[4] == tostring(val)) then
                    n = n + 1
                end
            end
            return n
        end

        function player.count_vf(param, val)
            return player.count_vf_target("dlssnr", param, val)
        end

        return player
    end

    -- 1. Zero synchronous mkdir/helper probes at startup + reactive user-data/ai/nr schema
    do
        local shm = make_tmp_shm()
        local p = new_player(shm)
        equal(#p.sync_subprocs, 0, "deferred mkdir/helper: zero subprocesses at startup")
        equal(p.api.status().current_passes, 2, "default passes is 2 (sdr16Multipass)")
        equal(p.native["user-data/ai/loaded"], true, "user-data/ai/loaded published at init")

        local ud = p.native["user-data/ai/nr"]
        assert(type(ud) == "table", "user-data/ai/nr table published at init")
        local required_keys = {
            "has-dlssnr", "has-vsr", "has-truehdr", "has-vfg",
            "on", "in-flight", "active-passes", "profile",
            "work-scale-pct", "automask", "skin-off",
            "vsr-scale", "vsr-mode", "vsr-quality", "vsr-strength",
            "truehdr-on", "truehdr-lum",
            "vfg-fps", "vfg-automax", "vfg-autocap", "vfg-scenecut",
        }
        for _, k in ipairs(required_keys) do
            assert(ud[k] ~= nil, "missing required user-data/ai/nr key: " .. k)
        end
        for k in pairs(ud) do
            assert(not k:find("_", 1, true), "user-data/ai/nr key must not contain underscore: " .. k)
        end
        equal(ud["has-dlssnr"], true, "has-dlssnr=true")
        equal(ud["has-vsr"], true, "has-vsr=true")
        equal(ud["has-truehdr"], true, "has-truehdr=true")
        equal(ud["has-vfg"], true, "has-vfg=true")
        equal(ud["vsr-scale"], "auto", "seeded vsr-scale=auto")
        equal(ud["truehdr-on"], false, "seeded truehdr-on=false")
        equal(ud["truehdr-lum"], 630, "seeded truehdr-lum=630")
        equal(ud["vfg-fps"], "auto", "seeded vfg-fps=auto")
        equal(ud["vfg-automax"], 5, "seeded vfg-automax=5")
        equal(ud["vfg-autocap"], 144, "seeded vfg-autocap=144")
        os.remove(shm)
    end

    -- 2. Hydrates existing vf params across all 4 filters
    do
        local shm = make_tmp_shm()
        local p = new_player(shm, {
            {
                name = "dlssnr", label = "dlssnr", enabled = true,
                params = { passes = "2", profile = "faithful", work_scale = "0.75" },
            },
            { name = "vsr", label = "vsr.00", enabled = true, params = { scale = "4/3", mode = "denoise", quality = "ultra", strength = "0.5" } },
            { name = "truehdr", label = "truehdr.00", enabled = true, params = { enable = "yes", luminance = "1000" } },
            { name = "vfg", label = "vfg", enabled = true, params = { fps = "off", ["scene-cut"] = "no" } },
        })
        equal(p.api.status().nr_on, true, "hydrate: nr_on=true from passes=2")
        equal(p.api.status().current_passes, 2, "hydrate: passes=2")
        equal(p.api.state.profile, "faithful", "hydrate: profile=faithful")
        equal(p.api.state.work_scale, 0.75, "hydrate: work_scale=0.75")
        equal(p.api.state.vsr_scale, "4/3", "hydrate: vsr_scale=4/3")
        equal(p.api.state.vsr_mode, "denoise", "hydrate: vsr_mode=denoise")
        equal(p.api.state.vsr_quality, "ultra", "hydrate: vsr_quality=ultra")
        equal(p.api.state.truehdr_on, true, "hydrate: truehdr_on=true")
        equal(p.api.state.truehdr_lum, 1000, "hydrate: truehdr_lum=1000")
        equal(p.api.state.vfg, "off", "hydrate: vfg=off")
        equal(p.api.state.vfg_scenecut, false, "hydrate: vfg_scenecut=false")

        -- Dynamic label resolution works even for legacy auto-labeled vsr.00 / truehdr.00!
        p.messages["vsr"]("scale", "2")
        equal(p.count_vf_target("vsr.00", "scale", "2"), 1, "vsr dispatches to live label vsr.00")
        p.messages["truehdr"]("luminance", "800")
        equal(p.count_vf_target("truehdr.00", "luminance", "800"), 1, "truehdr dispatches to live label truehdr.00")
        os.remove(shm)
    end

    -- 3. Cold start waits for SHM HELPER_RUNNING(4), then sends passes=2
    do
        local shm = make_tmp_shm()
        local p = new_player(shm)
        p.api.toggle()
        equal(#p.helper_verbs, 1, "cold start launches helper start")
        equal(p.native["user-data/ai/nr"]["in-flight"], true, "in-flight=true during startup")
        p.flush_helper(true, "helper started\n  shm: " .. shm .. "\n")
        equal(p.count_vf("passes", 2), 0, "must wait for SHM ready before passes=2")

        write_shm(shm, 0x32524E47, 20, 2)
        p.tick_timers(0.2)
        equal(p.count_vf("passes", 2), 0, "state=2 still not ready")

        write_shm(shm, 0x32524E47, 20, 4)
        p.tick_timers(0.1)
        equal(p.count_vf("passes", 2), 1, "passes=2 sent once SHM is RUNNING")
        equal(p.api.status().nr_on, true, "nr_on is true")
        equal(p.native["user-data/ai/nr"]["active-passes"], 2, "active-passes=2 in menu state")
        os.remove(shm)
    end

    -- 4. toggle_vfg() OFF notifies beam vfg-off FIRST, then fps off, then out-fps 0
    do
        local shm = make_tmp_shm()
        local p = new_player(shm)
        p.api.toggle_vfg()
        equal(p.order_log[1], "script-message beam vfg-off", "vfg OFF: beam vfg-off first (sync)")
        equal(p.order_log[2], "vf-command vfg fps off", "vfg OFF: fps off BEFORE out-fps 0 (no 218MB reload)")
        equal(p.order_log[3], "vf-command vfg out-fps 0", "vfg OFF: out-fps 0 last")
        equal(p.native["user-data/ai/nr"]["vfg-fps"], "off", "menu state vfg-fps=off")

        p.order_log = {}
        p.api.toggle_vfg()
        equal(p.order_log[1], "vf-command vfg fps auto", "vfg ON: fps auto")
        equal(p.order_log[2], "script-message beam retarget", "vfg ON: beam retarget")
        equal(p.native["user-data/ai/nr"]["vfg-fps"], "auto", "menu state vfg-fps=auto")
        os.remove(shm)
    end

    -- 5. VSR, TrueHDR & VFG Lane K1 menu handlers & keybindings
    do
        local shm = make_tmp_shm()
        local p = new_player(shm)

        -- VSR bindings & script-message
        p.bindings["vsr-scale-cycle"]()
        equal(p.count_vf_target("vsr", "scale", "4/3"), 1, "vsr-scale-cycle auto -> 4/3")
        equal(p.native["user-data/ai/nr"]["vsr-scale"], "4/3", "menu state vsr-scale=4/3")
        p.bindings["vsr-mode-cycle"]()
        equal(p.count_vf_target("vsr", "mode", "high-bitrate"), 1, "vsr-mode-cycle standard -> high-bitrate")
        p.bindings["vsr-strength-down"]()
        equal(p.count_vf_target("vsr", "strength", "0.90"), 1, "vsr-strength-down 1.0 -> 0.90")
        equal(p.native["user-data/ai/nr"]["vsr-strength"], 90, "menu state vsr-strength=90")
        p.messages["vsr"]("quality", "ultra")
        equal(p.count_vf_target("vsr", "quality", "ultra"), 1, "vsr quality ultra")
        equal(p.native["user-data/ai/nr"]["vsr-quality"], "ultra", "menu state vsr-quality=ultra")

        -- TrueHDR bindings & script-message (including vfg_sync coordination)
        p.bindings["truehdr-toggle"]()
        equal(p.count_vf_target("truehdr", "enable", "yes"), 1, "truehdr-toggle enables truehdr")
        equal(p.native["user-data/ai/nr"]["truehdr-on"], true, "menu state truehdr-on=true")
        p.bindings["truehdr-lum-cycle"]()
        equal(p.count_vf_target("truehdr", "luminance", "800"), 1, "truehdr-lum-cycle 630 -> 800")
        equal(p.native["user-data/ai/nr"]["truehdr-lum"], 800, "menu state truehdr-lum=800")
        p.messages["truehdr"]("sync", "no", "1200")
        equal(p.native["user-data/ai/nr"]["truehdr-on"], false, "truehdr sync updates truehdr-on silently")
        equal(p.native["user-data/ai/nr"]["truehdr-lum"], 1200, "truehdr sync updates truehdr-lum silently")

        -- VFG bindings & script-message
        p.bindings["vfg-fps-cycle"]()
        equal(p.count_vf_target("vfg", "fps", "2"), 1, "vfg-fps-cycle auto -> 2")
        equal(p.native["user-data/ai/nr"]["vfg-fps"], "2", "menu state vfg-fps=2")
        p.messages["vfg"]("auto-max", "6")
        equal(p.count_vf_target("vfg", "auto-max", "6"), 1, "vfg auto-max 6")
        equal(p.native["user-data/ai/nr"]["vfg-automax"], 6, "menu state vfg-automax=6")
        p.messages["vfg"]("sync-automax", "5")
        equal(p.native["user-data/ai/nr"]["vfg-automax"], 5, "vfg sync-automax updates menu state silently")
        p.messages["vfg"]("auto-cap", "120")
        equal(p.count_vf_target("vfg", "auto-cap", "120"), 1, "vfg auto-cap 120")
        equal(p.native["user-data/ai/nr"]["vfg-autocap"], 120, "menu state vfg-autocap=120")
        equal(p.native["user-data/ai/nr"]["vfg-scenecut"], false, "vfg-scenecut defaults to false (matches vf_vfg.c)")
        p.bindings["vfg-scenecut-toggle"]()
        equal(p.count_vf_target("vfg", "scene-cut", "yes"), 1, "vfg-scenecut-toggle flips false -> yes")
        equal(p.native["user-data/ai/nr"]["vfg-scenecut"], true, "menu state vfg-scenecut=true")
        os.remove(shm)
    end

    -- 6. preset forwards NGX preset integer & skin=-1 labeled Auto
    do
        local shm = make_tmp_shm()
        local p = new_player(shm)
        p.messages["dlssnr"]("preset", "3")
        equal(p.count_vf("preset", 3), 1, "dlssnr preset 3 sends vf-command dlssnr preset 3")
        p.api.state.skin = 2.0
        p.bindings["dlssnr-skin-cycle"]()
        assert(p.osds[#p.osds]:find("Auto", 1, true), "skin=-1 labeled Auto, got: " .. tostring(p.osds[#p.osds]))
        equal(p.native["user-data/ai/nr"]["skin-off"], true, "skin-off=true when skin < 0")
        os.remove(shm)
    end

    -- 7. signal_shm_quit validates SHM magic/version and honors custom :shm=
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

    -- 8. Zero un-namespaced refresh message & zero duplicate *-default keybindings
    do
        local shm = make_tmp_shm()
        local p = new_player(shm)
        equal(p.messages["refresh"], nil, "no un-namespaced refresh message collision")
        equal(p.bindings["dlssnr-toggle-default"], nil, "no duplicate dlssnr-toggle-default binding")
        equal(p.binding_keys["dlssnr-toggle"], "Ctrl+Alt+n", "OOB default key registered directly on dlssnr-toggle")
        equal(p.binding_keys["dlssnr-sharpness-up"], "Ctrl+Alt+x", "conflict-free default key on sharpness-up")
        equal(p.binding_keys["dlssnr-automask-toggle"], "Ctrl+Alt+Shift+k", "conflict-free default key on automask")
        equal(p.binding_keys["truehdr-toggle"], "Ctrl+Alt+Shift+h", "conflict-free default key on truehdr-toggle")
        os.remove(shm)
    end

    -- 9. BUG-P2-01: profile switch while NR active pushes profile tuning overrides to C filter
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
        equal(p.native["user-data/ai/nr"]["profile"], "faithful", "menu state profile=faithful")
        os.remove(shm)
    end
end

local ok, err = pcall(run_all_tests)
os.getenv = real_getenv
os.execute(string.format("rm -rf %q", test_state_home))
assert(ok, err)
print("nr-toggle tests passed")
