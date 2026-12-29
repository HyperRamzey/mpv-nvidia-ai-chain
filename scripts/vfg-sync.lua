-- vfg-sync.lua -- Keep VFG's max-fps / auto-max and TrueHDR's SDR/HDR enable
-- and peak luminance aligned with the active display output, and publish
-- reactive user-data/ai/vfg-sync state for the RMB context menu.

local mp = _G.mp or require "mp"

local FALLBACK_FPS = 60
local MAX_FPS = 1000
local DEFAULT_TRUEHDR_LUM = 630
local last_cap
local last_auto_max
local automax_manual = nil
local last_chain
local attempts, attempt_key = 0, nil

-- TrueHDR display-aware sync state:
--   truehdr_manual == nil         -> auto (enable on HDR target, disable on SDR target)
--   truehdr_manual == true/false  -> user forced on/off
--   truehdr_lum_manual == number  -> user manually pinned peak luminance
local truehdr_manual = nil
local truehdr_lum_manual = nil
local last_truehdr_en = nil
local last_truehdr_lum = nil

local function clamp(v, lo, hi)
    if v < lo then return lo end
    if v > hi then return hi end
    return v
end

local function current_cap()
    local hz = mp.get_property_number("display-fps", 0)
    if type(hz) ~= "number" or hz ~= hz or hz < 20 or hz > MAX_FPS then
        return FALLBACK_FPS
    end
    return hz
end

-- Panel-aware VFG auto-max: 144 Hz panels divide 24p cleanly at x6 (144 fps);
-- 120 / 165 / 240 / 360 Hz panels cap at x5 (120 fps for 24p).
local function panel_auto_max(hz)
    if type(hz) == "number" and hz >= 140 and hz <= 150 then
        return 6
    end
    return 5
end

local function has_filter(chain, name)
    if type(chain) ~= "string" or chain == "" then
        return false
    end
    local prefix_colon = name .. ":"
    local prefix_eq = name .. "="
    for item in chain:gmatch("[^,]+") do
        if item:sub(1, 1) ~= "!" then
            local body = item:gsub("^@[^:]+:", "")
            if body == name or body:sub(1, #prefix_colon) == prefix_colon
               or body:sub(1, #prefix_eq) == prefix_eq then
                return true
            end
        end
    end
    return false
end

local function publish_vfg_sync()
    if type(mp.set_property_native) ~= "function" then return end
    mp.set_property_native("user-data/ai/vfg-sync", {
        ["max-fps"] = last_cap or current_cap(),
        ["active"]  = has_filter(last_chain, "vfg"),
    })
end

local function notify_nr_truehdr(en, lum)
    if type(mp.commandv) == "function" then
        mp.commandv("script-message-to", "nr_toggle", "truehdr", "sync",
                    en and "yes" or "no", tostring(lum or DEFAULT_TRUEHDR_LUM))
    end
end

local function apply_vfg(force)
    if not has_filter(last_chain, "vfg") then
        publish_vfg_sync()
        return
    end
    local cap = current_cap()
    local amax = automax_manual or panel_auto_max(cap)
    if not force and cap == last_cap and amax == last_auto_max then
        return
    end
    local key = tostring(last_chain) .. "|" .. tostring(cap) .. "|" .. tostring(amax)
    if key ~= attempt_key then
        attempt_key, attempts = key, 0
    end
    if attempts >= 3 then
        return
    end
    attempts = attempts + 1

    local _, err = mp.command_native({
        "vf-command", "vfg", "max-fps", string.format("%.17g", cap),
    })
    if err == nil then
        last_cap = cap
        attempts = 0
        if amax ~= last_auto_max or force then
            local _, err2 = mp.command_native({
                "vf-command", "vfg", "auto-max", tostring(amax),
            })
            if err2 == nil then
                last_auto_max = amax
                if type(mp.commandv) == "function" then
                    mp.commandv("script-message-to", "nr_toggle", "vfg", "sync-automax", tostring(amax))
                end
            end
        end
        publish_vfg_sync()
    end
end

local function detect_target_hdr()
    local tgt = mp.get_property("video-target-params/gamma", "")
    local is_hdr = (tgt == "pq" or tgt == "scrgb" or tgt == "hlg")
    local peak = mp.get_property_number("video-target-params/max-luma", 0)
    if type(peak) ~= "number" or peak <= 0 or peak >= 9900 then
        local tp = mp.get_property_number("target-peak", 0)
        if type(tp) == "number" and tp > 0 and tp < 9900 then
            peak = tp
        else
            peak = DEFAULT_TRUEHDR_LUM
        end
    end
    local lum = math.floor(clamp(peak, 400, 2000) + 0.5)
    return is_hdr, lum
end

local function apply_truehdr(force)
    if not has_filter(last_chain, "truehdr") then
        return
    end
    local target_hdr, auto_lum = detect_target_hdr()
    local lum = truehdr_lum_manual or auto_lum
    local want_en
    if truehdr_manual ~= nil then
        want_en = truehdr_manual
    else
        want_en = target_hdr
    end
    local changed = false
    if force or want_en ~= last_truehdr_en then
        local _, err = mp.command_native({
            "vf-command", "truehdr", "enable", want_en and "yes" or "no",
        })
        if err == nil then
            last_truehdr_en = want_en
            changed = true
        end
    end
    if want_en and (force or lum ~= last_truehdr_lum) then
        local _, err = mp.command_native({
            "vf-command", "truehdr", "luminance", tostring(lum),
        })
        if err == nil then
            last_truehdr_lum = lum
            changed = true
        end
    end
    if changed then
        notify_nr_truehdr(last_truehdr_en, last_truehdr_lum or lum)
    end
end

local function apply(force)
    apply_vfg(force)
    apply_truehdr(force)
end

local function on_filter_change(_, chain)
    if last_chain ~= nil and chain ~= last_chain then
        last_cap = nil
        last_auto_max = nil
        last_truehdr_en = nil
        last_truehdr_lum = nil
    end
    last_chain = chain
    publish_vfg_sync()
    apply(false)
end

local function on_display_change()
    apply_vfg(false)
end

local function on_target_change()
    apply_truehdr(false)
end

local function toggle_truehdr()
    if not has_filter(last_chain, "truehdr") then
        mp.osd_message("TrueHDR: filter not in chain (use mpv-ai)", 2.5)
        return
    end
    local cur = (last_truehdr_en == true)
    truehdr_manual = not cur
    apply_truehdr(true)
    mp.osd_message("TrueHDR: " .. (truehdr_manual and "ON (manual)" or "OFF (manual)"), 2.0)
end

mp.observe_property("display-fps", "number", on_display_change)
mp.observe_property("vf", "string", on_filter_change)
mp.observe_property("video-target-params/gamma", "string", on_target_change)
mp.observe_property("video-target-params/max-luma", "number", on_target_change)
mp.observe_property("target-peak", "number", on_target_change)

mp.register_event("start-file", function()
    last_cap = nil
    last_auto_max = nil
    last_truehdr_en = nil
    last_truehdr_lum = nil
end)
-- Deduplicate startup file-loaded / video-reconfig bursts via apply(false):
-- start-file clears cached state so the first event applies once, while a
-- back-to-back reconfig with identical display/target params emits 0 duplicates.
mp.register_event("file-loaded", function()
    apply(false)
end)
mp.register_event("video-reconfig", function()
    apply(false)
end)

mp.add_key_binding(nil, "truehdr-toggle", toggle_truehdr)
mp.register_script_message("truehdr", function(cmd, arg1)
    cmd = (cmd or ""):lower()
    if cmd == "toggle" then
        toggle_truehdr()
    elseif cmd == "on" then
        truehdr_manual = true
        apply_truehdr(true)
        mp.osd_message("TrueHDR: ON (manual)", 2.0)
    elseif cmd == "off" then
        truehdr_manual = false
        apply_truehdr(true)
        mp.osd_message("TrueHDR: OFF (manual)", 2.0)
    elseif cmd == "auto" then
        truehdr_manual = nil
        truehdr_lum_manual = nil
        apply_truehdr(true)
        mp.osd_message("TrueHDR: AUTO (" .. (last_truehdr_en and "HDR target ON" or "SDR target OFF") .. ")", 2.0)
    elseif cmd == "manual-enable" then
        local v = (arg1 or ""):lower()
        truehdr_manual = (v == "yes" or v == "true" or v == "1")
        last_truehdr_en = truehdr_manual
    elseif cmd == "manual-lum" then
        local lum = tonumber(arg1)
        if lum then
            truehdr_lum_manual = math.floor(clamp(lum, 400, 2000) + 0.5)
            last_truehdr_lum = truehdr_lum_manual
        end
    end
end)

mp.register_script_message("vfg", function(cmd, arg1)
    cmd = (cmd or ""):lower()
    if cmd == "manual-automax" then
        local n = tonumber(arg1)
        if n then
            automax_manual = math.floor(clamp(n, 2, 8) + 0.5)
            last_auto_max = automax_manual
        end
    elseif cmd == "auto-automax" then
        automax_manual = nil
        apply_vfg(true)
    end
end)

publish_vfg_sync()
