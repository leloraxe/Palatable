-- Behavioural harness: the two Pal fixes through the real pal_fixes.lua, pal_rules.lua and main.lua, on a fake
-- engine that does what the 1.0.5 server copy showed (2026-11-28): a Pal moved with K2_SetActorLocation lands
-- where it is put, and FixSleepingLocation_ToAll lays a Pal on the transform, its capsule half height above.
-- Run: lua tests/test_pal_fixes.lua ./
local root = arg[1] or "./"
package.path = root .. "Scripts/?.lua;" .. package.path
local R = require("pal_rules")
local checks = 0
local function check(cond, what) checks = checks + 1; if not cond then error("FAILED: " .. what, 2) end end
local function eq(a, b, what) check(a == b, what .. " (got " .. tostring(a) .. ", wanted " .. tostring(b) .. ")") end

-- Any use of a dead object other than IsValid is the crash that pcall does not catch in the game. A method called
-- with a dot instead of a colon loses its first argument on this loader: the fakes refuse it.
local function object(name, members)
    local state = { alive = true }
    local proxy = {}
    setmetatable(proxy, {
        __index = function(_, k)
            if k == "IsValid" then return function(self) assert(self == proxy, "IsValid called with a dot"); return state.alive end end
            assert(state.alive, "a dead object was used: " .. name .. "." .. tostring(k))
            if k == "GetFullName" then return function(self) assert(self == proxy, "GetFullName called with a dot"); return name end end
            local v = members[k]
            assert(v ~= nil, "unknown member " .. name .. "." .. tostring(k))
            if type(v) == "function" then
                return function(self, ...)
                    assert(self == proxy, k .. " called with a dot")
                    return v(...)
                end
            end
            return v
        end,
        __newindex = function(_, k) error("the mod may not write " .. name .. "." .. tostring(k), 2) end,
        __state = state, __members = members,
    })
    return proxy
end
local function kill(o) getmetatable(o).__state.alive = false end
local function members(o) return getmetatable(o).__members end
local NULL = object("null", {}); kill(NULL) -- what an empty object property reads as

local W -- the fake world
local function vec(x, y, z) return { X = x, Y = y, Z = z } end

local function newPal(kind, n, at, action, actionType)
    -- A Pal walking into a trap stands off the walkable ground; any other Pal stands on it unless a test says so.
    local walkingInto = type(action) == "string" and action:find("Approach", 1, true) ~= nil
    local pal = { kind = kind, at = at, action = action, actionType = actionType or 54, half = 30, moves = {}, snaps = {}, onNav = not walkingInto, navAsked = 0 }
    local aiAction = function()
        if not pal.action then return NULL end
        return object(pal.action .. " /Engine/Transient." .. pal.action .. "_1", {})
    end
    pal.controller = object("controller", {
        GetAIActionComponent = function() return object("aiActions", { GetCurrentAction_BP = aiAction }) end,
        IsOnNavMesh = function() pal.navAsked = pal.navAsked + 1; return pal.onNav end,
    })
    pal.actor = object("BP_" .. kind .. "_C /Game/Pal/Maps/MainWorld.PersistentLevel.BP_" .. kind .. "_C_" .. n, {
        K2_GetActorLocation = function() return vec(pal.at.X, pal.at.Y, pal.at.Z) end,
        GetController = function() return pal.noController and NULL or pal.controller end,
        K2_SetActorLocation = function(to, sweep, hit, teleport)
            assert(sweep == false and type(hit) == "table" and teleport == true, "a rescue is a teleport without sweep")
            pal.moves[#pal.moves + 1] = to
            if W.refuseMoves then return false end
            pal.at = vec(to.X, to.Y, to.Z)
            pal.onNav = true -- it now stands on the ground at the Palbox
            return true
        end,
        CapsuleComponent = object("capsule", { GetScaledCapsuleHalfHeight = function() return pal.half end }),
        ActionComponent = object("actions", { GetCurrentActionType = function(queue) assert(queue == false); return pal.actionType end }),
        FixSleepingLocation_ToAll = function(t)
            assert(t.Scale3D.X == 1.0 and type(t.Rotation.W) == "number", "a whole transform")
            pal.snaps[#pal.snaps + 1] = t
            if not W.ignoreSnaps then pal.at = vec(t.Translation.X, t.Translation.Y, t.Translation.Z + pal.half) end
        end,
    })
    pal.handle = object("handle" .. n, { TryGetIndividualActor = function() return pal.gone and NULL or pal.actor end })
    return pal
end

local function newBase(n, spawn, pals, state)
    local base = { pals = pals, state = state or 2 }
    local slots = {}
    for i, p in ipairs(pals) do slots[i] = object("slot" .. i, { Handle = p.handle }) end
    slots[#slots + 1] = object("emptySlot", { Handle = NULL })
    base.director = object("director" .. n, {
        State = base.state,
        SpawnTransform = { Translation = spawn },
        CharacterContainer = object("container" .. n, { SlotArray = slots }),
    })
    base.model = object("PalBaseCampModel /Game/Pal/Maps/MainWorld.PalBaseCampModel_" .. n, { WorkerDirector = base.director })
    return base
end

local SPOT_CLASS = object("Class /Script/Pal.PalMapObjectMedicalPalBedPalLocationComponent", {})
local function newBed(n, spot, sleeper, yawQuat)
    local bed = { spot = spot, sleeper = sleeper }
    local comp = object("spot" .. n, {
        K2_GetComponentLocation = function() return vec(spot.X, spot.Y, spot.Z) end,
        K2_GetComponentToWorld = function()
            return { Rotation = yawQuat or { X = 0, Y = 0, Z = 0.24, W = 0.97 }, Translation = vec(spot.X, spot.Y, spot.Z), Scale3D = vec(1.2, 1.2, 1.2) }
        end,
    })
    bed.actor = object("bedActor" .. n, {
        GetComponentByClass = function(cls) assert(cls == SPOT_CLASS, "the bed's Pal location class"); return bed.noSpot and NULL or comp end,
    })
    bed.model = object("BP_MapObjectMedicalPalBedModel_C /Game/Pal/Maps/MainWorld.Bed_" .. n, {
        GetSleepingHandle = function() return bed.sleeper and bed.sleeper.handle or NULL end,
        GetActor = function() return bed.actor end,
    })
    return bed
end

local function newWorld(opts)
    W = { server = true, bases = {}, beds = {}, logs = {}, loops = {}, time = 1000, ground = nil, reach = nil, calls = { find = 0 } }
    W.reach = 400 -- where the game's "random reachable point" lands, cm from the ground under the spawn point
    W.spawn = { X = -165481, Y = 373886, Z = 2989 }
    for k, v in pairs(opts or {}) do W[k] = v end
    -- The timings of these tests: 20 s still, 60 s between two rescues of one Pal (the defaults are longer).
    W.config = W.config or {}
    W.config.rescue = W.config.rescue or {}
    W.config.rescue.stuckSeconds = W.config.rescue.stuckSeconds or 20
    W.config.rescue.cooldownSeconds = W.config.rescue.cooldownSeconds or 60
    -- the older tests keep one wait for every case; test 16 checks the shorter wait of a buried Pal
    W.config.rescue.buriedSeconds = W.config.rescue.buriedSeconds or W.config.rescue.stuckSeconds
    local nav = object("Default__NavigationSystemV1", {
        -- The walkable ground of the fake world: one floor at height W.ground, everywhere, or only within
        -- W.platform cm of the spawn point when that is set. A projection finds it when it is inside the box.
        K2_ProjectPointToNavigation = function(ctx, pt, out, data, filter, extent)
            assert(type(ctx) == "table" and data == nil and filter == nil, "projection arguments")
            assert(math.type(extent.X) == "float" and math.type(extent.Z) == "float", "the box is made of floats")
            if not W.ground then return false end
            -- the nearest of the floors (the base's ground, and a cave under it when the test has one)
            local best
            for _, z in ipairs({ W.ground, W.cave }) do
                local onPlatform = not W.platform or z ~= W.ground
                    or math.sqrt((pt.X - W.spawn.X) ^ 2 + (pt.Y - W.spawn.Y) ^ 2) <= W.platform + extent.X
                if onPlatform and math.abs(pt.Z - z) <= extent.Z and (not best or math.abs(pt.Z - z) < math.abs(pt.Z - best)) then best = z end
            end
            if not best then return false end
            out.X, out.Y, out.Z = pt.X, pt.Y, best
            return true
        end,
        K2_GetRandomReachablePointInRadius = function(ctx, origin, out, radius, data, filter)
            assert(math.type(radius) == "float", "the radius is a float parameter")
            W.calls.reach = (W.calls.reach or 0) + 1
            local step = W.reach
            if type(step) == "table" then step = step[math.min(W.calls.reach, #step)] end
            if not step then return false end
            out.X, out.Y, out.Z = origin.X + step, origin.Y, origin.Z
            return true
        end,
    })
    local kismet = object("Default__KismetSystemLibrary", { IsServer = function(ctx) assert(type(ctx) == "table"); return W.server end })
    local default = object("PalBaseCampModel /Script/Pal.Default__PalBaseCampModel", {})
    _G.FindAllOf = function(class)
        W.calls.find = W.calls.find + 1
        if class == "PalBaseCampModel" then
            local out = { default }
            for _, b in ipairs(W.bases) do out[#out + 1] = b.model end
            return #out > 1 and out or (W.noBases and nil or out)
        elseif class == "PalWorkAssign" then
            return W.assigns
        elseif class == "PalMapObjectMedicalPalBedModel" then
            local out = {}
            for _, b in ipairs(W.beds) do out[#out + 1] = b.model end
            return #out > 0 and out or nil
        end
        error("unexpected FindAllOf " .. tostring(class))
    end
    _G.StaticFindObject = function(path)
        if path == "/Script/NavigationSystem.Default__NavigationSystemV1" then return W.noNav and NULL or nav end
        if path == "/Script/Engine.Default__KismetSystemLibrary" then return kismet end
        if path == "/Script/Pal.PalMapObjectMedicalPalBedPalLocationComponent" then return SPOT_CLASS end
        error("unexpected StaticFindObject " .. tostring(path))
    end
    local F = dofile(root .. "Scripts/pal_fixes.lua")({
        rules = R, settings = R.settings(W.config),
        valid = function(o) return o ~= nil and o:IsValid() end,
        log = function(s) W.logs[#W.logs + 1] = s end,
        every = function(ms, fn) W.loops[#W.loops + 1] = { ms = ms, fn = fn } end,
        now = function() return W.time end,
    })
    W.F = F
    return F
end
-- Sweeps every 5 s for the given number of seconds.
local function run(seconds)
    for _ = 1, seconds // 5 do
        W.time = W.time + 5
        W.F.sweep()
    end
end
local function logged(pattern)
    local n = 0
    for _, l in ipairs(W.logs) do if l:find(pattern) then n = n + 1 end end
    return n
end

local SPAWN = vec(-165481, 373886, 2989)
local APPROACH, WORKING, SLEEPING = "BP_AIAction_BaseCampWorker_Approach_C", "BP_AIAction_Worker_Working_C", "BP_AIActionBaseCamp_Sleep_C"

-- 1. A Pal trapped under the floor at a restart: walking, not moving. Put on the ground at the Palbox after 20 s.
do
    local trapped = newPal("FlowerDinosaur", 1, vec(-165510, 373718, 2532), APPROACH)
    local worker = newPal("SoldierBee", 2, vec(-164247, 376921, 3626), WORKING)
    local walker = newPal("OctopusGirl", 3, vec(-165000, 373000, 2676), APPROACH)
    local queued = newPal("LeafPrincess", 4, vec(-163859, 371966, 2450), APPROACH); queued.onNav = true
    newWorld({ ground = 2660 })
    W.bases[1] = newBase(1, SPAWN, { trapped, worker, walker, queued })
    for step = 1, 4 do
        W.time = W.time + 5; walker.at.X = walker.at.X + 300; W.F.sweep()
        eq(#trapped.moves, 0, "not moved before 20 s (sweep " .. step .. ")")
    end
    W.time = W.time + 5; walker.at.X = walker.at.X + 300; W.F.sweep()
    eq(#trapped.moves, 1, "moved at 20 s")
    local to = trapped.moves[1]
    eq(to.X, SPAWN.X + 400, "beside the spawn point, on a reachable spot outside its column"); eq(to.Y, SPAWN.Y, "same Y")
    eq(to.Z, 2660 + 30, "standing on the walkable ground: half a capsule above it, no more")
    eq(#worker.moves, 0, "a Pal standing at its work is never moved"); eq(#walker.moves, 0, "a Pal that walks is never moved")
    eq(#queued.moves, 0, "a Pal that waits its turn on walkable ground is never moved")
    eq(logged("^Rescue: FlowerDinosaur stood still for 20 s off the walkable ground while walking %(BP_AIAction_BaseCampWorker_Approach_C%) at %(%-165510, 373718, 2532%); moved to the ground at the Palbox"), 1, "the rescue is logged with the Pal, the place and the action")
    eq(logged("this is the server"), 1, "the server line"); eq(logged("first sweep done %(rescue on, bed snap on, every 5 s%)"), 1, "the first sweep line")
    walker.action, walker.onNav = WORKING, true -- it reached its work, on the ground
    run(300)
    eq(#trapped.moves, 1, "once on walkable ground it is left alone, walking or not"); eq(#queued.moves, 0, "the queue too"); eq(W.F.rescued, 1, "one rescue counted")
end

-- 2. On a client of a server the fixes stay idle: nothing is read after the first look, nothing moves.
do
    local trapped = newPal("FlowerDinosaur", 1, vec(0, 0, 0), APPROACH)
    local sleeper = newPal("CowPal", 2, vec(5000, 0, 0), SLEEPING, 1)
    local F = newWorld({ server = false, ground = 100 })
    W.bases[1] = newBase(1, SPAWN, { trapped, sleeper }); W.beds[1] = newBed(1, vec(0, 0, 100), sleeper)
    check(F.start(), "the loop starts"); eq(#W.loops, 1, "one loop"); eq(W.loops[1].ms, 5000, "every 5 s")
    check(math.type(W.loops[1].ms) == "integer", "the delay is an integer")
    for _ = 1, 20 do W.time = W.time + 5; W.loops[1].fn() end
    eq(#trapped.moves, 0, "no rescue on a client"); eq(#sleeper.snaps, 0, "no snap on a client")
    eq(logged("this is a client"), 1, "said once"); eq(W.calls.find, 1, "the game is not searched again after the answer")
end

-- 3. Before any base exists the answer is not known; once one exists the fixes run.
do
    local trapped = newPal("SmallYeti", 1, vec(0, 0, 0), APPROACH)
    local F = newWorld({ ground = 100, noBases = true })
    eq(F.sweep(), nil, "no base yet: not decided"); eq(#W.logs, 0, "nothing said")
    W.bases[1] = newBase(1, SPAWN, { trapped })
    run(40)
    eq(#trapped.moves, 1, "rescued once a base exists (an empty list is searched again after 15 s)")
end

-- 4. A base whose Pals are not out yet (director not Active) is not looked at; no navmesh means the spawn point.
do
    local waiting = newPal("ChickenPal", 1, vec(0, 0, 0), APPROACH)
    local trapped = newPal("SmallYeti", 2, vec(10, 0, -900), APPROACH)
    newWorld({ ground = nil })
    W.bases[1] = newBase(1, SPAWN, { waiting }, 1); W.bases[2] = newBase(2, vec(1, 2, 3), { trapped })
    run(60)
    eq(#waiting.moves, 0, "WaitForLoadingAround: untouched")
    eq(#trapped.moves, 1, "the other base is served")
    eq(trapped.moves[1].Z, 3, "without navmesh under the spawn point, the spawn point itself")
    eq(logged("moved to the spawn point"), 1, "and the log says so")
    W.noNav = true; trapped.at = vec(10, 0, -900); trapped.onNav = false
    run(60)
    eq(#trapped.moves, 2, "without a navigation system at all, still rescued"); eq(trapped.moves[2].X, 1, "to the spawn point")
end

-- 5. A Pal that stays trapped: cooldown, three rescues, then left alone and said once.
do
    local trapped = newPal("Penguin", 1, vec(0, 0, -3000), APPROACH)
    newWorld({ ground = 100, refuseMoves = true })
    W.bases[1] = newBase(1, SPAWN, { trapped })
    run(25); eq(#trapped.moves, 1, "first")
    eq(logged("the game refused the move"), 1, "a refused move is said")
    run(55); eq(#trapped.moves, 1, "inside the cooldown")
    run(300)
    eq(#trapped.moves, 3, "three in ten minutes"); eq(logged("trapped again after 3 rescues in 600 s; left alone"), 1, "said once")
end

-- 6. Objects that die or are missing between sweeps: no error, no move.
do
    local a = newPal("LazyCatfish", 1, vec(0, 0, 0), APPROACH)
    local b = newPal("CowPal", 2, vec(0, 0, 0), APPROACH)
    local c = newPal("Sheep", 3, vec(0, 0, 0), APPROACH)
    local d = newPal("Fox", 4, vec(0, 0, 0), nil)
    newWorld({ ground = 100 })
    W.bases[1] = newBase(1, SPAWN, { a, b, c, d })
    run(10)
    kill(a.actor); b.gone = true; c.noController = true
    run(60)
    eq(#a.moves + #b.moves + #c.moves + #d.moves, 0, "no move for a dead actor, a Pal without body, without controller, without action")
    kill(W.bases[1].director)
    run(30)
    eq(logged("ERROR"), 0, "and no error line")
end

-- 7. The bed: a Pal the bed counts as its sleeper sleeps 19 m away. The game gets one sweep, then it is laid on the bed.
do
    local away = newPal("LazyCatfish", 1, vec(-165510, 373718, 2532), SLEEPING, 1)
    local inBed = newPal("CloverFairy", 2, vec(-166636, 374664, 2889), SLEEPING, 1)
    local dead = newPal("KingBahamut", 3, vec(-9362, -113802, 4370), "BP_AIAction_Death_C", 3)
    local awake = newPal("Sheep", 4, vec(0, 0, 0), WORKING, 54)
    newWorld({ ground = 2660 })
    W.bases[1] = newBase(1, SPAWN, { away, inBed, dead, awake })
    W.beds[1] = newBed(1, vec(-165830, 375621, 2879), away, { X = -0.02, Y = 0.05, Z = -0.96, W = 0.27 })
    W.beds[2] = newBed(2, vec(-166636, 374664, 2859), inBed)
    W.beds[3] = newBed(3, vec(-8674, -113376, 4414), dead)
    W.beds[4] = newBed(4, vec(500, 500, 0), awake)
    W.beds[5] = newBed(5, vec(900, 900, 0), nil)
    run(10); eq(#away.snaps, 0, "the first two sweeps search the bases, then the stations (one search per sweep)")
    run(5); eq(#away.snaps, 0, "the beds are searched and seen once: nothing yet, the game gets the first try")
    run(5); eq(#away.snaps, 1, "seen a second time: snapped")
    local t = away.snaps[1]
    eq(t.Translation.X, -165830, "the bed's own Pal location"); eq(t.Translation.Z, 2879, "not raised: the game adds the capsule itself")
    eq(t.Rotation.Z, -0.96, "the bed's own rotation"); eq(t.Scale3D.X, 1.0, "scale one")
    eq(away.at.Z, 2909, "the Pal lies where the game lays a Pal in this bed")
    eq(logged("^Bed snap: LazyCatfish slept 19%.7 m from its bed; laid on the bed at %(%-165830, 375621, 2879%)"), 1, "the snap is logged")
    run(120)
    eq(#away.snaps, 1, "once on the bed, nothing more")
    eq(#inBed.snaps + #dead.snaps + #awake.snaps, 0, "a Pal in its bed, a dead one and one that is awake are left alone")
    eq(#away.moves, 0, "a sleeping Pal is never rescued")
end

-- 8. A snap that does not take: three tries, then left alone, said once. A bed without its location: nothing.
do
    local away = newPal("CowPal", 1, vec(0, 0, 0), SLEEPING, 1)
    local other = newPal("ChickenPal", 2, vec(0, 0, 0), SLEEPING, 1)
    newWorld({ ignoreSnaps = true })
    W.beds[1] = newBed(1, vec(3000, 0, 0), away); W.beds[2] = newBed(2, vec(0, 5000, 0), other); W.beds[2].noSpot = true
    W.bases[1] = newBase(1, SPAWN, { away, other })
    run(300)
    eq(#away.snaps, 3, "three tries"); eq(logged("is still 30%.0 m from its bed after 3 tries; left alone"), 1, "said once")
    eq(#other.snaps, 0, "no location component: nothing")
    local boxed = newPal("Sheep", 3, vec(0, 0, 0), SLEEPING, 1)
    boxed.gone = true
    W.beds[3] = newBed(3, vec(0, 9000, 0), boxed)
    run(30)
    eq(#boxed.snaps, 0, "a sleeper without a body in the world: nothing"); eq(logged("ERROR"), 0, "and no error")
end

-- 9. The switches of config.lua.
do
    local trapped = newPal("Sheep", 1, vec(0, 0, 0), APPROACH)
    local away = newPal("CowPal", 2, vec(0, 0, 0), SLEEPING, 1)
    local F = newWorld({ config = { rescue = { enabled = false }, sweepSeconds = 10 } })
    W.bases[1] = newBase(1, SPAWN, { trapped, away }); W.beds[1] = newBed(1, vec(3000, 0, 0), away)
    check(F.start(), "starts"); eq(W.loops[1].ms, 10000, "sweepSeconds is used")
    run(120)
    eq(#trapped.moves, 0, "rescue off"); eq(#away.snaps, 1, "bed snap still on")
    eq(logged("rescue off, bed snap on, every 10 s"), 1, "the first sweep line says so")
    trapped, away = newPal("Sheep", 1, vec(0, 0, 0), APPROACH), newPal("CowPal", 2, vec(0, 0, 0), SLEEPING, 1)
    newWorld({ config = { bedSnap = { enabled = false } }, ground = 2660 })
    W.bases[1] = newBase(1, SPAWN, { trapped, away }); W.beds[1] = newBed(1, vec(3000, 0, 0), away)
    run(120)
    eq(#trapped.moves, 1, "rescue still on"); eq(#away.snaps, 0, "bed snap off")
    F = newWorld({ config = { rescue = { enabled = false }, bedSnap = { enabled = false } } })
    check(not F.start(), "both off: no loop"); eq(#W.loops, 0, "no loop")
    trapped = newPal("Sheep", 1, vec(0, 0, 0), APPROACH)
    newWorld({ config = { rescue = { stuckSeconds = 60 } }, ground = 0 })
    W.bases[1] = newBase(1, SPAWN, { trapped })
    run(60); eq(#trapped.moves, 0, "stuckSeconds 60: not after 55 s still"); run(5); eq(#trapped.moves, 1, "after 60 s still")
end

-- 10. main.lua on a fake loader: integer delays, the loop starts on the game thread, errors become one log line.
do
    local trapped = newPal("Sheep", 1, vec(0, 0, 0), APPROACH)
    newWorld({ ground = 0 })
    W.bases[1] = newBase(1, SPAWN, { trapped })
    local delayed, loops, printed = {}, {}, {}
    _G.ExecuteInGameThreadWithDelay = function(ms, fn) assert(math.type(ms) == "integer", "integer delay"); delayed[#delayed + 1] = fn end
    _G.LoopInGameThreadWithDelay = function(ms, fn) assert(math.type(ms) == "integer", "integer delay"); loops[#loops + 1] = { ms = ms, fn = fn }; return #loops end
    local realPrint, realTime = print, os.time
    _G.print = function(s) printed[#printed + 1] = s end
    package.loaded.pal_fixes, package.loaded.pal_rules = nil, nil
    local time = 5000
    os.time = function() return time end
    local ok, err = pcall(dofile, root .. "Scripts/main.lua")
    eq(#loops, 0, "nothing loops before the game thread runs")
    if ok then delayed[1]() end
    for _ = 1, 9 do time = time + 5; if loops[1] then loops[1].fn() end end
    eq(#trapped.moves, 0, "the defaults wait 45 s: not at 40")
    time = time + 5; if loops[1] then loops[1].fn() end
    members(W.bases[1].model).WorkerDirector = nil -- the base the mod already knows: reading WorkerDirector now raises
    time = time + 5; if loops[1] then loops[1].fn() end
    _G.print, os.time = realPrint, realTime
    os.remove(root .. "palatable.log")
    check(ok, "main.lua loads: " .. tostring(err))
    eq(#loops, 1, "one loop"); eq(loops[1].ms, 5000, "every 5 s")
    local all = table.concat(printed)
    check(all:find("%[Palatable%] Palatable v0%.1%.0%-dev loaded: pal fixes %(rescue on, bed snap on%), pouches off\n"), "the loaded line, ended by a newline")
    check(not all:find("WITH ERRORS"), "no error verdict")
    eq(#trapped.moves, 1, "the trapped Pal is rescued through main.lua")
    check(all:find("%[Palatable%] ERROR "), "an error in a sweep is one log line")
end

-- 12. The pile at the Palbox spawn point: Pals that stay there doing nothing are spread out; the others are left.
do
    local IDLE, MINING = 54, 28
    local piled = newPal("CubeTurtle", 1, vec(SPAWN.X, SPAWN.Y, 2580), "BP_AIAction_BaseCampSpawningForWorker_C", IDLE); piled.onNav = true
    local waiting = newPal("LazyDragon_Electric", 2, vec(SPAWN.X + 60, SPAWN.Y - 40, 2690), "BP_AIAction_BaseCampWorker_Wait_C", IDLE); waiting.onNav = true
    local under = newPal("OctopusGirl", 3, vec(SPAWN.X + 116, SPAWN.Y, 2318), "BP_AIAction_BaseCampWorker_Wait_C", IDLE)
    local mining = newPal("KingBahamut", 4, vec(SPAWN.X - 100, SPAWN.Y, 2690), "BP_AIAction_Worker_Working_C", MINING); mining.onNav = true
    local idleFar = newPal("Sheep", 5, vec(SPAWN.X + 900, SPAWN.Y, 2690), "BP_AIAction_BaseCampWorker_Wait_C", IDLE); idleFar.onNav = true
    local edge = newPal("Fox", 6, vec(SPAWN.X + 251, SPAWN.Y, 2690), "BP_AIAction_BaseCampWorker_Wait_C", IDLE); edge.onNav = true
    local asleep = newPal("CowPal", 7, vec(SPAWN.X, SPAWN.Y + 50, 2690), "BP_AIActionBaseCamp_Sleep_C", 1); asleep.onNav = true
    newWorld({ ground = 2660, reach = { 100, 280, 500, 550 } })
    W.bases[1] = newBase(1, SPAWN, { piled, waiting, under, mining, idleFar, edge, asleep })
    run(20)
    eq(#piled.moves + #waiting.moves + #under.moves, 0, "not before 20 s")
    run(5)
    eq(#piled.moves, 1, "a Pal that does nothing on the spawn point is moved")
    eq(piled.moves[1].X, SPAWN.X + 500, "to the first try that lies outside the column: 100 and 280 are inside it")
    eq(piled.moves[1].Z, 2690, "standing on the ground: a Pal that never landed, half in the floor, is taken out")
    eq(#waiting.moves, 1, "one that waits for work in the pile too"); eq(#under.moves, 1, "and one under the floor of the Palbox, whatever it is doing")
    eq(logged("^Rescue: CubeTurtle stood still for 20 s in the pile at the Palbox spawn point %(BP_AIAction_BaseCampSpawningForWorker_C%)"), 1, "the log names the pile")
    run(300)
    eq(#piled.moves + #waiting.moves + #under.moves, 3, "once out of the column they are left alone")
    eq(#mining.moves, 0, "a Pal that mines beside the Palbox is left alone")
    eq(#idleFar.moves, 0, "a Pal that waits elsewhere in the base is left alone"); eq(#edge.moves, 0, "251 cm is outside the column")
    eq(#asleep.moves, 0, "a sleeper is the bed fix's business")
    -- when no try lands outside the column, the furthest one is kept
    local stuck = newPal("Sheep", 8, vec(SPAWN.X, SPAWN.Y, 2690), "BP_AIAction_BaseCampWorker_Wait_C", IDLE); stuck.onNav = true
    newWorld({ ground = 2660, reach = { 100, 220, 150, 90, 90, 90, 90, 90 } })
    W.bases[1] = newBase(1, SPAWN, { stuck })
    run(25)
    eq(#stuck.moves, 1, "moved"); eq(stuck.moves[1].X, SPAWN.X + 220, "to the furthest of eight tries"); eq(W.calls.reach, 8, "eight tries, no more")
    -- config: the column and the spread
    local s2 = R.settings({ rescue = { spawnRadius = 400, spreadRadius = 100 } })
    eq(s2.rescue.spreadRadius, 500, "the spread is always wider than the column")
end

-- 13. A Pal at the Palbox spawn point that does not stand on the ground, whatever it does: set on the ground
--     where it is. A Pal at work on the ground there is left alone, even between two gestures.
do
    local IDLE, LOGGING, MINING, SLEEP = 54, 27, 28, 1
    local WORK = "BP_AIAction_Worker_Working_C"
    local floating = newPal("FlowerDinosaur", 1, vec(SPAWN.X + 80, SPAWN.Y, 2800), WORK, LOGGING); floating.onNav = true
    local under = newPal("LazyCatfish", 2, vec(SPAWN.X - 30, SPAWN.Y + 160, 2532), WORK, MINING)
    local underIdle = newPal("OctopusGirl", 3, vec(SPAWN.X + 116, SPAWN.Y, 2532), WORK, IDLE)
    local atWork = newPal("ThunderBird", 4, vec(SPAWN.X, SPAWN.Y, 2690), WORK, IDLE); atWork.onNav = true
    local atWork2 = newPal("JellyfishFairy", 5, vec(SPAWN.X + 20, SPAWN.Y, 2690), WORK, LOGGING); atWork2.onNav = true
    local asleepInAir = newPal("CowPal", 6, vec(SPAWN.X, SPAWN.Y + 50, 2800), SLEEPING, SLEEP)
    local farInAir = newPal("BirdDragon", 7, vec(SPAWN.X + 900, SPAWN.Y, 3154), WORK, 37)
    newWorld({ ground = 2660 })
    W.bases[1] = newBase(1, SPAWN, { floating, under, underIdle, atWork, atWork2, asleepInAir, farInAir })
    run(20); eq(#floating.moves + #under.moves + #underIdle.moves, 0, "not before 20 s")
    run(5)
    eq(#floating.moves, 0, "a Pal working ON something at the spawn point (a pile of logs) is left alone: set down, it climbs back")
    eq(#under.moves, 1, "a Pal that works from under the floor is lifted"); eq(under.moves[1].X, SPAWN.X - 30, "at its own place"); eq(under.moves[1].Z, 2690, "onto the floor")
    eq(#underIdle.moves, 1, "also when its work shows no gesture at that moment"); eq(underIdle.moves[1].X, SPAWN.X + 116, "at its own place, not aside: its AI is at work")
    eq(logged("^Rescue: LazyCatfish stood still for 20 s off the ground at the Palbox spawn point %(BP_AIAction_Worker_Working_C%) at %(%-165511, 374046, 2532%); set on the ground where it was %(%-165511, 374046, 2690%)"), 1, "the log says it was set down where it was")
    run(300)
    eq(#floating.moves + #under.moves + #underIdle.moves, 2, "once on the ground they are left alone")
    eq(#atWork.moves, 0, "a Pal at work on the ground at the spawn point is left alone between two gestures")
    eq(#atWork2.moves, 0, "and during one"); eq(#asleepInAir.moves, 0, "a sleeper is the bed fix's business"); eq(#farInAir.moves, 0, "a Pal in the air elsewhere is not looked at")
    -- beside the floor of the Palbox (a platform 150 cm wide): no ground at its own place, so it goes to the usual landing
    local beside = newPal("SmallYeti", 8, vec(SPAWN.X + 230, SPAWN.Y, 2400), WORK, MINING)
    newWorld({ ground = 2660, platform = 150 })
    W.bases[1] = newBase(1, SPAWN, { beside })
    run(25)
    eq(#beside.moves, 1, "moved"); eq(beside.moves[1].X, SPAWN.X + 400, "to the usual landing, not straight up into the air")
    eq(logged("off the ground at the Palbox spawn point %(BP_AIAction_Worker_Working_C%) at .-; moved to the ground at the Palbox"), 1, "and the log says so")
    -- no navigation system: nobody is called misplaced
    local unknown = newPal("Sheep", 9, vec(SPAWN.X, SPAWN.Y, 2800), WORK, MINING)
    newWorld({ ground = 2660, noNav = true })
    W.bases[1] = newBase(1, SPAWN, { unknown })
    run(120); eq(#unknown.moves, 0, "without a navmesh to judge by, a working Pal is left alone")
end

-- 14. Anywhere in the base: a worker off the walkable ground that does not move, while it switches between its
--     work, waiting and walking (the floating loggers PK saw), is set on the nearest floor at its own place.
do
    local WAIT = "BP_AIAction_BaseCampWorker_Wait_C"
    local logger = newPal("GrassMammoth_Ice", 1, vec(-150000, 370000, 2500), WORKING, 27); logger.onNav = false -- 1.9 m under the floor
    local onPile = newPal("GrassMammoth_Ice", 7, vec(-149000, 370000, 3070), WORKING, 27); onPile.onNav = false -- 3.8 m up, on a pile of logs
    local sleeper = newPal("CowPal", 2, vec(-150500, 370000, 3070), SLEEPING, 1); sleeper.onNav = false
    local lifted = newPal("Sheep", 3, vec(-151000, 370000, 3070), WAIT, 46); lifted.onNav = false
    local spa = newPal("Sekhmet", 4, vec(-151500, 370000, 2600), "BP_AIAction_BaseCamp_InSpa_C", 39); spa.onNav = false
    local underMap = newPal("SwordCutlassfish", 5, vec(-163400, 373767, 1071), WAIT, 54); underMap.onNav = false -- 20 m from the Palbox, 16 m down
    local fine = newPal("SoldierBee", 6, vec(-152000, 370000, 2690), WORKING, 33)
    local ledge = newPal("FlowerDinosaur", 8, vec(-170048, 375008, 3362), WAIT, 54); ledge.onNav = false -- a tree on a ledge, no navmesh near
    local level = newPal("LavaGirl", 9, vec(-151000, 371000, 2690), WAIT, 54); level.onNav = false -- off the navmesh by the game's word, at floor height
    newWorld({ ground = 2660, cave = 1100 }) -- a cave floor 15 m under the base, as under PK's first base
    W.bases[1] = newBase(1, SPAWN, { logger, sleeper, lifted, spa, underMap, fine, onPile, ledge, level })
    local cycle = { { WORKING, 27 }, { WAIT, 54 }, { APPROACH, 54 }, { WORKING, 54 } }
    for i = 1, 4 do
        logger.action, logger.actionType = cycle[i][1], cycle[i][2]
        W.time = W.time + 5; W.F.sweep()
    end
    eq(#logger.moves, 0, "not before 20 s")
    logger.action, logger.actionType = WORKING, 27
    W.time = W.time + 5; W.F.sweep()
    eq(#logger.moves, 1, "switching between work, wait and walk does not hide that it never moves")
    eq(logger.moves[1].X, -150000, "lifted at its own place"); eq(logger.moves[1].Z, 2690, "standing on the floor over it")
    eq(logged("^Rescue: GrassMammoth_Ice stood still for 20 s off the ground at its work %(BP_AIAction_Worker_Working_C%) at %(%-150000, 370000, 2500%); set on the ground where it was %(%-150000, 370000, 2690%)"), 1, "the log says where and why")
    eq(#onPile.moves, 0, "one standing on a pile, above the floor, is left alone")
    eq(#underMap.moves, 1, "one fallen under the map is moved too")
    eq(underMap.moves[1].X, SPAWN.X + 400, "to the Palbox, not to the cave floor next to it, 15 m under the base")
    eq(logged("SwordCutlassfish stood still for 20 s off the ground at its work, with no floor near it"), 1, "and the log says why")
    logger.onNav = true
    run(300)
    eq(#logger.moves, 1, "once on the ground it is left alone")
    eq(#sleeper.moves + #lifted.moves + #spa.moves + #fine.moves + #onPile.moves, 0, "asleep, carried, in the spa, at work on the ground, or on a pile: left alone")
    eq(#ledge.moves, 0, "at a tree on a ledge with no navmesh near, above the base: left alone (it walked there)")
    eq(#level.moves, 0, "at floor height already: nothing to set right")
end

-- 15. A Pal the game counts as working at its station while it stands 35 m away (it worked the furnace from
--     under the Palbox floor on PK's server): put beside the station. Near ones, transport jobs and trees: left alone.
do
    local far = newPal("KingBahamut", 1, vec(SPAWN.X + 100, SPAWN.Y, 2690), WORKING, 35)
    local near = newPal("Manticore_Dark", 2, vec(-162900, 371900, 2690), WORKING, 35)
    local carrier = newPal("NightLady", 3, vec(SPAWN.X, SPAWN.Y + 3000, 2690), WORKING, 41)
    local logger = newPal("GrassMammoth_Ice", 4, vec(SPAWN.X - 3000, SPAWN.Y, 2690), WORKING, 27)
    local waiting = newPal("Sekhmet", 5, vec(SPAWN.X, SPAWN.Y - 3000, 2690), "BP_AIAction_Work_WaitForWorkable_C", 54)
    newWorld({ ground = 2660 })
    W.bases[1] = newBase(1, SPAWN, { far, near, carrier, logger, waiting })
    local function assign(pal, n, state, workingState, workName, transform)
        local work = object(workName .. " /Game/Pal/Maps/MainWorld.Work_" .. n, { Transform = transform })
        return object("assign" .. n, {
            State = state, WorkingState = workingState,
            AssignedIndividualId = { InstanceId = { A = n, B = 0, C = 0, D = 0 } },
            GetOuter = function() return work end,
        })
    end
    local function mapObject(cached, at)
        return object("transform", { GetClass = function() return { GetFName = function() return { ToString = function() return "PalWorkProgressTransformMapObject" end } end } end,
            bCached = cached, TransformCache = { Translation = at } })
    end
    for i, p in ipairs({ far, near, carrier, logger, waiting }) do
        members(p.handle).GetIndividualID = function() return { InstanceId = { A = i, B = 0, C = 0, D = 0 } } end
    end
    W.assigns = {
        assign(far, 1, 2, 2, "PalWorkProgress", mapObject(true, vec(-162705, 371954, 2409))),
        assign(near, 2, 2, 2, "PalWorkProgress", mapObject(true, vec(-162705, 371954, 2409))),
        assign(carrier, 3, 2, 2, "PalWorkTransportItemInBaseCamp", mapObject(true, vec(-162385, 376306, 2724))),
        assign(logger, 4, 2, 2, "PalWorkDeforestFoliage", mapObject(false, vec(-162705, 371954, 2409))), -- a stale place, not cached
        assign(waiting, 5, 2, 3, "PalWorkProgress", mapObject(true, vec(-162705, 371954, 2409))),
    }
    run(25); eq(#far.moves, 0, "not before 20 s from the second sweep (the stations are searched then)")
    run(5)
    eq(#far.moves, 1, "the Pal working its furnace from 35 m away is moved")
    eq(far.moves[1].X, -162705, "beside its station"); eq(far.moves[1].Z, 2690, "standing on the ground")
    eq(logged("^Rescue: KingBahamut worked PalWorkProgress from 33 m away for 20 s"), 1, "the log names the job and the distance")
    run(300)
    eq(#far.moves, 1, "once there it is left alone")
    eq(#near.moves + #carrier.moves + #logger.moves + #waiting.moves, 0, "near its station, carrying, at a tree, or waiting: left alone")
end

-- 16. A Pal buried under the Palbox floor at a server start is moved after 10 s, like a bed snaps its sleeper; one
--     walking into a wall on the ground, or idling in the pile, still waits the full time.
do
    local buriedWorker = newPal("CubeTurtle", 1, vec(SPAWN.X + 30, SPAWN.Y, 2532), WORKING, 28)
    local buriedWalker = newPal("GrassMammoth_Ice", 2, vec(SPAWN.X - 40, SPAWN.Y, 2532), APPROACH)
    local piled = newPal("Penguin", 3, vec(SPAWN.X, SPAWN.Y + 20, 2690), "BP_AIAction_BaseCampWorker_Wait_C", 54)
    local wall = newPal("Sheep", 4, vec(SPAWN.X + 3000, SPAWN.Y, 2690), APPROACH)
    newWorld({ ground = 2660, config = { rescue = { buriedSeconds = 10 } } })
    W.bases[1] = newBase(1, SPAWN, { buriedWorker, buriedWalker, piled, wall })
    run(10); eq(#buriedWorker.moves + #buriedWalker.moves, 0, "not at 5 s (the first look starts the clock)")
    run(5)
    eq(#buriedWorker.moves, 1, "buried at work: moved at 10 s"); eq(buriedWorker.moves[1].Z, 2690, "onto the floor")
    eq(#buriedWalker.moves, 1, "buried while walking: moved at 10 s")
    eq(logged("^Rescue: CubeTurtle stood still for 10 s off the ground at the Palbox spawn point"), 1, "the log gives the real wait")
    eq(#piled.moves + #wall.moves, 0, "the pile and a Pal against a wall wait longer")
    run(10)
    eq(#piled.moves, 1, "the pile is moved at 20 s")
    run(300)
    eq(#wall.moves, 0, "a Pal stuck against a wall at floor height is left to the game's own unstick")
    local s2 = R.settings({ rescue = { buriedSeconds = 90 } })
    eq(s2.rescue.buriedSeconds, 90, "kept as given"); eq(R.settings(nil).rescue.buriedSeconds, 10, "default 10 s")
end

-- 17. The cost on the server: a FindAllOf walks the whole object array (about 27 ms on PK's world). At most one per
--     sweep, and over ten minutes about one per 15 s; the lists are found again when they change.
do
    local worker = newPal("SoldierBee", 1, vec(-164247, 376921, 3626), WORKING)
    local sleeper = newPal("CowPal", 2, vec(0, 0, 0), SLEEPING, 1)
    newWorld({ ground = 2660 })
    W.bases[1] = newBase(1, SPAWN, { worker, sleeper }); W.beds[1] = newBed(1, vec(3000, 0, 0), sleeper)
    W.assigns = {}
    local most, before = 0, W.calls.find
    for _ = 1, 120 do
        local b0 = W.calls.find
        W.time = W.time + 5; W.F.sweep()
        most = math.max(most, W.calls.find - b0)
    end
    eq(most, 1, "never more than one full search in a sweep")
    check(W.calls.find - before <= 45, "about 40 searches in 10 minutes, not 360 (got " .. (W.calls.find - before) .. ")")
    -- a bed built later is seen within a minute
    local late = newPal("Sheep", 3, vec(0, 0, 0), SLEEPING, 1)
    W.bases[1] = newBase(1, SPAWN, { worker, sleeper, late }); W.beds[2] = newBed(2, vec(0, 4000, 0), late)
    run(90)
    eq(#late.snaps, 1, "a bed built later is found again, and its sleeper laid on it")
    -- a kept bed and a kept base are destroyed between two searches: never touched again, no error
    kill(W.beds[2].model); W.beds[2] = nil
    kill(W.bases[1].model); W.bases[1] = nil
    for _ = 1, 6 do W.time = W.time + 5; W.F.sweep() end
    eq(logged("ERROR"), 0, "objects that died in between are skipped")
end

-- 18. The night of 2026-11-29 on PK's server: big Pals that walk over piles of logs and fences, off the navmesh 1 to 3 m
--     ABOVE the floor, were moved 465 times. Now they are left alone; one walking under a floor is still moved.
do
    local overPile = newPal("GrassMammoth_Ice", 1, vec(-150000, 370000, 2900), APPROACH)          -- feet 2.1 m above the floor
    local underFloor = newPal("GrassGolem", 2, vec(-151000, 370000, 2500), APPROACH)              -- feet 1.9 m under it
    newWorld({ ground = 2660 })
    W.bases[1] = newBase(1, SPAWN, { overPile, underFloor })
    run(600)
    eq(#overPile.moves, 0, "a Pal walking over a pile is never moved")
    eq(#underFloor.moves, 1, "one walking under a floor is moved, once")
end

-- 11. main.lua when a file of the mod is broken, and when both fixes are off: the verdict line says so.
do
    local function boot(setup)
        local delayed, printed = {}, {}
        _G.ExecuteInGameThreadWithDelay = function(ms, fn) delayed[#delayed + 1] = fn end
        _G.LoopInGameThreadWithDelay = function(ms, fn) return 1 end
        local realPrint = print
        _G.print = function(s) printed[#printed + 1] = s end
        package.loaded.pal_fixes, package.loaded.pal_rules, package.loaded.pouches = nil, nil, nil
        setup()
        local ok = pcall(dofile, root .. "Scripts/main.lua")
        for _, fn in ipairs(delayed) do fn() end
        _G.print = realPrint
        package.loaded.pal_fixes, package.loaded.pal_rules, package.loaded.pouches = nil, nil, nil
        package.preload.pal_fixes = nil
        os.remove(root .. "palatable.log")
        return ok, table.concat(printed)
    end
    newWorld({})
    local ok, all = boot(function() package.preload.pal_fixes = function() error("broken file") end end)
    check(ok, "main.lua itself does not raise"); check(all:find("Palatable v0%.1%.0%-dev loaded WITH ERRORS: .*broken file"), "a broken file gives the error verdict")
    ok, all = boot(function() package.preload.pal_fixes = function() return function() return { start = function() error("start broke") end } end end end)
    check(all:find("loaded WITH ERRORS: .*start broke"), "a start that raises gives the error verdict")
    check(not all:find("config.lua could not be read"), "a good config.lua is not complained about")
    -- a stalled server: one sweep 60 s after the last one does not rescue; 20 s of sweeps after it does
    local stalled = newPal("Sheep", 9, vec(0, 0, 0), APPROACH)
    newWorld({ ground = 0 })
    W.bases[1] = newBase(1, SPAWN, { stalled })
    run(10); W.time = W.time + 60; W.F.sweep()
    eq(#stalled.moves, 0, "a 60 s stall is not 60 s of standing still")
    run(15); eq(#stalled.moves, 0, "15 s after the stall"); run(5); eq(#stalled.moves, 1, "20 s after the stall")
    -- fractions in the config: the log lines and the timer still work
    local trapped = newPal("Sheep", 1, vec(0, 0, 0), APPROACH)
    newWorld({ config = { sweepSeconds = 2.5, rescue = { stuckSeconds = 20.5, cooldownSeconds = 60.5 } }, ground = 0 })
    W.bases[1] = newBase(1, SPAWN, { trapped })
    check(W.F.start(), "starts"); check(math.type(W.loops[1].ms) == "integer" and W.loops[1].ms == 2000, "a whole delay from a fractional setting")
    run(40)
    eq(#trapped.moves, 1, "rescued"); eq(logged("^Rescue: Sheep stood still for 20 s"), 1, "and the line is written"); eq(logged("first sweep done"), 1, "first sweep line too")
    ok, all = boot(function() package.preload.pal_fixes = function() return function() return { start = function() return false end } end end end)
    check(all:find("loaded: nothing to do, everything is off"), "everything off is said in the verdict")
    -- a pouch module that does not load: the Pal fixes still start, and the verdict says the error
    local started = 0
    ok, all = boot(function()
        package.preload.pal_fixes = function() return function() return { start = function() started = started + 1; return true end } end end
        package.preload.pouches = function() error("pouch file broken") end
    end)
    package.preload.pouches = nil
    eq(started, 1, "the Pal fixes start although the pouch module did not load"); check(all:find("loaded WITH ERRORS: .*pouch file broken"), "and the verdict names the pouch error")
    ok, all = boot(function() package.preload.pouches = function() return function() return { start = function() error("pouch start broke") end } end end end)
    package.preload.pouches = nil
    check(all:find("loaded WITH ERRORS: .*pouch start broke"), "a pouch start that raises gives the error verdict")
end

print("test_pal_fixes: " .. checks .. " checks passed")
