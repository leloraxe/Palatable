-- The rules of the two Pal fixes, with no game object: when a base Pal counts as trapped, and when a Pal that a bed
-- claims as its sleeper has to be put on that bed. The game side (pal_fixes.lua) reads the game and asks here.
local R = {}

R.defaults = {
    sweepSeconds = 5,         -- how often the bases are looked at
    rescue = {
        enabled = true,
        stuckSeconds = 45,    -- a walking Pal, off the walkable ground, that has not moved for this long is trapped. The game's own
                              -- unstick takes about 20 s (10 s to notice, 10 s to walk back, then a warp)
                              -- and gets the first try
        moveTolerance = 100,  -- cm; less than this between two looks is "has not moved"
        cooldownSeconds = 120, -- the same Pal is not moved again before this
        maxPerWindow = 3,     -- after this many rescues of one Pal inside the window, it is left alone
        windowSeconds = 600,
        restSeconds = 3600,   -- a Pal that used up its moves is left alone this long (not just until the window ends)
        spawnRadius = 250,    -- cm around the Palbox spawn point: a Pal that idles there in the pile is spread out
        remoteDistance = 1500, -- cm; a Pal the game counts as working at a station further than this is sent to it
        buriedSeconds = 10,   -- a Pal under a floor or under the map is moved after this, not stuckSeconds: nothing in the
                              -- game ever frees it (PK, 2026-11-29: snap them like the beds snap their sleepers)
        spreadRadius = 600,   -- cm around the Palbox spawn point where a moved Pal is put down
    },
    bedSnap = {
        enabled = true,
        distance = 150,       -- cm; a sleeper further than this from its bed is not in it
        confirmSweeps = 2,    -- seen this many sweeps in a row before acting (the game gets the first try)
        maxTries = 3,         -- snaps of one sleeper on one bed before giving up
    },
    pouches = {
        enabled = false,      -- off unless asked for: slots that were given stay when the mod is removed
        slots = 6,            -- inventory slots per pouch (the game gives 3); 3 to 6, a whole row at most
    },
}

-- Numbers from the config replace the defaults; anything else in the config is ignored, and a wrong type keeps
-- the default. Returns the settings and the list of keys that were refused.
function R.settings(config)
    local refused = {}
    local function merge(defaults, given, prefix)
        local out = {}
        for k, v in pairs(defaults) do
            local g
            if type(given) == "table" then g = given[k] end
            if type(v) == "table" then
                -- a whole section of the wrong kind (rescue = false) is refused too, and keeps its defaults
                if g ~= nil and type(g) ~= "table" then refused[#refused + 1] = prefix .. k end
                out[k] = merge(v, g, prefix .. k .. ".")
            elseif g == nil then
                out[k] = v
            elseif type(g) == type(v) and (type(g) ~= "number" or (g == g and g >= 0 and g < math.huge)) then
                out[k] = g
            else
                out[k] = v
                refused[#refused + 1] = prefix .. k
            end
        end
        return out
    end
    local s = merge(R.defaults, config, "")
    -- Seconds and counts are whole numbers (a timer delay and a "%d" in a log line refuse a fraction), and the
    -- sweep stays between one second and one hour.
    local function whole(t, k, low, high)
        local v = math.floor(t[k])
        if low and v < low then v = low end
        if high and v > high then v = high end
        t[k] = v
    end
    whole(s, "sweepSeconds", 1, 3600)
    if s.rescue.remoteDistance < 500 then s.rescue.remoteDistance = 500 end
    for _, k in ipairs({ "stuckSeconds", "cooldownSeconds", "maxPerWindow", "windowSeconds", "buriedSeconds", "restSeconds" }) do whole(s.rescue, k, 0, 86400 * 365) end
    if s.rescue.spreadRadius < s.rescue.spawnRadius + 100 then s.rescue.spreadRadius = s.rescue.spawnRadius + 100 end
    whole(s.bedSnap, "confirmSweeps", 1, 1000)
    whole(s.bedSnap, "maxTries", 0, 1000)
    -- A typo here could not be undone (the game never takes a slot back): a refused number of slots, whatever
    -- the reason (outside 3 to 6, not a number), turns the pouch change OFF instead of falling back to 6.
    local badSlots = s.pouches.slots < 3 or s.pouches.slots > 6
    if badSlots then refused[#refused + 1] = "pouches.slots" end
    for _, k in ipairs(refused) do badSlots = badSlots or k == "pouches.slots" end
    if badSlots then
        s.pouches.slots = R.defaults.pouches.slots
        s.pouches.enabled = false
    end
    whole(s.pouches, "slots", 3, 6)
    table.sort(refused)
    return s, refused
end

local function distance(a, b)
    return math.sqrt((a.x - b.x) ^ 2 + (a.y - b.y) ^ 2 + (a.z - b.z) ^ 2)
end

-- A walking action is one in which a Pal is going somewhere: standing still in it means it cannot get there.
local WALKING = { "Approach", "ReturnToDefaultPosition", "SpawningForWorker" }
function R.isWalking(actionName)
    if type(actionName) ~= "string" then return false end
    for _, word in ipairs(WALKING) do
        if actionName:find(word, 1, true) then return true end
    end
    return false
end

-- maxGap: the longest time between two looks at a Pal that still counts as watching it. Past it (the server
-- stalled, or the clock was set) the stillness clock starts again, so a jump of the clock never makes a rescue.
function R.newTracker(maxGap)
    return { pals = {}, maxGap = maxGap }
end

-- One look at one Pal. obs = { x, y, z, walking, onNavmesh, atSpawn, idle, working, misplaced }. Three cases, all
-- "has not moved":
--  * trapped: it is going somewhere and stands off the walkable ground (under a floor, under the ground). A Pal
--    that stands still on walkable ground is waiting its turn at a work place, and is left alone;
--  * piled: it stands inside the column of the Palbox spawn point, where every Pal of the base appears at once,
--    and does nothing a player can see (no work, sleep, meal or fight), and its AI is not at work either;
--  * misplaced: it is inside that column and does not stand on the ground (in the air, or under the floor),
--    whatever it is doing: a Pal whose work place is at the Palbox starts working where it appeared;
--  * stranded: anywhere in the base, it is off the walkable ground (IsOnNavMesh false) while not walking, and is
--    not asleep, dead, carried or in the spa, and the floor is ABOVE its feet (under a floor) or nowhere near
--    (under the map). A Pal that stands ON something (a pile of dropped logs, a fence) is left alone: set down,
--    it climbs straight back (seen on PK's server, 2026-11-28 17:49 to 17:59);
--  * remote: the game counts it as working at its station (assignment Working/Working) while it stands far from
--    that station: it was working from under the Palbox floor, 35 m from its furnace (PK, 2026-11-28).
-- Returns "rescue" when the Pal has to be moved away now (trapped, piled), "ground" when it only has to be set
-- on the ground where it is (misplaced), "gave-up" the one time its moves run out, else nil.
function R.observe(tracker, cfg, now, key, obs)
    local p = tracker.pals[key]
    if not p then
        p = { rescues = {} }
        tracker.pals[key] = p
    end
    local gap = p.seen and now - p.seen
    p.seen = now
    if gap and tracker.maxGap and (gap < 0 or gap > tracker.maxGap) then p.anchor, p.since = nil, nil end
    -- trapped: walking, off the walkable ground, and BELOW it (under a floor, under the map). A big Pal that walks
    -- over a pile of logs or a fence is off the navmesh too, ABOVE it: moved, it walks straight back (PK's server,
    -- 2026-11-29: 465 moves of three Mammorests, a Grizzbolt and an Elphidran in one night). obs.below = nil when
    -- it could not be told (no navigation system): then the old rule holds.
    local trapped = obs.walking and obs.onNavmesh == false and obs.below ~= false
    local piled = obs.atSpawn == true and obs.idle == true and obs.working ~= true
    local misplaced = obs.atSpawn == true and obs.misplaced == true
    local stranded = obs.stranded == true
    local remote = obs.remote == true
    if not (trapped or piled or misplaced or stranded or remote) then
        p.anchor, p.since = nil, nil
        return nil
    end
    if not p.anchor or distance(obs, p.anchor) > cfg.moveTolerance then
        p.anchor, p.since = { x = obs.x, y = obs.y, z = obs.z }, now
        return nil
    end
    if p.restUntil and now < p.restUntil then return nil end
    local need = obs.buried and math.min(cfg.buriedSeconds or cfg.stuckSeconds, cfg.stuckSeconds) or cfg.stuckSeconds
    if now - p.since < need then return nil end
    if p.lastRescue and now - p.lastRescue < cfg.cooldownSeconds then return nil end
    local kept = {}
    for _, t in ipairs(p.rescues) do
        if now - t < cfg.windowSeconds then kept[#kept + 1] = t end
    end
    p.rescues = kept
    if #kept >= cfg.maxPerWindow then
        p.restUntil = now + (cfg.restSeconds or cfg.windowSeconds)
        p.rescues, p.anchor, p.since = {}, nil, nil
        return "gave-up"
    end
    kept[#kept + 1] = now
    p.lastRescue = now
    p.anchor, p.since = nil, nil
    if remote then return "station" end
    return (trapped or piled) and "rescue" or "ground"
end

-- The action types (EPalActionType) in which a Pal does nothing a player can see: None, and the placeholder the
-- game shows while a Pal walks or waits (WaitLoadingAction).
function R.isIdle(actionType)
    return actionType == 0 or actionType == 54
end

-- A Pal whose AI is at a work place ("...Worker_Working"), even between two gestures of the work.
function R.isWorking(actionName)
    return type(actionName) == "string" and actionName:find("Working", 1, true) ~= nil
end

-- Sleep and death (EPalActionType 1 and 3): never moved by the misplaced rule; the bed fix has the sleepers.
function R.isDown(actionType)
    return actionType == 1 or actionType == 3
end

-- Action types (EPalActionType) in which a Pal may rightly be off the walkable ground and still: asleep, dead,
-- in the spa, lifted, carried, thrown (39 IdleInSpa, 45 Liftup, 46 BeLiftup, 47 Throw, 48 BeThrown).
local AWAY = { [1] = true, [3] = true, [39] = true, [45] = true, [46] = true, [47] = true, [48] = true }
function R.mayFloat(actionType)
    return actionType == nil or AWAY[actionType] == true
end

-- Pals that were not looked at in this sweep are forgotten (despawned, boxed, dead).
function R.forget(tracker, now)
    for key, p in pairs(tracker.pals) do
        if p.seen ~= now then tracker.pals[key] = nil end
    end
end

function R.newBeds()
    return { beds = {} }
end

-- One look at one bed. obs = nil for a free bed, else { sleeper = key, sleeping = bool, far = cm or nil }, where
-- far is the distance when the sleeper is not on the bed. Returns "snap", "gave-up" (once), or nil.
function R.bed(state, cfg, bedKey, obs)
    local b = state.beds[bedKey]
    if not obs or not obs.sleeping or not obs.far then
        state.beds[bedKey] = nil
        return nil
    end
    if not b or b.sleeper ~= obs.sleeper then
        b = { sleeper = obs.sleeper, count = 0, tries = 0 }
        state.beds[bedKey] = b
    end
    b.count = b.count + 1
    if b.count < cfg.confirmSweeps then return nil end
    if b.tries >= cfg.maxTries then
        if b.gaveUp then return nil end
        b.gaveUp = true
        return "gave-up"
    end
    b.tries = b.tries + 1
    b.count = 0
    return "snap"
end

-- How far a sleeper is from where its bed puts it; nil when it is on the bed. spot = the bed's Pal location,
-- pal = the Pal's location, halfHeight = the Pal's capsule half height (the game lays the Pal that much above).
function R.farFromBed(cfg, spot, pal, halfHeight)
    local flat = math.sqrt((pal.x - spot.x) ^ 2 + (pal.y - spot.y) ^ 2)
    local up = math.abs(pal.z - (spot.z + (halfHeight or 0)))
    if flat <= cfg.distance and up <= cfg.distance then return nil end
    return math.sqrt(flat ^ 2 + up ^ 2)
end

return R
