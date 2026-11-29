-- The rules alone (Scripts/pal_rules.lua): no game object. Run: lua tests/test_pal_rules.lua ./
local root = arg[1] or "./"
package.path = root .. "Scripts/?.lua;" .. package.path
local R = require("pal_rules")
local checks = 0
local function check(cond, what) checks = checks + 1; if not cond then error("FAILED: " .. what, 2) end end
local function eq(a, b, what) check(a == b, what .. " (got " .. tostring(a) .. ", wanted " .. tostring(b) .. ")") end

-- settings
local s, refused = R.settings(nil)
eq(s.rescue.stuckSeconds, 45, "default stuckSeconds"); eq(s.rescue.cooldownSeconds, 120, "default cooldown"); eq(s.bedSnap.distance, 150, "default bed distance"); eq(#refused, 0, "nothing refused")
s, refused = R.settings({ sweepSeconds = 0, rescue = { stuckSeconds = 45, enabled = "yes", cooldownSeconds = -1 }, bedSnap = { distance = 0 / 0, confirmSweeps = 0 }, extra = 1 })
eq(s.rescue.stuckSeconds, 45, "a number replaces the default")
eq(s.rescue.enabled, true, "a wrong type keeps the default")
eq(s.rescue.cooldownSeconds, 120, "a negative number keeps the default")
eq(s.bedSnap.distance, 150, "NaN keeps the default")
eq(s.sweepSeconds, 1, "sweepSeconds is at least 1")
eq(s.bedSnap.confirmSweeps, 1, "confirmSweeps is at least 1")
eq(table.concat(refused, ","), "bedSnap.distance,rescue.cooldownSeconds,rescue.enabled", "refused keys are named")
eq(s.extra, nil, "unknown keys are dropped")
s, refused = R.settings({ rescue = false, bedSnap = 0 })
eq(table.concat(refused, ","), "bedSnap,rescue", "a whole section of the wrong kind is refused and named")
check(s.rescue.enabled and s.bedSnap.enabled and s.rescue.stuckSeconds == 45, "and keeps its defaults")
s = R.settings({ sweepSeconds = 2.5, rescue = { stuckSeconds = 22.9, maxPerWindow = 2.2 }, bedSnap = { maxTries = 1.5, confirmSweeps = 2.7 } })
check(math.type(s.sweepSeconds) == "integer" and s.sweepSeconds == 2, "sweepSeconds is a whole number")
check(math.type(s.rescue.stuckSeconds) == "integer" and s.rescue.stuckSeconds == 22, "stuckSeconds is a whole number")
check(math.type(s.rescue.maxPerWindow) == "integer" and math.type(s.bedSnap.maxTries) == "integer" and s.bedSnap.confirmSweeps == 2, "counts are whole numbers")
eq(R.settings({ sweepSeconds = 1e10 }).sweepSeconds, 3600, "sweepSeconds is at most one hour")
eq(math.type(R.settings(nil).sweepSeconds), "integer", "the defaults are whole numbers too")
s = R.settings({ rescue = { enabled = false } })
eq(s.rescue.enabled, false, "false is kept"); eq(s.bedSnap.enabled, true, "the other switch stays on")

-- walking
check(R.isWalking("BP_AIAction_BaseCampWorker_Approach_C"), "approach is walking")
check(R.isWalking("BP_AIAction_BaseCampRecoverHungry_ApproachToFoodBox_C"), "approach to the food box is walking")
check(R.isWalking("BP_AIAction_ReturnToDefaultPosition_C"), "return to default is walking")
check(R.isWalking("BP_AIAction_BaseCampSpawningForWorker_C"), "a spawn that never landed is walking")
check(not R.isWalking("BP_AIAction_Worker_Working_C"), "working is not walking")
check(not R.isWalking("BP_AIActionBaseCamp_Sleep_C"), "sleeping is not walking")
check(not R.isWalking("BP_AIAction_Work_WaitForWorkable_C"), "waiting for work is not walking")
check(not R.isWalking("BP_AIAction_Death_C"), "dead is not walking")
check(not R.isWalking(nil), "no action is not walking")

-- the trapped rule
local cfg = R.settings({ rescue = { stuckSeconds = 20, cooldownSeconds = 60 } }).rescue
local t = R.newTracker()
local still = { x = 0, y = 0, z = 0, walking = true, onNavmesh = false }
for _, time in ipairs({ 0, 5, 10, 15 }) do eq(R.observe(t, cfg, time, "a", still), nil, "not yet at " .. time) end
eq(R.observe(t, cfg, 20, "a", still), "rescue", "20 s without moving, while walking")
eq(R.observe(t, cfg, 25, "a", still), nil, "the clock restarts after a rescue")
eq(R.observe(t, cfg, 45, "a", still), nil, "stuck again, but inside the cooldown")
eq(R.observe(t, cfg, 80, "a", still), "rescue", "after the cooldown")
eq(R.observe(t, cfg, 85, "a", still), nil, "restart")
eq(R.observe(t, cfg, 140, "a", still), "rescue", "third rescue")
eq(R.observe(t, cfg, 145, "a", still), nil, "restart")
eq(R.observe(t, cfg, 200, "a", still), "gave-up", "the fourth time it is left alone")
eq(R.observe(t, cfg, 260, "a", still), nil, "and said once only")
eq(R.observe(t, cfg, 745, "a", still), nil, "the window has passed, but it rests an hour")
eq(R.observe(t, cfg, 3795, "a", still), nil, "first look after the rest starts the clock")
eq(R.observe(t, cfg, 3815, "a", still), "rescue", "after an hour of rest it may be rescued again")
eq(R.settings(nil).rescue.restSeconds, 3600, "default rest one hour")
-- walking off the navmesh ABOVE the ground (a big Pal over a pile of logs): never trapped; unknown: the old rule
t = R.newTracker()
for time = 0, 300, 5 do eq(R.observe(t, cfg, time, "over", { x = 0, y = 0, z = 0, walking = true, onNavmesh = false, below = false }), nil, "walking over a pile is not trapped") end
R.observe(t, cfg, 0, "under", { x = 0, y = 0, z = 0, walking = true, onNavmesh = false, below = true })
eq(R.observe(t, cfg, 20, "under", { x = 0, y = 0, z = 0, walking = true, onNavmesh = false, below = true }), "rescue", "walking under a floor is trapped")

t = R.newTracker()
R.observe(t, cfg, 0, "m", { x = 0, y = 0, z = 0, walking = true, onNavmesh = false })
eq(R.observe(t, cfg, 10, "m", { x = 150, y = 0, z = 0, walking = true, onNavmesh = false }), nil, "it moved")
eq(R.observe(t, cfg, 25, "m", { x = 150, y = 60, z = 0, walking = true, onNavmesh = false }), nil, "15 s since the move: not yet")
eq(R.observe(t, cfg, 30, "m", { x = 150, y = 60, z = 60, walking = true, onNavmesh = false }), "rescue", "small shuffles do not count as moving")

t = R.newTracker()
R.observe(t, cfg, 0, "w", still)
R.observe(t, cfg, 15, "w", { x = 0, y = 0, z = 0, walking = false })
eq(R.observe(t, cfg, 20, "w", still), nil, "a pause in a standing action restarts the clock")
eq(R.observe(t, cfg, 39, "w", still), nil, "19 s")
eq(R.observe(t, cfg, 40, "w", still), "rescue", "20 s")
for time = 0, 300, 5 do eq(R.observe(t, cfg, time, "work", { x = 5, y = 5, z = 5, walking = false, onNavmesh = false }), nil, "a Pal at its work is never rescued, off the walkable ground or not") end
for time = 0, 300, 5 do eq(R.observe(t, cfg, time, "queue", { x = 5, y = 5, z = 5, walking = true, onNavmesh = true }), nil, "a Pal that waits on walkable ground is never rescued") end
for time = 0, 300, 5 do eq(R.observe(t, cfg, time, "unknown", { x = 5, y = 5, z = 5, walking = true }), nil, "nor one whose ground is not known") end
t = R.newTracker()
R.observe(t, cfg, 0, "n", still)
R.observe(t, cfg, 15, "n", { x = 0, y = 0, z = 0, walking = true, onNavmesh = true })
eq(R.observe(t, cfg, 20, "n", still), nil, "a moment on walkable ground restarts the clock")
eq(R.observe(t, cfg, 40, "n", still), "rescue", "20 s off it")

t = R.newTracker()
R.observe(t, cfg, 0, "gone", still); R.observe(t, cfg, 0, "here", still)
R.observe(t, cfg, 5, "here", still)
R.forget(t, 5)
check(t.pals.gone == nil and t.pals.here ~= nil, "a Pal not seen in the sweep is forgotten")
eq(R.observe(t, cfg, 30, "gone", still), nil, "and starts again from nothing")

-- the pile at the spawn point
check(R.isIdle(0) and R.isIdle(54), "no action and the walking placeholder are idle")
check(not R.isIdle(28) and not R.isIdle(1) and not R.isIdle(3) and not R.isIdle(6) and not R.isIdle(nil), "mining, sleep, death, a meal and an unknown type are not")
t = R.newTracker()
local pile = { x = 0, y = 0, z = 0, walking = false, atSpawn = true, idle = true }
for _, time in ipairs({ 0, 5, 10, 15 }) do eq(R.observe(t, cfg, time, "p", pile), nil, "piled, not yet at " .. time) end
eq(R.observe(t, cfg, 20, "p", pile), "rescue", "20 s in the pile doing nothing")
for time = 0, 300, 5 do
    eq(R.observe(t, cfg, time, "busy", { x = 0, y = 0, z = 0, walking = false, atSpawn = true, idle = false }), nil, "a Pal at work on the spawn point is left alone")
    eq(R.observe(t, cfg, time, "far", { x = 0, y = 0, z = 0, walking = false, atSpawn = false, idle = true }), nil, "an idle Pal elsewhere is left alone")
end
eq(R.settings(nil).rescue.spawnRadius, 250, "default column"); eq(R.settings(nil).rescue.spreadRadius, 600, "default spread")
-- at work, and off the ground at the spawn point
check(R.isWorking("BP_AIAction_Worker_Working_C") and not R.isWorking("BP_AIAction_BaseCampWorker_Wait_C") and not R.isWorking(nil), "only the work action is work")
check(R.isDown(1) and R.isDown(3) and not R.isDown(54) and not R.isDown(27) and not R.isDown(nil), "sleep and death are down")
t = R.newTracker()
for time = 0, 300, 5 do
    eq(R.observe(t, cfg, time, "station", { x = 0, y = 0, z = 0, walking = false, atSpawn = true, idle = true, working = true }), nil, "a Pal at work on the spawn point, between two gestures, is not in the pile")
end
local off = { x = 0, y = 0, z = 0, walking = false, atSpawn = true, idle = false, working = true, misplaced = true }
for _, time in ipairs({ 0, 5, 10, 15 }) do eq(R.observe(t, cfg, time, "air", off), nil, "off the ground, not yet at " .. time) end
eq(R.observe(t, cfg, 20, "air", off), "ground", "20 s off the ground at the spawn point: set down, not moved away")
eq(R.observe(t, cfg, 20, "pileair", { x = 0, y = 0, z = 0, walking = false, atSpawn = true, idle = true, misplaced = true }), nil, "first look")
eq(R.observe(t, cfg, 40, "pileair", { x = 0, y = 0, z = 0, walking = false, atSpawn = true, idle = true, misplaced = true }), "rescue", "idle and off the ground: moved away, the pile comes first")
for time = 0, 300, 5 do
    eq(R.observe(t, cfg, time, "elsewhere", { x = 0, y = 0, z = 0, walking = false, atSpawn = false, misplaced = true }), nil, "off the ground elsewhere is not this rule's business")
end

-- stranded: off the walkable ground, not walking, not moving
check(R.mayFloat(1) and R.mayFloat(3) and R.mayFloat(39) and R.mayFloat(46) and R.mayFloat(48) and R.mayFloat(nil), "asleep, dead, spa, carried, thrown, unknown may be off the ground")
check(not R.mayFloat(27) and not R.mayFloat(54) and not R.mayFloat(28) and not R.mayFloat(0), "logging, waiting, mining, nothing may not")
t = R.newTracker()
local strand = { x = 0, y = 0, z = 0, walking = false, onNavmesh = false, stranded = true }
for _, time in ipairs({ 0, 5, 10, 15 }) do eq(R.observe(t, cfg, time, "s", strand), nil, "stranded, not yet at " .. time) end
eq(R.observe(t, cfg, 20, "s", strand), "ground", "20 s stranded: set on the ground where it is")
t = R.newTracker()
R.observe(t, cfg, 0, "mix", strand)
R.observe(t, cfg, 5, "mix", { x = 0, y = 0, z = 0, walking = true, onNavmesh = false })
R.observe(t, cfg, 10, "mix", strand)
R.observe(t, cfg, 15, "mix", { x = 0, y = 0, z = 0, walking = true, onNavmesh = false })
check(R.observe(t, cfg, 20, "mix", strand) ~= nil, "walking and not walking, both off the ground: the clock runs on")

-- remote: working far from its station
t = R.newTracker()
local remote = { x = 0, y = 0, z = 0, walking = false, onNavmesh = true, remote = true }
for _, time in ipairs({ 0, 5, 10, 15 }) do eq(R.observe(t, cfg, time, "r", remote), nil, "remote, not yet at " .. time) end
eq(R.observe(t, cfg, 20, "r", remote), "station", "20 s working from far away: sent to its station")
eq(R.observe(t, cfg, 20, "rs", { x = 0, y = 0, z = 0, walking = false, onNavmesh = false, stranded = true, remote = true }), nil, "first look")
eq(R.observe(t, cfg, 40, "rs", { x = 0, y = 0, z = 0, walking = false, onNavmesh = false, stranded = true, remote = true }), "station", "the station comes first")
eq(R.settings(nil).rescue.remoteDistance, 1500, "default 15 m"); eq(R.settings({ rescue = { remoteDistance = 10 } }).rescue.remoteDistance, 500, "at least 5 m")

-- a jump of the clock (a stalled server, a clock that was set) never makes a rescue by itself
t = R.newTracker(15)
R.observe(t, cfg, 1000, "j", still)
eq(R.observe(t, cfg, 1065, "j", still), nil, "65 s later in one step: the stillness clock starts again")
eq(R.observe(t, cfg, 1070, "j", still), nil, "5 s"); eq(R.observe(t, cfg, 1080, "j", still), nil, "15 s")
eq(R.observe(t, cfg, 1085, "j", still), "rescue", "20 s of normally spaced looks")
t = R.newTracker(15)
R.observe(t, cfg, 1000, "b", still); R.observe(t, cfg, 1010, "b", still)
eq(R.observe(t, cfg, 900, "b", still), nil, "a clock set backwards starts again too")
eq(R.observe(t, cfg, 915, "b", still), nil, "15 s"); eq(R.observe(t, cfg, 920, "b", still), "rescue", "20 s")

-- the bed rule
local bc = R.settings(nil).bedSnap
eq(R.farFromBed(bc, { x = 0, y = 0, z = 100 }, { x = 0, y = 0, z = 130 }, 30), nil, "on the bed")
eq(R.farFromBed(bc, { x = 0, y = 0, z = 100 }, { x = 100, y = 100, z = 130 }, 30), nil, "141 cm to the side is still the bed")
check(math.abs(R.farFromBed(bc, { x = 0, y = 0, z = 100 }, { x = 300, y = 400, z = 130 }, 30) - 500) < 0.01, "5 m to the side")
check(math.abs(R.farFromBed(bc, { x = 0, y = 0, z = 100 }, { x = 0, y = 0, z = -170 }, 30) - 300) < 0.01, "3 m under the bed")
local b = R.newBeds()
local far = { sleeper = "pal1", sleeping = true, far = 1900 }
eq(R.bed(b, bc, "bed", far), nil, "first sweep: the game gets the first try")
eq(R.bed(b, bc, "bed", far), "snap", "second sweep")
eq(R.bed(b, bc, "bed", { sleeper = "pal1", sleeping = true }), nil, "on the bed now")
eq(R.bed(b, bc, "bed", far), nil, "far again: counted from nothing")
eq(R.bed(b, bc, "bed", far), "snap", "snap")
b = R.newBeds()
local out = {}
for i = 1, 12 do out[#out + 1] = tostring(R.bed(b, bc, "bed", far)) end
eq(table.concat(out, " "), "nil snap nil snap nil snap nil gave-up nil nil nil nil", "three tries, then said once")
eq(R.bed(b, bc, "bed", { sleeper = "pal2", sleeping = true, far = 500 }), nil, "another sleeper starts again")
eq(R.bed(b, bc, "bed", { sleeper = "pal2", sleeping = true, far = 500 }), "snap", "and is snapped")
b = R.newBeds()
R.bed(b, bc, "bed", far)
eq(R.bed(b, bc, "bed", { sleeper = "pal1", sleeping = false, far = 1900 }), nil, "awake: nothing")
eq(R.bed(b, bc, "bed", far), nil, "asleep again: counted from nothing")
R.bed(b, bc, "bed", nil)
eq(R.bed(b, bc, "bed", far), nil, "a bed that was free in between starts again")

print("test_pal_rules: " .. checks .. " checks passed")
