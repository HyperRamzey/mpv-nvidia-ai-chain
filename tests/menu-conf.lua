-- Validation tests for the AI Video (VF&X) RMB GUI cascading context menu
-- (etc/menu.conf) against mpv 0.42 select.lua & context_menu.lua rules.
-- Run with plain lua5.1 / luajit:
--     lua5.1 tests/menu-conf.lua

local source = debug.getinfo(1, "S").source:sub(2)
local root = source:match("^(.*)/tests/[^/]+$") or "."
local patch_path = root .. "/vfx-filters.patch"
local work_menu_path = root .. "/../build/work-r15/mpv/etc/menu.conf"
local nr_script = root .. "/scripts/nr-toggle.lua"
local beam_script = root .. "/scripts/beam-sim.lua"

-- Canonical Lane K1 Section 3.2.E AI Video (VF&X) menu specification
-- (used when validating against live Lua scripts and as fallback if etc/menu.conf
-- has not yet been patched in vfx-filters.patch).
local CANONICAL_AI_MENU = table.concat({
    "AI Video (VF&X)\thidden=not get(\"user-data/ai/loaded\", false)",
    "\t&DLSS 5 Neural Render\tdisabled=not get(\"user-data/ai/nr/has-dlssnr\", false)",
    "\t\t&Toggle DLSS 5 NR\tscript-binding nr_toggle/dlssnr-toggle\tchecked=get(\"user-data/ai/nr/on\", false)",
    "",
    "\t\tPasses: &Off (Passthrough)\tscript-binding nr_toggle/dlssnr-off\tchecked=get(\"user-data/ai/nr/active-passes\", 0) == 0",
    "\t\tPasses: &1 Pass (Fast)\tscript-binding nr_toggle/dlssnr-on\tchecked=get(\"user-data/ai/nr/active-passes\", 0) == 1",
    "\t\tPasses: &2 Passes (16-bit Stable)\tscript-binding nr_toggle/dlssnr-on-2pass\tchecked=get(\"user-data/ai/nr/active-passes\", 0) == 2",
    "\t\t&Cycle Passes\tscript-binding nr_toggle/dlssnr-passes-cycle",
    "\t\t&Force Off && Stop Helper\tscript-binding nr_toggle/dlssnr-force-off",
    "",
    "\t\t&Profile",
    "\t\t\t&Faithful (Gentle)\tscript-message-to nr_toggle dlssnr profile faithful\tchecked=get(\"user-data/ai/nr/profile\", \"\") == \"faithful\"",
    "\t\t\t&Natural (Balanced)\tscript-message-to nr_toggle dlssnr profile natural\tchecked=get(\"user-data/ai/nr/profile\", \"\") == \"natural\"",
    "\t\t\t&Cinematic (Detail + Shadow Lift)\tscript-message-to nr_toggle dlssnr profile cinematic\tchecked=get(\"user-data/ai/nr/profile\", \"cinematic\") == \"cinematic\"",
    "\t\t\t&Extreme (Max Reconstruction)\tscript-message-to nr_toggle dlssnr profile extreme\tchecked=get(\"user-data/ai/nr/profile\", \"\") == \"extreme\"",
    "",
    "\t\t\tC&ycle Profile\tscript-binding nr_toggle/dlssnr-profile-cycle",
    "\t\t&Work Scale (Boost)",
    "\t\t\t&25% (Ultra Performance)\tscript-message-to nr_toggle dlssnr scale 0.25\tchecked=get(\"user-data/ai/nr/work-scale-pct\", 50) == 25",
    "\t\t\t&50% (Balanced Default)\tscript-message-to nr_toggle dlssnr scale 0.50\tchecked=get(\"user-data/ai/nr/work-scale-pct\", 50) == 50",
    "\t\t\t&65% (Quality)\tscript-message-to nr_toggle dlssnr scale 0.65\tchecked=get(\"user-data/ai/nr/work-scale-pct\", 50) == 65",
    "\t\t\t&75% (High Quality)\tscript-message-to nr_toggle dlssnr scale 0.75\tchecked=get(\"user-data/ai/nr/work-scale-pct\", 50) == 75",
    "\t\t\t&100% (Native)\tscript-message-to nr_toggle dlssnr scale 1.00\tchecked=get(\"user-data/ai/nr/work-scale-pct\", 50) == 100",
    "",
    "\t\t\tScale &Up\tscript-binding nr_toggle/dlssnr-scale-up",
    "\t\t\tScale &Down\tscript-binding nr_toggle/dlssnr-scale-down",
    "\t\tFine-T&uning",
    "\t\t\t&AutoMask (Protect UI / Text)\tscript-binding nr_toggle/dlssnr-automask-toggle\tchecked=get(\"user-data/ai/nr/automask\", true)",
    "\t\t\tCycle &Skin Protection\tscript-binding nr_toggle/dlssnr-skin-cycle\tchecked=not get(\"user-data/ai/nr/skin-off\", false)",
    "",
    "\t\t\t&Intensity +0.05\tscript-binding nr_toggle/dlssnr-intensity-up",
    "\t\t\tI&ntensity -0.05\tscript-binding nr_toggle/dlssnr-intensity-down",
    "\t\t\tLocal &Tone +0.10\tscript-binding nr_toggle/dlssnr-localtone-up",
    "\t\t\tL&ocal Tone -0.10\tscript-binding nr_toggle/dlssnr-localtone-down",
    "\t\t\tLocal St&ructure +0.10\tscript-binding nr_toggle/dlssnr-localstructure-up",
    "\t\t\tLocal Str&ucture -0.10\tscript-binding nr_toggle/dlssnr-localstructure-down",
    "\t\t\tS&harpness +0.10\tscript-binding nr_toggle/dlssnr-sharpness-up",
    "\t\t\tShar&pness -0.10\tscript-binding nr_toggle/dlssnr-sharpness-down",
    "\tVideo Super Resolution (&VSR)\tdisabled=not get(\"user-data/ai/nr/has-vsr\", false)",
    "\t\t&Scale",
    "\t\t\t&Off (Passthrough)\tscript-message-to nr_toggle vsr scale off\tchecked=get(\"user-data/ai/nr/vsr-scale\", \"off\") == \"off\"",
    "\t\t\t&Auto (Fit Target)\tscript-message-to nr_toggle vsr scale auto\tchecked=get(\"user-data/ai/nr/vsr-scale\", \"\") == \"auto\"",
    "\t\t\t&4/3x (1080p -> 1440p)\tscript-message-to nr_toggle vsr scale 4/3\tchecked=get(\"user-data/ai/nr/vsr-scale\", \"\") == \"4/3\"",
    "\t\t\t1.&5x (3/2)\tscript-message-to nr_toggle vsr scale 1.5\tchecked=get(\"user-data/ai/nr/vsr-scale\", \"\") == \"1.5\"",
    "\t\t\t&2x\tscript-message-to nr_toggle vsr scale 2\tchecked=get(\"user-data/ai/nr/vsr-scale\", \"\") == \"2\"",
    "\t\t\t&3x\tscript-message-to nr_toggle vsr scale 3\tchecked=get(\"user-data/ai/nr/vsr-scale\", \"\") == \"3\"",
    "\t\t\t4&x\tscript-message-to nr_toggle vsr scale 4\tchecked=get(\"user-data/ai/nr/vsr-scale\", \"\") == \"4\"",
    "",
    "\t\t\t&Cycle Scale\tscript-binding nr_toggle/vsr-scale-cycle",
    "\t\t&Mode",
    "\t\t\t&Standard\tscript-message-to nr_toggle vsr mode standard\tchecked=get(\"user-data/ai/nr/vsr-mode\", \"standard\") == \"standard\"",
    "\t\t\t&High Bitrate\tscript-message-to nr_toggle vsr mode high-bitrate\tchecked=get(\"user-data/ai/nr/vsr-mode\", \"\") == \"high-bitrate\"",
    "\t\t\tS&treaming\tscript-message-to nr_toggle vsr mode streaming\tchecked=get(\"user-data/ai/nr/vsr-mode\", \"\") == \"streaming\"",
    "\t\t\t&Denoise (1:1)\tscript-message-to nr_toggle vsr mode denoise\tchecked=get(\"user-data/ai/nr/vsr-mode\", \"\") == \"denoise\"",
    "\t\t\tDe&blur (1:1)\tscript-message-to nr_toggle vsr mode deblur\tchecked=get(\"user-data/ai/nr/vsr-mode\", \"\") == \"deblur\"",
    "",
    "\t\t\t&Cycle Mode\tscript-binding nr_toggle/vsr-mode-cycle",
    "\t\t&Quality",
    "\t\t\t&Low\tscript-message-to nr_toggle vsr quality low\tchecked=get(\"user-data/ai/nr/vsr-quality\", \"\") == \"low\"",
    "\t\t\t&Medium\tscript-message-to nr_toggle vsr quality medium\tchecked=get(\"user-data/ai/nr/vsr-quality\", \"\") == \"medium\"",
    "\t\t\t&High (Default)\tscript-message-to nr_toggle vsr quality high\tchecked=get(\"user-data/ai/nr/vsr-quality\", \"high\") == \"high\"",
    "\t\t\t&Ultra\tscript-message-to nr_toggle vsr quality ultra\tchecked=get(\"user-data/ai/nr/vsr-quality\", \"\") == \"ultra\"",
    "\t\tS&trength",
    "\t\t\t&25%\tscript-message-to nr_toggle vsr strength 0.25\tchecked=get(\"user-data/ai/nr/vsr-strength\", 100) == 25",
    "\t\t\t&50%\tscript-message-to nr_toggle vsr strength 0.50\tchecked=get(\"user-data/ai/nr/vsr-strength\", 100) == 50",
    "\t\t\t&75%\tscript-message-to nr_toggle vsr strength 0.75\tchecked=get(\"user-data/ai/nr/vsr-strength\", 100) == 75",
    "\t\t\t&100% (Default)\tscript-message-to nr_toggle vsr strength 1.00\tchecked=get(\"user-data/ai/nr/vsr-strength\", 100) == 100",
    "",
    "\t\t\tStrength &Up (+0.10)\tscript-binding nr_toggle/vsr-strength-up",
    "\t\t\tStrength &Down (-0.10)\tscript-binding nr_toggle/vsr-strength-down",
    "\t&TrueHDR (SDR -> HDR10)\tdisabled=not get(\"user-data/ai/nr/has-truehdr\", false)",
    "\t\t&Enable TrueHDR\tscript-binding nr_toggle/truehdr-toggle\tchecked=get(\"user-data/ai/nr/truehdr-on\", false)",
    "\t\t&Peak Luminance",
    "\t\t\t&400 nits\tscript-message-to nr_toggle truehdr luminance 400\tchecked=get(\"user-data/ai/nr/truehdr-lum\", 630) == 400",
    "\t\t\t&630 nits (Default OLED)\tscript-message-to nr_toggle truehdr luminance 630\tchecked=get(\"user-data/ai/nr/truehdr-lum\", 630) == 630",
    "\t\t\t&800 nits\tscript-message-to nr_toggle truehdr luminance 800\tchecked=get(\"user-data/ai/nr/truehdr-lum\", 630) == 800",
    "\t\t\t&1000 nits\tscript-message-to nr_toggle truehdr luminance 1000\tchecked=get(\"user-data/ai/nr/truehdr-lum\", 630) == 1000",
    "\t\t\t1&500 nits\tscript-message-to nr_toggle truehdr luminance 1500\tchecked=get(\"user-data/ai/nr/truehdr-lum\", 630) == 1500",
    "\t\t\t&2000 nits\tscript-message-to nr_toggle truehdr luminance 2000\tchecked=get(\"user-data/ai/nr/truehdr-lum\", 630) == 2000",
    "",
    "\t\t\t&Cycle Peak Luminance\tscript-binding nr_toggle/truehdr-lum-cycle",
    "\t&Frame Generation (VFG)\tdisabled=not get(\"user-data/ai/nr/has-vfg\", false)",
    "\t\t&Toggle VFG (Auto / Off)\tscript-binding nr_toggle/vfg-toggle\tchecked=get(\"user-data/ai/nr/vfg-fps\", \"off\") ~= \"off\"",
    "\t\t&Scene-Cut Detection\tscript-binding nr_toggle/vfg-scenecut-toggle\tchecked=get(\"user-data/ai/nr/vfg-scenecut\", false)",
    "",
    "\t\t&Multiplier",
    "\t\t\t&Auto (Fit Display Refresh)\tscript-message-to nr_toggle vfg fps auto\tchecked=get(\"user-data/ai/nr/vfg-fps\", \"auto\") == \"auto\"",
    "\t\t\t&2x\tscript-message-to nr_toggle vfg fps 2\tchecked=get(\"user-data/ai/nr/vfg-fps\", \"\") == \"2\"",
    "\t\t\t&3x\tscript-message-to nr_toggle vfg fps 3\tchecked=get(\"user-data/ai/nr/vfg-fps\", \"\") == \"3\"",
    "\t\t\t&4x\tscript-message-to nr_toggle vfg fps 4\tchecked=get(\"user-data/ai/nr/vfg-fps\", \"\") == \"4\"",
    "\t\t\t&6x\tscript-message-to nr_toggle vfg fps 6\tchecked=get(\"user-data/ai/nr/vfg-fps\", \"\") == \"6\"",
    "\t\t\t&8x\tscript-message-to nr_toggle vfg fps 8\tchecked=get(\"user-data/ai/nr/vfg-fps\", \"\") == \"8\"",
    "\t\t\t&Off\tscript-message-to nr_toggle vfg fps off\tchecked=get(\"user-data/ai/nr/vfg-fps\", \"\") == \"off\"",
    "",
    "\t\t\t&Cycle Multiplier\tscript-binding nr_toggle/vfg-fps-cycle",
    "\t\tAuto-Ma&x Multiplier Ceiling",
    "\t\t\t&4x\tscript-message-to nr_toggle vfg auto-max 4\tchecked=get(\"user-data/ai/nr/vfg-automax\", 5) == 4",
    "\t\t\t&5x (Default)\tscript-message-to nr_toggle vfg auto-max 5\tchecked=get(\"user-data/ai/nr/vfg-automax\", 5) == 5",
    "\t\t\t&6x (144 Hz)\tscript-message-to nr_toggle vfg auto-max 6\tchecked=get(\"user-data/ai/nr/vfg-automax\", 5) == 6",
    "\t\t\t&8x (240 Hz)\tscript-message-to nr_toggle vfg auto-max 8\tchecked=get(\"user-data/ai/nr/vfg-automax\", 5) == 8",
    "\t\tAuto-&Cap FPS Ceiling",
    "\t\t\t&Follow Display Refresh (0)\tscript-message-to nr_toggle vfg auto-cap 0\tchecked=get(\"user-data/ai/nr/vfg-autocap\", 0) == 0",
    "\t\t\t1&20 fps\tscript-message-to nr_toggle vfg auto-cap 120\tchecked=get(\"user-data/ai/nr/vfg-autocap\", 0) == 120",
    "\t\t\t1&44 fps (Clean 4K DoVi)\tscript-message-to nr_toggle vfg auto-cap 144\tchecked=get(\"user-data/ai/nr/vfg-autocap\", 0) == 144",
    "\t&CRT Beam Simulator\tdisabled=not p[\"current-tracks/video\"]",
    "\t\t&Toggle CRT Beam Simulator\tscript-binding beam_sim/beam-toggle\tchecked=get(\"user-data/ai/beam/on\", false)",
    "\t\t&Reset Subframes / Gain / Strength to Auto\tscript-binding beam_sim/beam-reset-auto",
    "",
    "\t\t&Subframes (Refreshes / Sweep)",
    "\t\t\t&Auto (72 Hz Target Sweep)\tscript-binding beam_sim/beam-subframes-auto\tchecked=get(\"user-data/ai/beam/subframes-auto\", true)",
    "\t\t\t&2 Subframes\tscript-message-to beam_sim beam subframes 2\tchecked=not get(\"user-data/ai/beam/subframes-auto\", true) and get(\"user-data/ai/beam/subframes\", 0) == 2",
    "\t\t\t&3 Subframes\tscript-message-to beam_sim beam subframes 3\tchecked=not get(\"user-data/ai/beam/subframes-auto\", true) and get(\"user-data/ai/beam/subframes\", 0) == 3",
    "\t\t\t&4 Subframes\tscript-message-to beam_sim beam subframes 4\tchecked=not get(\"user-data/ai/beam/subframes-auto\", true) and get(\"user-data/ai/beam/subframes\", 0) == 4",
    "\t\t\t&6 Subframes\tscript-message-to beam_sim beam subframes 6\tchecked=not get(\"user-data/ai/beam/subframes-auto\", true) and get(\"user-data/ai/beam/subframes\", 0) == 6",
    "\t\t\t&8 Subframes\tscript-message-to beam_sim beam subframes 8\tchecked=not get(\"user-data/ai/beam/subframes-auto\", true) and get(\"user-data/ai/beam/subframes\", 0) == 8",
    "\t\t\t1&0 Subframes\tscript-message-to beam_sim beam subframes 10\tchecked=not get(\"user-data/ai/beam/subframes-auto\", true) and get(\"user-data/ai/beam/subframes\", 0) == 10",
    "\t\t\t12 S&ubframes\tscript-message-to beam_sim beam subframes 12\tchecked=not get(\"user-data/ai/beam/subframes-auto\", true) and get(\"user-data/ai/beam/subframes\", 0) == 12",
    "",
    "\t\t\t&Cycle Subframes\tscript-binding beam_sim/beam-subframes-cycle",
    "\t\tScan &Direction",
    "\t\t\tTop -> Bottom (&Down, CRT Default)\tscript-message-to beam_sim beam direction top2bottom\tchecked=get(\"user-data/ai/beam/direction\", \"top2bottom\") == \"top2bottom\"",
    "\t\t\tBottom -> Top (&Up)\tscript-message-to beam_sim beam direction bottom2top\tchecked=get(\"user-data/ai/beam/direction\", \"\") == \"bottom2top\"",
    "\t\t\tLeft -> &Right\tscript-message-to beam_sim beam direction left2right\tchecked=get(\"user-data/ai/beam/direction\", \"\") == \"left2right\"",
    "\t\t\t&Left <- Right\tscript-message-to beam_sim beam direction right2left\tchecked=get(\"user-data/ai/beam/direction\", \"\") == \"right2left\"",
    "\t\t\t&Global Strobe (BFI)\tscript-message-to beam_sim beam direction global\tchecked=get(\"user-data/ai/beam/direction\", \"\") == \"global\"",
    "",
    "\t\t\t&Cycle Direction\tscript-binding beam_sim/beam-direction-cycle",
    "\t\tHDR &Headroom (PQ Peak Flash)",
    "\t\t\t&1.0x (No Peak Boost)\tscript-message-to beam_sim beam headroom 1.0\tchecked=get(\"user-data/ai/beam/headroom-x100\", 100) == 100",
    "\t\t\t1.&5x\tscript-message-to beam_sim beam headroom 1.5\tchecked=get(\"user-data/ai/beam/headroom-x100\", 100) == 150",
    "\t\t\t&2.0x\tscript-message-to beam_sim beam headroom 2.0\tchecked=get(\"user-data/ai/beam/headroom-x100\", 100) == 200",
    "\t\t\t&3.0x\tscript-message-to beam_sim beam headroom 3.0\tchecked=get(\"user-data/ai/beam/headroom-x100\", 100) == 300",
    "\t\t\t&4.0x\tscript-message-to beam_sim beam headroom 4.0\tchecked=get(\"user-data/ai/beam/headroom-x100\", 100) == 400",
    "",
    "\t\t\tHeadroom &Up (+0.25x)\tscript-binding beam_sim/beam-headroom-up",
    "\t\t\tHeadroom &Down (-0.25x)\tscript-binding beam_sim/beam-headroom-down",
    "\t\t&Modulation Strength (Flicker Depth)",
    "\t\t\t&Auto (1/k Below 110 Hz)\tscript-message-to beam_sim beam strength\tchecked=get(\"user-data/ai/beam/strength-auto\", true)",
    "\t\t\t&25%\tscript-message-to beam_sim beam strength 0.25\tchecked=not get(\"user-data/ai/beam/strength-auto\", true) and get(\"user-data/ai/beam/strength-pct\", 100) == 25",
    "\t\t\t&50%\tscript-message-to beam_sim beam strength 0.50\tchecked=not get(\"user-data/ai/beam/strength-auto\", true) and get(\"user-data/ai/beam/strength-pct\", 100) == 50",
    "\t\t\t&75%\tscript-message-to beam_sim beam strength 0.75\tchecked=not get(\"user-data/ai/beam/strength-auto\", true) and get(\"user-data/ai/beam/strength-pct\", 100) == 75",
    "\t\t\t&100% (Full Reference Depth)\tscript-message-to beam_sim beam strength 1.00\tchecked=not get(\"user-data/ai/beam/strength-auto\", true) and get(\"user-data/ai/beam/strength-pct\", 100) == 100",
    "",
    "\t\t\tStrength &Up (+0.05)\tscript-binding beam_sim/beam-strength-up",
    "\t\t\tStrength &Down (-0.05)\tscript-binding beam_sim/beam-strength-down",
    "\t\t&Phosphor, Gain && Phase",
    "\t\t\t&Chroma Balance (Single RGB Window)\tscript-binding beam_sim/beam-chroma-toggle\tchecked=get(\"user-data/ai/beam/chroma-balance\", true)",
    "\t\t\tLCD &Anti-Retention Phase Slew\tscript-binding beam_sim/beam-anti-retention-toggle\tchecked=get(\"user-data/ai/beam/anti-retention\", false)",
    "\t\t\t&Drop-Frame Autotune && Ducking\tscript-message-to beam_sim beam autotune-toggle\tchecked=get(\"user-data/ai/beam/autotune\", true)",
    "",
    "\t\t\t&Gain Auto (1.0)\tscript-binding beam_sim/beam-gain-auto\tchecked=get(\"user-data/ai/beam/gain-auto\", true)",
    "\t\t\tGain &Up (+0.025)\tscript-binding beam_sim/beam-gain-up",
    "\t\t\tGain Do&wn (-0.025)\tscript-binding beam_sim/beam-gain-down",
    "\t\t\tRaster Phase &+0.05\tscript-binding beam_sim/beam-raster-up",
    "\t\t\tRaster Phase &-0.05\tscript-binding beam_sim/beam-raster-down",
    "",
    "\t&HUD && Status",
    "\t\tShow &AI Chain && DLSS 5 HUD\tscript-binding nr_toggle/dlssnr-status",
    "\t\tShow &CRT Beam Simulator Status\tscript-binding beam_sim/beam-status",
}, "\n") .. "\n"

local function read_file(path)
    local f = io.open(path, "rb")
    if not f then return nil end
    local s = f:read("*a")
    f:close()
    return s
end

-- Extract added etc/menu.conf block from vfx-filters.patch if present.
local function extract_menu_from_patch(patch_text)
    if not patch_text then return nil end
    local in_menu = false
    local lines = {}
    for line in (patch_text .. "\n"):gmatch("(.-)\r?\n") do
        if line:match("^diff %-%-git ") then
            in_menu = line:find("etc/menu.conf", 1, true) ~= nil
        elseif in_menu then
            if line:sub(1, 3) == "+++" or line:sub(1, 3) == "---" or line:sub(1, 2) == "@@" then
                -- header
            elseif line:sub(1, 1) == "+" then
                lines[#lines + 1] = line:sub(2)
            end
        end
    end
    if #lines == 0 then return nil end
    return table.concat(lines, "\n") .. "\n"
end

-- Load actual nr-toggle.lua & beam-sim.lua in a minimal sandbox to collect
-- every real script-binding, script-message, and published user-data/ai/* tree!
local function introspect_scripts()
    local registry = {
        bindings = { nr_toggle = {}, beam_sim = {} },
        messages = { nr_toggle = {}, beam_sim = {} },
        user_data = {},
    }

    local function load_one(script_id, path)
        local mp = {}
        local vf_list = {
            { name = "dlssnr", label = "dlssnr", enabled = true, params = { passes = "0" } },
            { name = "vsr", label = "vsr", enabled = true, params = { scale = "auto" } },
            { name = "truehdr", label = "truehdr", enabled = true, params = { enable = "no", luminance = "630" } },
            { name = "vfg", label = "vfg", enabled = true, params = { fps = "auto" } },
        }
        function mp.get_time() return 0 end
        function mp.get_property(_, def) return def or "" end
        function mp.get_property_number(_, def) return def or 0 end
        function mp.get_property_bool(_, def) return def or false end
        function mp.get_property_native(name, def)
            if name == "vf" then return vf_list end
            return def
        end
        function mp.set_property() end
        function mp.set_property_native(name, val)
            registry.user_data[name] = val
        end
        function mp.osd_message() end
        function mp.observe_property() end
        function mp.unobserve_property() end
        function mp.register_event() end
        function mp.add_timeout() return { kill = function() end } end
        function mp.add_periodic_timer() return { kill = function() end } end
        function mp.commandv() end
        function mp.command_native() return { status = 0, stdout = "", stderr = "" } end
        function mp.command_native_async(_, cb) if cb then cb(true, nil, nil) end end
        function mp.add_key_binding(_, name, cb)
            registry.bindings[script_id][name] = cb
        end
        function mp.register_script_message(name, cb)
            registry.messages[script_id][name] = cb
        end

        package.loaded["mp"] = mp
        package.loaded["mp.msg"] = { info = function() end, warn = function() end, error = function() end }
        package.loaded["mp.utils"] = { getpid = function() return 1 end, readdir = function() return {} end }
        _G.mp = mp
        dofile(path)
    end

    load_one("nr_toggle", nr_script)
    load_one("beam_sim", beam_script)
    return registry
end

local BUILTIN_SUBMENUS = {
    ["$playlist"] = true, ["$tracks"] = true, ["$chapters"] = true, ["$editions"] = true,
    ["$video-tracks"] = true, ["$audio-tracks"] = true, ["$audio-devices"] = true,
    ["$sub-tracks"] = true, ["$secondary-sub-tracks"] = true, ["$profiles"] = true,
}

-- Resolve hierarchical user-data/ai/... path against published Lua tables.
local function lookup_userdata(root_map, prop)
    if root_map[prop] ~= nil then return root_map[prop] end
    for prefix, tbl in pairs(root_map) do
        if type(tbl) == "table" and prop:sub(1, #prefix + 1) == prefix .. "/" then
            local key = prop:sub(#prefix + 2)
            if tbl[key] ~= nil then return tbl[key] end
        end
    end
    return nil
end

-- Exact select.lua + context_menu.lua validation engine.
local function validate_menu_text(menu_text, registry, require_ai_scripts)
    local errors = {}
    local function fail(msg) errors[#errors + 1] = msg end

    if menu_text:sub(-1) ~= "\n" then
        fail("menu.conf must end with a trailing newline (select.lua:1358 drops final line without \\n)")
    end

    local lines = {}
    for line in menu_text:gmatch("(.-)\r?\n") do
        lines[#lines + 1] = line
    end

    local root_menu = {}
    local menus_by_depth = { [""] = root_menu }
    local last_ws = ""

    local STOCK_DEFAULTS = {
        ["current-tracks/video"] = true,
        ["playlist-count"] = 1,
        ["video-aspect-override"] = -2,
        ["speed"] = 1,
        ["image-display-duration"] = 1,
        ["osd-level"] = 1,
        ["video-zoom"] = 0,
        ["video-pan-x"] = 0,
        ["video-pan-y"] = 0,
        ["video-align-x"] = 0,
        ["video-align-y"] = 0,
    }

    local function build_env(ud_map)
        local env = {
            math = math,
            tostring = tostring,
            tonumber = tonumber,
            get = function(name, def)
                if STOCK_DEFAULTS[name] ~= nil then return STOCK_DEFAULTS[name] end
                local v = lookup_userdata(ud_map, name)
                if v == nil then return def end
                return v
            end,
        }
        env.p = setmetatable({}, {
            __index = function(_, key)
                -- Mirrors select.lua:940 magic_get underscore -> hyphen rewrite.
                return env.get(key:gsub("_", "-"), nil)
            end,
        })
        return setmetatable(env, {
            __index = function(_, key)
                return env.get(key:gsub("_", "-"), nil)
            end,
        })
    end

    local empty_env = build_env({})
    local live_env = build_env(registry.user_data)

    local function eval_chunk(expr, env)
        local load51 = rawget(_G, "loadstring")
        local setenv51 = rawget(_G, "setfenv")
        if type(load51) == "function" and type(setenv51) == "function" then
            local chunk, cerr = load51("return " .. expr)
            if not chunk then return false, "compile", cerr end
            setenv51(chunk, env)
            local ok, err = pcall(chunk)
            if not ok then return false, "runtime", err end
            return true, nil, nil
        end
        local chunk, cerr = load("return " .. expr, "cond", "t", env)
        if not chunk then return false, "compile", cerr end
        local ok, err = pcall(chunk)
        if not ok then return false, "runtime", err end
        return true, nil, nil
    end

    for idx, line in ipairs(lines) do
        if line ~= "" and line:match("^%s*$") then
            fail(string.format("line %d: whitespace-only separator line (must be empty string)", idx))
        elseif line == "" then
            if lines[idx + 1] then
                local next_ws = lines[idx + 1]:match("^%s*")
                local target_menu = menus_by_depth[next_ws]
                if not target_menu then
                    fail(string.format("line %d: separator before unknown indentation depth", idx))
                else
                    target_menu[#target_menu + 1] = { type = "separator", line = idx }
                end
            end
        else
            local ws = line:match("^%s*")
            if ws:find(" ", 1, true) then
                fail(string.format("line %d: indentation uses spaces instead of tabs", idx))
            end
            local body = line:sub(#ws + 1)

            -- select.lua:1286 token splitting on \t+
            local tokens = {}
            for tok in body:gmatch("(.-)\t+") do
                tokens[#tokens + 1] = tok
            end
            tokens[#tokens + 1] = body:gsub(".*\t+", "")

            local title = tokens[1]
            local is_builtin = BUILTIN_SUBMENUS[tokens[2]] == true
            local item = { title = title, line = idx, cmd = nil, submenu = nil }

            if not is_builtin then
                local state_start = 3
                for _, st in ipairs({ "checked", "disabled", "hidden" }) do
                    if not tokens[2] or tokens[2]:find("^%s*" .. st .. "=") then
                        state_start = 2
                        break
                    end
                end
                if state_start == 2 then
                    item.submenu = {}
                else
                    item.cmd = tokens[2]
                end

                for ti = state_start, #tokens do
                    local st, cond = tokens[ti]:match("(%S-)=(.*)")
                    if not st or (st ~= "checked" and st ~= "disabled" and st ~= "hidden") then
                        fail(string.format("line %d: malformed condition token %q", idx, tostring(tokens[ti])))
                    else
                        -- Guard against select.lua:940 underscore trap in user-data/ai/...
                        for ud_path in cond:gmatch("user%-data/ai/[%w_%-/]+") do
                            if ud_path:find("_", 1, true) then
                                fail(string.format("line %d: underscore in %q (breaks select.lua p[] hyphen rewrite)", idx, ud_path))
                            end
                        end
                        for env_name, env in pairs({ empty = empty_env, live = live_env }) do
                            local ok, phase, err = eval_chunk(cond, env)
                            if not ok then
                                if phase == "compile" then
                                    fail(string.format("line %d: invalid Lua condition %q: %s", idx, cond, tostring(err)))
                                    break
                                else
                                    fail(string.format("line %d: condition %q failed in %s env: %s", idx, cond, env_name, tostring(err)))
                                end
                            end
                        end
                    end
                end
            end

            -- Validate command targets against live scripts/nr-toggle.lua & scripts/beam-sim.lua
            local cmd_str = item.cmd
            if type(cmd_str) == "string" and require_ai_scripts then
                local sc, bind = cmd_str:match("^script%-binding%s+([^/%s]+)/([^%s]+)$")
                if sc == "nr_toggle" or sc == "beam_sim" then
                    if not registry.bindings[sc][bind] then
                        fail(string.format("line %d: missing script-binding %s/%s", idx, sc, bind))
                    end
                end
                local msc, mname = cmd_str:match("^script%-message%-to%s+([^%s]+)%s+([^%s]+)")
                if msc == "nr_toggle" or msc == "beam_sim" then
                    if not registry.messages[msc][mname] then
                        fail(string.format("line %d: missing script-message %s %s", idx, msc, mname))
                    end
                end
            end

            if #ws > #last_ws then
                local prev_menu = menus_by_depth[last_ws]
                if not prev_menu or not prev_menu[#prev_menu] or not prev_menu[#prev_menu].submenu then
                    fail(string.format("line %d: indented without parent submenu", idx))
                else
                    menus_by_depth[ws] = prev_menu[#prev_menu].submenu
                end
            end
            local cur_menu = menus_by_depth[ws]
            if not cur_menu then
                fail(string.format("line %d: invalid indentation level", idx))
            else
                cur_menu[#cur_menu + 1] = item
                last_ws = ws
            end
        end
    end

    -- Validate unique & sibling mnemonics & escaped && across the AI Video (VF&X)
    -- subtree, and verify AI Video (VF&X)'s top-level '&x' does not collide with
    -- any stock root-level mnemonic in mpv's etc/menu.conf.
    local function extract_hints(title)
        local stripped = title:gsub("&&", "\0")
        local hints = {}
        for ch in stripped:gmatch("&(.)") do
            hints[#hints + 1] = ch:lower()
        end
        return hints
    end

    local function check_menu_level(items, path_label)
        local seen_hints = {}
        for _, it in ipairs(items) do
            if it.type ~= "separator" then
                local hints = extract_hints(it.title)
                if #hints > 1 then
                    fail(string.format("line %d (%s): multiple unescaped '&' in %q (use '&&' for literal '&')",
                        it.line, path_label, it.title))
                end
                if #hints == 1 then
                    local h = hints[1]
                    if seen_hints[h] then
                        fail(string.format("line %d (%s): duplicate sibling mnemonic '&%s' in %q (already used on line %d)",
                            it.line, path_label, h, it.title, seen_hints[h]))
                    else
                        seen_hints[h] = it.line
                    end
                end
                if it.submenu then
                    check_menu_level(it.submenu, path_label .. " > " .. it.title)
                end
            end
        end
    end

    local ai_root = nil
    local ai_hints = {}
    for _, it in ipairs(root_menu) do
        if it.type ~= "separator" and it.title == "AI Video (VF&X)" then
            ai_root = it
            ai_hints = extract_hints(it.title)
            if #ai_hints ~= 1 then
                fail(string.format("line %d: AI Video root must have exactly 1 '&' mnemonic", it.line))
            end
            if it.submenu then
                check_menu_level(it.submenu, "root > " .. it.title)
            end
        end
    end
    if ai_root and #ai_hints == 1 then
        for _, it in ipairs(root_menu) do
            if it ~= ai_root and it.type ~= "separator" then
                for _, h in ipairs(extract_hints(it.title)) do
                    if h == ai_hints[1] then
                        fail(string.format("line %d (root): AI Video mnemonic '&%s' collides with stock item %q (line %d)",
                            ai_root.line, h, it.title, it.line))
                    end
                end
            end
        end
    end
    return errors
end

local registry = introspect_scripts()

-- 1. Validate canonical AI Video (VF&X) menu spec against live nr-toggle.lua & beam-sim.lua.
do
    local errs = validate_menu_text(CANONICAL_AI_MENU, registry, true)
    assert(#errs == 0, "Canonical AI Video (VF&X) menu errors:\n" .. table.concat(errs, "\n"))
end

-- 2. If vfx-filters.patch or work-r15/mpv/etc/menu.conf contains the patched menu, validate it too!
do
    local patch_menu = extract_menu_from_patch(read_file(patch_path))
    if patch_menu and patch_menu:find("AI Video (VF&X)", 1, true) then
        local errs = validate_menu_text(patch_menu, registry, true)
        assert(#errs == 0, "vfx-filters.patch etc/menu.conf errors:\n" .. table.concat(errs, "\n"))
    end
    local work_menu = read_file(work_menu_path)
    if work_menu and work_menu:find("AI Video (VF&X)", 1, true) then
        local errs = validate_menu_text(work_menu, registry, true)
        assert(#errs == 0, "work-r15 etc/menu.conf errors:\n" .. table.concat(errs, "\n"))
    end
end

-- 3. Negative self-tests proving the validator catches every class of menu.conf breakage.
do
    local bad_underscore = "AI Video (VF&X)\thidden=not get(\"user-data/ai/nr/has_dlssnr\", false)\n"
    local e1 = validate_menu_text(bad_underscore, registry, true)
    assert(#e1 > 0 and e1[1]:find("underscore", 1, true), "must reject underscore in user-data/ai/...")

    local bad_mnemonic = "AI Video (VF&X)\n\t&Alpha\tscript-binding nr_toggle/dlssnr-toggle\n\t&Another\tscript-binding nr_toggle/dlssnr-off\n"
    local e2 = validate_menu_text(bad_mnemonic, registry, true)
    assert(#e2 > 0 and e2[1]:find("duplicate sibling mnemonic", 1, true), "must reject duplicate sibling & mnemonic")

    local bad_amp = "AI Video (VF&X)\n\t&Force & Stop\tscript-binding nr_toggle/dlssnr-force-off\n"
    local e3 = validate_menu_text(bad_amp, registry, true)
    assert(#e3 > 0 and e3[1]:find("multiple unescaped", 1, true), "must reject unescaped double &")

    local bad_binding = "AI Video (VF&X)\n\t&Broken\tscript-binding nr_toggle/does-not-exist\n"
    local e4 = validate_menu_text(bad_binding, registry, true)
    assert(#e4 > 0 and e4[1]:find("missing script-binding", 1, true), "must reject missing script-binding")

    local bad_spaces = "AI Video (VF&X)\n    &Spaced\tscript-binding nr_toggle/dlssnr-toggle\n"
    local e5 = validate_menu_text(bad_spaces, registry, true)
    assert(#e5 > 0 and e5[1]:find("spaces instead of tabs", 1, true), "must reject space indentation")
end

print("menu-conf tests passed")
