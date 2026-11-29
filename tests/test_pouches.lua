-- The pouch change through the real pouches.lua and pal_rules.lua, on a fake engine that does what a copy of the
-- 1.0.5 server showed (2026-11-28): the item map hands out a wrapper whose value is behind :get() and raises on an
-- unknown key; the game's own handler grows the inventory to 42 + value x kinds of pouch owned, and never shrinks it.
-- Run: lua tests/test_pouches.lua ./
local root = arg[1] or "./"
package.path = root .. "Scripts/?.lua;" .. package.path
local R = require("pal_rules")
local checks = 0
local function check(cond, what) checks = checks + 1; if not cond then error("FAILED: " .. what, 2) end end
local function eq(a, b, what) check(a == b, what .. " (got " .. tostring(a) .. ", wanted " .. tostring(b) .. ")") end

local function object(name, members, writable)
    local state = { alive = true }
    local proxy = {}
    setmetatable(proxy, {
        __index = function(_, k)
            if k == "IsValid" then return function(self) assert(self == proxy, "IsValid called with a dot"); return state.alive end end
            assert(state.alive, "a dead object was used: " .. name .. "." .. tostring(k))
            if k == "GetFullName" then return function(self) assert(self == proxy); return name end end
            local v = members[k]
            assert(v ~= nil, "unknown member " .. name .. "." .. tostring(k))
            if type(v) == "function" then
                return function(self, ...) assert(self == proxy, k .. " called with a dot"); return v(...) end
            end
            return v
        end,
        __newindex = function(_, k, v)
            assert(writable and writable[k], "the mod may not write " .. name .. "." .. tostring(k))
            writable[k](v)
        end,
        __state = state,
    })
    return proxy
end
local function kill(o) getmetatable(o).__state.alive = false end
local NULL = object("null", {}); kill(NULL)
local function param(v) return { get = function(self) assert(type(self) == "table"); return v end } end
local function guid(n) return { A = n, B = -n, C = 7, D = 0x7FFFFFFF } end
_G.FName = function(s) return { fname = s, ToString = function() return s end } end

local IDS = { "AdditionalInventory_001", "AdditionalInventory_002", "AdditionalInventory_003", "AdditionalInventory_004" }
local W

local function newItem(id, typeB, value)
    local item = { id = id, typeB = typeB, value = value, writes = 0 }
    item.object = object("item " .. id, setmetatable({}, { __index = function(_, k)
        if k == "ID" then return { ToString = function() return item.id end } end
        if k == "TypeB" then return item.typeB end
        if k == "FloatValue1" then return item.value end
    end }), { FloatValue1 = function(v)
        assert(math.type(v) == "float", "a float property is written with a float")
        item.writes = item.writes + 1
        if not W.writesIgnored and W.writeFailsOn ~= item.id then item.value = v end
    end })
    return item
end

local function newPlayer(n, slots, owned)
    local p = { n = n, slots = slots, recounts = 0 }
    local function slotArray(count, items)
        local arr = {}
        for i = 1, count do
            local item = items and items[i]
            arr[i] = object("slot", { StackCount = item and 1 or 0, ItemId = { StaticId = { ToString = function() assert(item, "the name of an empty slot was read"); return item end } } })
        end
        return arr
    end
    local essentialItems = { "Lantern" }
    for _, id in ipairs(owned) do essentialItems[#essentialItems + 1] = id end
    p.essential = object("essential" .. n, { ID = { ID = guid(1000 + n) }, ItemSlotArray = slotArray(230, essentialItems) })
    p.common = object("common" .. n, setmetatable({}, { __index = function(_, k)
        if k == "ID" then return { ID = guid(2000 + n) } end
        if k == "ItemSlotArray" then return slotArray(p.slots) end
    end }))
    p.other = object("weapons" .. n, { ID = { ID = guid(3000 + n) }, ItemSlotArray = slotArray(6) })
    p.data = object("inventoryData" .. n, {
        MyInventoryInfo = { CommonContainerId = { ID = guid(2000 + n) }, EssentialContainerId = { ID = guid(1000 + n) } },
        InventoryMultiHelper = object("helper" .. n, { Containers = { p.other, NULL, p.common, p.essential } }),
        OnUpdateEssentialContainer = function(container)
            assert(container == p.essential, "the game's handler gets the key item container")
            p.recounts = p.recounts + 1
            if W.recountBroken then return end
            local kinds = 0
            for _, id in ipairs(owned) do if W.items[id] then kinds = kinds + 1 end end
            local size = 42 + math.floor(W.items[IDS[1]].value) * kinds
            if size > p.slots then p.slots = size end -- the game never shrinks
        end,
    })
    p.account = object("account" .. n, { PlayerUId = guid(n), InventoryData = p.noData and NULL or p.data })
    return p
end

local function newWorld(opts)
    W = { server = true, logs = {}, loops = {}, players = {}, items = {}, assetLoaded = true }
    for _, id in ipairs(IDS) do W.items[id] = newItem(id, 66, 3.0) end
    for k, v in pairs(opts or {}) do W[k] = v end
    local map = { Find = function(self, key)
        assert(type(self) == "table" and type(key) == "table" and key.fname, "Find takes an FName, with a colon")
        local item = W.items[key.fname]
        if not item then error("Map key not found.") end
        return param(item.object)
    end }
    local asset = object("DA_StaticItemDataAsset", { StaticItemDataMap = map })
    local manager = object("PalPlayerManager /Game/Pal/Maps/MainWorld.PalPlayerManager_1", {
        PlayerAccountMap = { ForEach = function(self, fn)
            for _, p in ipairs(W.players) do
                local r = fn(param(guid(p.n)), param(p.account))
                assert(r == nil, "a ForEach callback returns nothing")
            end
        end },
    })
    local default = object("PalPlayerManager /Script/Pal.Default__PalPlayerManager", {})
    local kismet = object("Default__KismetSystemLibrary", { IsServer = function(ctx) assert(ctx == manager); return W.server end })
    W.finds = 0
    _G.FindAllOf = function(class)
        assert(class == "PalPlayerManager", "unexpected FindAllOf " .. tostring(class))
        W.finds = W.finds + 1
        if W.noManager then return nil end
        return { default, manager }
    end
    _G.StaticFindObject = function(path)
        if path == "/Game/Pal/DataAsset/Item/DA_StaticItemDataAsset.DA_StaticItemDataAsset" then return W.assetLoaded and asset or NULL end
        if path == "/Script/Engine.Default__KismetSystemLibrary" then return kismet end
        error("unexpected StaticFindObject " .. tostring(path))
    end
    local config = W.config or { pouches = { enabled = true } }
    W.F = dofile(root .. "Scripts/pouches.lua")({
        settings = R.settings(config),
        valid = function(o) return o ~= nil and o:IsValid() end,
        log = function(s) W.logs[#W.logs + 1] = s end,
        every = function(ms, fn) W.loops[#W.loops + 1] = { ms = ms, fn = fn } end,
    })
    return W.F
end
local function ticks(n) for _ = 1, n do W.F.tick() end end
local function logged(pattern)
    local n = 0
    for _, l in ipairs(W.logs) do if l:find(pattern) then n = n + 1 end end
    return n
end

-- settings: off by default, 3 to 6 only
do
    local s, refused = R.settings(nil)
    eq(s.pouches.enabled, false, "off unless asked for"); eq(s.pouches.slots, 6, "six by default")
    for _, bad in ipairs({ 60, 7, 2, 0, -1 }) do
        s, refused = R.settings({ pouches = { enabled = true, slots = bad } })
        eq(s.pouches.slots, 6, "slots = " .. bad .. " is refused"); check(table.concat(refused, ","):find("pouches.slots", 1, true), "and named")
        eq(s.pouches.enabled, false, "and the change is OFF: a refused number never falls back to six slots")
    end
    for _, bad in ipairs({ "4", 0 / 0, true }) do
        s, refused = R.settings({ pouches = { enabled = true, slots = bad } })
        eq(s.pouches.enabled, false, "slots = " .. tostring(bad) .. " (not a usable number) turns it off"); check(table.concat(refused, ","):find("pouches.slots", 1, true), "and is named")
    end
    s = R.settings({ pouches = { enabled = true, slots = 6 } }); eq(s.pouches.enabled, true, "a good value leaves it on")
    s = R.settings({ pouches = { enabled = true } }); eq(s.pouches.enabled, true, "no value given: on, with the default six")
    s = R.settings({ pouches = { slots = 4.9 } }); eq(s.pouches.slots, 4, "a fraction is cut"); eq(math.type(s.pouches.slots), "integer", "to a whole number")
    s = R.settings({ pouches = { slots = 3 } }); eq(s.pouches.slots, 3, "3 is allowed")
end

-- 1. The usual case: a player with four pouches at 54 slots goes to 66; one without a pouch is left at 42.
do
    local F = newWorld()
    local owner = newPlayer(1, 54, IDS)
    local two = newPlayer(2, 48, { IDS[1], IDS[3] })
    local none = newPlayer(3, 42, {})
    W.players = { owner, two, none }
    check(F.start(), "starts when turned on"); eq(#W.loops, 1, "one loop"); eq(W.loops[1].ms, 1000, "every second")
    ticks(1)
    for _, id in ipairs(IDS) do eq(W.items[id].value, 6.0, id .. " now gives 6"); eq(W.items[id].writes, 1, "written once") end
    eq(logged("^Pouches: each inventory pouch now gives 6 slots instead of 3 %(4 item values written%)$"), 1, "the write is logged")
    eq(owner.slots, 66, "four pouches: 42 + 24"); eq(two.slots, 54, "two pouches: 42 + 12"); eq(none.slots, 42, "no pouch: untouched")
    eq(owner.recounts, 1, "the game counted once for him"); eq(none.recounts, 0, "and not at all for a player without pouch")
    eq(logged("^Pouches: a player with 4 pouches went from 54 to 66 inventory slots$"), 1, "the growth is logged, without his name")
    eq(logged("^Pouches: a player with 2 pouches went from 48 to 54 inventory slots$"), 1, "for each")
    ticks(30)
    eq(owner.recounts, 1, "never again in this run"); eq(W.items[IDS[1]].writes, 1, "nor the write"); eq(#W.logs, 3, "nothing more is said")
    local late = newPlayer(4, 45, { IDS[2] })
    W.players[#W.players + 1] = late
    ticks(1)
    eq(late.slots, 48, "a player whose account appears later is served then"); eq(F.grown, 3, "three counted")
end

-- 2. Already at 6 (the server restarted with the mod): nothing is written again, nobody is recounted needlessly.
do
    newWorld()
    for _, id in ipairs(IDS) do W.items[id].value = 6.0 end
    local owner = newPlayer(1, 66, IDS)
    W.players = { owner }
    ticks(3)
    eq(W.items[IDS[1]].writes, 0, "a value already right is not written"); eq(owner.recounts, 0, "an inventory already right is not recounted")
    eq(logged("now gives 6 slots"), 1, "the state is still said once")
end

-- 3. All four or nothing: a missing pouch, another type, a value another mod changed. The game stays as it is.
do
    for name, breakIt in pairs({
        missing = function() W.items[IDS[3]] = nil end,
        type = function() W.items[IDS[2]].typeB = 12 end,
        value = function() W.items[IDS[4]].value = 9.0 end,
        name = function() W.items[IDS[1]].id = "Something_Else" end,
    }) do
        newWorld(); breakIt()
        local owner = newPlayer(1, 54, IDS); W.players = { owner }
        ticks(5)
        local writes = 0
        for _, id in ipairs(IDS) do if W.items[id] then writes = writes + W.items[id].writes end end
        eq(writes, 0, name .. ": nothing is written"); eq(owner.recounts, 0, name .. ": nobody is recounted")
        eq(logged("^Pouches: nothing changed, the game stays as it is: "), 1, name .. ": said once, with the reason")
    end
    newWorld({ writesIgnored = true })
    local owner = newPlayer(1, 54, IDS); W.players = { owner }
    ticks(5)
    eq(owner.recounts, 0, "a write that does not hold: nobody is recounted"); eq(logged("did not keep the value"), 1, "said once")
    -- the third write does not hold: the first two get their 3 back
    newWorld({ writeFailsOn = IDS[3] })
    owner = newPlayer(1, 54, IDS); W.players = { owner }
    ticks(5)
    eq(W.items[IDS[1]].value, 3.0, "the first pouch is back at 3"); eq(W.items[IDS[2]].value, 3.0, "the second too"); eq(W.items[IDS[4]].writes, 0, "the fourth was never written")
    eq(owner.recounts, 0, "nobody is recounted"); eq(logged("AdditionalInventory_003 did not keep the value"), 1, "said once, with the pouch")
end

-- 4. The item data loads late: tried again each second, then done. Never loaded: given up after two minutes, said once.
do
    newWorld({ assetLoaded = false })
    local owner = newPlayer(1, 54, IDS); W.players = { owner }
    ticks(10); eq(#W.logs, 0, "waiting, nothing said"); eq(owner.slots, 54, "nothing done")
    W.assetLoaded = true; ticks(1)
    eq(owner.slots, 66, "done as soon as the data is there")
    newWorld({ assetLoaded = false })
    ticks(200)
    eq(logged("the item data never loaded"), 1, "given up, said once")
    W.assetLoaded = true; ticks(5)
    eq(W.items[IDS[1]].writes, 0, "and nothing is tried after giving up")
end

-- 5. On a client of a server: idle, said once. Before the game is ready: nothing.
do
    newWorld({ server = false })
    local owner = newPlayer(1, 54, IDS); W.players = { owner }
    ticks(5)
    eq(W.items[IDS[1]].writes, 0, "no write on a client"); eq(owner.recounts, 0, "no recount"); eq(logged("this is a client"), 1, "said once")
    newWorld({ noManager = true })
    ticks(5); eq(#W.logs, 0, "no player manager yet: nothing"); eq(W.items[IDS[1]].writes, 0, "no write")
end

-- 6. Off in config.lua: no loop at all. A player whose data is not there yet is tried again later.
do
    local F = newWorld({ config = { pouches = { enabled = false } } })
    check(not F.start(), "off: not started"); eq(#W.loops, 0, "no loop")
    newWorld()
    local notReady = newPlayer(1, 54, IDS)
    notReady.noData = true
    notReady.account = object("account1", { PlayerUId = guid(1), InventoryData = NULL })
    W.players = { notReady }
    ticks(3); eq(notReady.recounts, 0, "no inventory yet: waiting")
    notReady.account = object("account1", { PlayerUId = guid(1), InventoryData = notReady.data })
    ticks(1); eq(notReady.slots, 66, "served once his inventory exists")
end

-- 7. The game's handler does not grow the inventory (another game version): said with the expected size, once.
do
    newWorld({ recountBroken = true })
    local owner = newPlayer(1, 54, IDS); W.players = { owner }
    ticks(10)
    eq(owner.recounts, 1, "asked once"); eq(logged("went from 54 to 54 inventory slots %(expected 66%)"), 1, "the miss is visible in the log")
end

-- 9. The same pouch in two key item slots counts once, as the game counts it.
do
    newWorld()
    local twice = newPlayer(1, 48, { IDS[1], IDS[1] }); W.players = { twice }
    ticks(3)
    eq(twice.recounts, 0, "one kind of pouch gives 48: already right, no recount"); eq(twice.slots, 48, "unchanged")
end

-- 10. The cost on the server: the player manager is found once and kept, not searched every second.
do
    newWorld()
    local owner = newPlayer(1, 54, IDS); W.players = { owner }
    ticks(120)
    eq(W.finds, 1, "one search in two minutes, not 120")
    eq(owner.slots, 66, "and the work is done")
end

-- 8. slots = 4
do
    newWorld({ config = { pouches = { enabled = true, slots = 4 } } })
    local owner = newPlayer(1, 54, IDS); W.players = { owner }
    ticks(1)
    eq(W.items[IDS[1]].value, 4.0, "4 is written"); eq(owner.slots, 58, "42 + 16")
end

print("test_pouches: " .. checks .. " checks passed")
