-- Palatable: small changes to how Palworld plays. Each one goes through the game's own calls; no item is created
-- and no save is edited. This build carries the two Pal fixes, which act on the server.
assert(type(ExecuteInGameThreadWithDelay) == "function" and type(LoopInGameThreadWithDelay) == "function",
    "Palatable needs a UE4SS loader with ExecuteInGameThreadWithDelay and LoopInGameThreadWithDelay")
local script = debug.getinfo(1, "S").source:gsub("^@", "")
local root = assert(script:match("^(.*[/\\])Scripts[/\\]main%.lua$"), "Palatable cannot find its own folder")
local VERSION = "0.1.0-dev"
local LOG, LOG_MAX = root .. "palatable.log", 256 * 1024

-- One line in UE4SS.log and one in palatable.log beside the mod (kept under 256 KB: the older half goes to .1).
local function log(s)
    pcall(print, "[Palatable] " .. tostring(s) .. "\n")
    pcall(function()
        local f = io.open(LOG, "a")
        if not f then return end
        if (f:seek("end") or 0) > LOG_MAX then
            f:close()
            os.remove(LOG .. ".1")
            os.rename(LOG, LOG .. ".1")
            f = io.open(LOG, "a")
            if not f then return end
        end
        f:write(os.date("%Y-%m-%d %H:%M:%S ") .. tostring(s) .. "\n")
        f:close()
    end)
end
local function valid(object) return object ~= nil and object:IsValid() end
local function safe(fn)
    local ok, err = pcall(fn)
    if not ok then log("ERROR " .. tostring(err)) end
end
-- Everything of ours runs on the game thread, guarded: an error is one log line, never a broken callback.
-- Delays are whole milliseconds: this loader refuses a float.
local function later(ms, fn)
    ExecuteInGameThreadWithDelay(math.floor(ms), function() safe(fn) end)
end
local function every(ms, fn)
    return LoopInGameThreadWithDelay(math.floor(ms), function() safe(fn) end)
end

local ok, err = pcall(function()
    local rules = require("pal_rules")
    local config
    local chunk, why = loadfile(root .. "config.lua")
    if chunk then
        local good, value = pcall(chunk)
        if good and type(value) == "table" then config = value
        else log("config.lua could not be read (" .. tostring(value) .. "); the defaults are used") end
    else
        -- a missing file and a file with a mistake in it both end here: say which, the defaults are used
        log("config.lua could not be read (" .. tostring(why) .. "); the defaults are used")
    end
    local settings, refused = rules.settings(config)
    if #refused > 0 then log("config.lua: these values were refused and keep their default: " .. table.concat(refused, ", ")) end
    for _, k in ipairs(refused) do
        if k == "pouches.slots" then log("config.lua: pouches.slots was refused, so the pouch change is OFF (it could not be undone)") end
    end
    local fixes = require("pal_fixes")({ root = root, log = log, valid = valid, later = later, every = every,
        rules = rules, settings = settings })
    -- The optional pouch module may not take the Pal fixes down with it. The reverse stays closed on purpose:
    -- on an install where the Pal fixes do not load, the one-way pouch change does not start either.
    local hasPouches, pouches = pcall(function()
        return require("pouches")({ root = root, log = log, valid = valid, later = later, every = every,
            settings = settings })
    end)
    -- The loops start from the game thread, never from this load thread.
    -- The "loaded" line is the mod's own verdict on its start, written once the start is over.
    later(1000, function()
        local started, why = pcall(fixes.start)
        local pouched, how = false, pouches
        if hasPouches then pouched, how = pcall(pouches.start) end
        local onOff = function(on) return on and "on" or "off" end
        if not started then log("Palatable v" .. VERSION .. " loaded WITH ERRORS: " .. tostring(why))
        elseif not pouched then log("Palatable v" .. VERSION .. " loaded WITH ERRORS: " .. tostring(how))
        elseif why or how then log("Palatable v" .. VERSION .. " loaded: pal fixes (rescue " .. onOff(why and settings.rescue.enabled)
            .. ", bed snap " .. onOff(why and settings.bedSnap.enabled) .. "), pouches "
            .. (how and (settings.pouches.slots .. " slots") or "off"))
        else log("Palatable v" .. VERSION .. " loaded: nothing to do, everything is off in config.lua") end
    end)
end)
if not ok then log("Palatable v" .. VERSION .. " loaded WITH ERRORS: " .. tostring(err)) end
