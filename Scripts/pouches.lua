-- Inventory pouches give a full row: each of the four pouches adds 6 slots to the player's inventory instead of 3.
-- Server only (dedicated, or the host of a solo or co-op game); a player's own game needs nothing.
-- How the game does it (read in the 1.0.5 executable, then run on a copy of a server): the size of a player's
-- inventory is 42 plus, for each kind of pouch among his key items, the value FloatValue1 of that pouch's item
-- object (3.0), counted again each time his key items change. The game only ever makes the inventory bigger.
-- So this mod writes the number on the four item objects, and asks the game to count again, once, for each
-- player whose inventory is smaller than his pouches now give. The game makes the slots, saves them and sends
-- them to the players. ONE WAY: slots that were given stay when the mod is removed; only a backup takes them back.
return function(E)
    local valid, log = E.valid, E.log
    local cfg = E.settings.pouches
    local ASSET = "/Game/Pal/DataAsset/Item/DA_StaticItemDataAsset.DA_StaticItemDataAsset"
    local KISMET = "/Script/Engine.Default__KismetSystemLibrary"
    local IDS = { "AdditionalInventory_001", "AdditionalInventory_002", "AdditionalInventory_003", "AdditionalInventory_004" }
    local POUCH_TYPE, VANILLA, BASE = 66, 3, 42 -- EPalItemTypeB::Essential_AdditionalInventory; slots per pouch; slots without pouch
    local FIND_TRIES = 120 -- one per second
    local F = { written = false, grown = 0 }
    local tries, done, authority = 0, {}, nil

    local function find(path)
        local ok, o = pcall(StaticFindObject, path)
        return ok and valid(o) and o or nil
    end
    -- A map hands out a parameter wrapper: its value is behind :get().
    local function value(v)
        local ok, inner = pcall(function() return v:get() end)
        if ok then return inner end
        return v
    end
    local function live(class)
        local ok, list = pcall(FindAllOf, class)
        if not ok or type(list) ~= "table" then return nil end
        for _, o in ipairs(list) do
            if valid(o) and not o:GetFullName():find("Default__", 1, true) then return o end
        end
        return nil
    end
    -- The player manager is kept between ticks (checked with IsValid) and searched for at most every 30 s: a
    -- FindAllOf costs about 27 ms of the server's game thread on PK's world (measured 2026-11-29).
    local manager, managerAt = nil, nil
    local function playerManager()
        if manager ~= nil and valid(manager) then return manager end
        local t = (E.now or os.time)()
        if managerAt and t - managerAt < 30 then return nil end
        managerAt = t
        manager = live("PalPlayerManager")
        return manager
    end
    local function key(id)
        local g = id.ID
        return string.format("%d:%d:%d:%d", g.A, g.B, g.C, g.D)
    end

    -- The four pouch item objects, or nil and the reason. All four or nothing.
    local function pouches()
        local asset = find(ASSET)
        if not asset then return nil, "the item data is not loaded yet" end
        local map = asset.StaticItemDataMap
        local out = {}
        for _, id in ipairs(IDS) do
            local ok, found = pcall(function() return value(map:Find(FName(id))) end)
            if not ok or not valid(found) then return nil, id .. " is not in the item data", true end
            if found.ID:ToString() ~= id then return nil, id .. " has another name in the item data", true end
            if found.TypeB ~= POUCH_TYPE then return nil, id .. " is not an inventory pouch in this game version", true end
            local v = found.FloatValue1
            if v ~= VANILLA and v ~= cfg.slots then
                return nil, string.format("%s gives %s slots, neither the game's %d nor %d: another mod changed it", id, tostring(v), VANILLA, cfg.slots), true
            end
            out[#out + 1] = found
        end
        return out
    end

    -- Writes the number on the four objects. True when done, false when refused for good, nil to try again.
    local function write()
        local items, why, final = pouches()
        if not items then
            if final then log("Pouches: nothing changed, the game stays as it is: " .. why) return false end
            return nil
        end
        local old = {}
        for i, item in ipairs(items) do
            local before = item.FloatValue1
            old[i] = before
            if before ~= cfg.slots then item.FloatValue1 = cfg.slots + 0.0 end
            if item.FloatValue1 ~= cfg.slots then
                -- All four or nothing: the ones already written get their old value back.
                for j = 1, i do
                    if items[j].FloatValue1 ~= old[j] then items[j].FloatValue1 = old[j] + 0.0 end
                end
                log(string.format("Pouches: %s did not keep the value (%s); the game stays as it is", IDS[i], tostring(item.FloatValue1)))
                return false
            end
        end
        log(string.format("Pouches: each inventory pouch now gives %d slots instead of %d (4 item values written)", cfg.slots, VANILLA))
        return true
    end

    -- One player: his inventory and key item containers, the kinds of pouch he owns.
    local function inventory(account)
        local data = account.InventoryData
        if not valid(data) then return nil end
        local helper = data.InventoryMultiHelper
        if not valid(helper) then return nil end
        local info = data.MyInventoryInfo
        local commonKey, essentialKey = key(info.CommonContainerId), key(info.EssentialContainerId)
        local common, essential
        local containers = helper.Containers
        for i = 1, #containers do
            local c = containers[i]
            if valid(c) then
                local k = key(c.ID)
                if k == commonKey then common = c elseif k == essentialKey then essential = c end
            end
        end
        if not (common and essential) then return nil end
        local owned, seen = 0, {}
        local slots = essential.ItemSlotArray
        for i = 1, #slots do
            local slot = slots[i]
            if valid(slot) and slot.StackCount > 0 then
                local name = slot.ItemId.StaticId:ToString()
                if not seen[name] then
                    for _, id in ipairs(IDS) do
                        if name == id then seen[name] = true; owned = owned + 1 end
                    end
                end
            end
        end
        return data, common, essential, owned
    end

    -- Each player once per server run: when his inventory is smaller than his pouches give, the game counts again.
    local function grow()
        local manager = playerManager()
        if not manager then return end
        local accounts = {}
        manager.PlayerAccountMap:ForEach(function(_, v)
            accounts[#accounts + 1] = value(v)
        end)
        for _, account in ipairs(accounts) do
            if valid(account) then
                local id = key({ ID = account.PlayerUId })
                if not done[id] then
                    local data, common, essential, owned = inventory(account)
                    if data then
                        done[id] = true
                        local before, expected = #common.ItemSlotArray, BASE + cfg.slots * owned
                        if before < expected then
                            -- The game's own handler for "the key items changed": its first act is the count.
                            data:OnUpdateEssentialContainer(essential)
                            local after = #common.ItemSlotArray
                            F.grown = F.grown + 1
                            log(string.format("Pouches: a player with %d pouch%s went from %d to %d inventory slots%s",
                                owned, owned == 1 and "" or "es", before, after,
                                after == expected and "" or string.format(" (expected %d)", expected)))
                        end
                    end
                end
            end
        end
    end

    local function isServer()
        if authority ~= nil then return authority end
        local manager, kismet = playerManager(), find(KISMET)
        if not manager or not kismet then return nil end
        authority = kismet:IsServer(manager) == true
        if not authority then log("Pouches: this is a client of a server; the pouch change belongs on the server and stays idle here") end
        return authority
    end

    function F.tick()
        if F.written == false and tries < 0 then return end
        if not isServer() then return end
        if not F.written then
            tries = tries + 1
            local result = write()
            if result == true then F.written = true
            elseif result == false or tries >= FIND_TRIES then
                if result == nil then log("Pouches: the item data never loaded; the game stays as it is") end
                tries = -1 -- refused for good: nothing more is tried in this run
                return
            else return end
        end
        grow()
    end

    function F.start()
        if not cfg.enabled then return false end
        E.every(1000, F.tick)
        return true
    end

    return F
end
