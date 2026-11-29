-- Two fixes for the Pals of a base, on the server (dedicated, or the host of a solo or co-op game):
--  * Rescue: a base Pal that is walking somewhere, stands off the walkable ground and has not moved for a while
--    is trapped (under a floor, under the ground). It is put back on the walkable ground at its Palbox. So is a
--    Pal that stays, doing nothing, in the pile at the Palbox spawn point: it is put down a few metres aside.
--    And a Pal at that point that does not stand on the ground (it started working where it appeared, in the
--    air or under the floor) is set on the ground where it is; so is any worker of the base that works from under
--    a floor. And a Pal the game counts as working at a station far away from it is put beside that station.
--  * Bed snap: a bed says a Pal sleeps in it while that Pal sleeps somewhere else. The Pal is laid on the bed
--    with the game's own call (PalCharacter.FixSleepingLocation_ToAll).
-- Seen on a copy of a 1.0.5 dedicated server: at a restart every Pal of a base appears in the same instant at
-- the Palbox spawn point; the engine pushes some of them through the floor, where they stay, and a bed still
-- takes them as its sleeper at night. Nothing is created, no save is edited, a client needs nothing.
return function(E)
    local R, valid, log = E.rules, E.valid, E.log
    local cfg = E.settings
    local now = E.now or os.time
    local BASE, BED = "PalBaseCampModel", "PalMapObjectMedicalPalBedModel"
    local BED_SPOT = "/Script/Pal.PalMapObjectMedicalPalBedPalLocationComponent"
    local NAV = "/Script/NavigationSystem.Default__NavigationSystemV1"
    local KISMET = "/Script/Engine.Default__KismetSystemLibrary"
    local ACTIVE, SLEEP = 2, 1 -- EPalBaseCampWorkerDirectorState::Active, EPalActionType::Sleep
    local tracker, beds = R.newTracker(3 * cfg.sweepSeconds), R.newBeds()
    local authority -- nil until known; false on a client, where the fixes stay idle
    local announced = false
    local F = { rescued = 0, snapped = 0 }

    local function find(path)
        local ok, o = pcall(StaticFindObject, path)
        return ok and valid(o) and o or nil
    end
    -- Live instances of a class: valid, and never the class default object.
    local function live(class)
        local out = {}
        local ok, list = pcall(FindAllOf, class)
        if not ok or type(list) ~= "table" then return out end
        for _, o in ipairs(list) do
            if valid(o) and not o:GetFullName():find("Default__", 1, true) then out[#out + 1] = o end
        end
        return out
    end
    -- Every FindAllOf walks the whole object array: about 27 ms of the server's game thread on PK's world, whatever
    -- the class (measured 2026-11-29). So the lists are kept between sweeps, each object checked with IsValid where
    -- it is used, searched again only every few tens of seconds, and never more than one search in one sweep.
    local cache, searched = {}, false
    local REFRESH = { [BASE] = 60, [BED] = 60, PalWorkAssign = 30 }
    local function cached(class, time)
        local c = cache[class]
        -- no base yet (the world is still loading): searched again sooner
        local every = (class == BASE and c and #c.list == 0) and 15 or REFRESH[class]
        if (not c or time - c.at >= every) and not searched then
            searched = true
            c = { at = time, list = class == "PalWorkAssign" and (function()
                local ok, list = pcall(FindAllOf, class)
                return ok and type(list) == "table" and list or {}
            end)() or live(class) }
            cache[class] = c
        end
        local out = {}
        for _, o in ipairs(c and c.list or {}) do
            if valid(o) then out[#out + 1] = o end
        end
        return out
    end
    local function point(v) return { x = v.X, y = v.Y, z = v.Z } end
    local function metres(cm) return string.format("%.1f m", cm / 100) end
    -- "BP_FlowerDinosaur_C /Game/...BP_FlowerDinosaur_C_2147416682" -> the kind and the instance key
    local function kindOf(actor)
        local full = actor:GetFullName()
        return (full:match("^BP_([%w_]-)_C ") or full:match("^(%S+)") or "?"), full
    end

    -- The workers of a base that have a body in the world: { actor, kind, key }.
    local function workers(model)
        local out = {}
        local director = model.WorkerDirector
        if not valid(director) or director.State ~= ACTIVE then return out, director end
        local container = director.CharacterContainer
        if not valid(container) then return out, director end
        local slots = container.SlotArray
        for i = 1, #slots do
            local slot = slots[i]
            if valid(slot) then
                local handle = slot.Handle
                if valid(handle) then
                    local actor = handle:TryGetIndividualActor()
                    if valid(actor) then
                        local kind, key = kindOf(actor)
                        local okId, id = pcall(function() return handle:GetIndividualID() end)
                        out[#out + 1] = { actor = actor, kind = kind, key = key, id = okId and id or nil }
                    end
                end
            end
        end
        return out, director
    end

    -- The name of what the Pal's AI is doing right now (or nil), and whether the Pal stands on the navmesh.
    local function aiAction(actor)
        local controller = actor:GetController()
        if not valid(controller) then return nil end
        local component = controller:GetAIActionComponent()
        if not valid(component) then return nil end
        local action = component:GetCurrentAction_BP()
        if not valid(action) then return nil end
        local name = action:GetFullName():match("^(%S+)")
        return name, controller:IsOnNavMesh() == true
    end

    -- Where a moved Pal goes: walkable ground that can be reached from under the Palbox spawn point, outside
    -- the column of that point (so that it is not in the pile again) and within spreadRadius of it. The game
    -- gives a random reachable point; the furthest of a few tries is kept. Without a navmesh under the spawn
    -- point, the spawn point itself.
    local function landing(model, director, actor)
        local spawn = director.SpawnTransform.Translation
        local spot = { X = spawn.X, Y = spawn.Y, Z = spawn.Z }
        local nav = find(NAV)
        if not nav then return spot, "the spawn point" end
        local ground = {}
        if not nav:K2_ProjectPointToNavigation(model, spot, ground, nil, nil, { X = 50.0, Y = 50.0, Z = 600.0 })
            or type(ground.Z) ~= "number" then
            return spot, "the spawn point"
        end
        local target, best = ground, -1
        for _ = 1, 8 do
            local near = {}
            if nav:K2_GetRandomReachablePointInRadius(model, ground, near, cfg.rescue.spreadRadius + 0.0, nil, nil)
                and type(near.Z) == "number" then
                local flat = math.sqrt((near.X - ground.X) ^ 2 + (near.Y - ground.Y) ^ 2)
                if flat > best then target, best = near, flat end
                if flat > cfg.rescue.spawnRadius + 50 then break end
            end
        end
        local capsule = actor.CapsuleComponent
        local half = valid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 0
        -- Exactly standing height: a base Pal walks on the navmesh and does not fall, so a higher point leaves it in the air.
        return { X = target.X, Y = target.Y, Z = target.Z + half }, "the ground at the Palbox"
    end

    -- The walkable ground nearest to a Pal at its own place (up to 6 m above or below its feet), as a point where
    -- it stands; nil when there is none, or when it lies more than 6 m from the height of the base's ground
    -- (under the map, a cave below the base): then the Pal goes to the Palbox instead.
    local function nearGround(model, director, actor, at)
        local nav = find(NAV)
        if not nav then return nil end
        local capsule = actor.CapsuleComponent
        local half = valid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 0
        local spawn = director.SpawnTransform.Translation
        local base = {}
        if not nav:K2_ProjectPointToNavigation(model, { X = spawn.X, Y = spawn.Y, Z = spawn.Z }, base, nil, nil,
            { X = 50.0, Y = 50.0, Z = 600.0 }) or type(base.Z) ~= "number" then
            return nil
        end
        local feet = at.Z - half
        -- no walkable ground near it: under the map when it is far below the base's ground (to the Palbox); anywhere
        -- else it is at a place the navmesh does not cover (a tree on a ledge), which it walked to: left alone
        local lost = feet < base.Z - 600 and "none" or "away"
        local near = {}
        if not nav:K2_ProjectPointToNavigation(model, { X = at.X, Y = at.Y, Z = feet }, near, nil, nil,
            { X = 150.0, Y = 150.0, Z = 600.0 }) or type(near.Z) ~= "number" then
            return nil, lost
        end
        if math.abs(near.Z - base.Z) > 600 then return nil, lost end
        -- the floor is under its feet: it stands on something, and is left alone
        if near.Z < feet - 50 then return nil, "on top" end
        -- the floor is at its feet: nothing to set right
        if near.Z <= feet + 50 then return nil, "level" end
        return { X = near.X, Y = near.Y, Z = near.Z + half }, "under"
    end

    -- Does the Pal stand on walkable ground, and where is the floor of the Palbox spawn point under or over it?
    -- standing: navmesh within 60 cm of its feet, straight under it. floor: the navmesh at the height of the
    -- ground under the spawn point, at the Pal's own place (nil when the Pal is beside that floor).
    local function footing(model, director, actor, at)
        local nav = find(NAV)
        if not nav then return true, nil end
        local capsule = actor.CapsuleComponent
        local half = valid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 0
        local own = {}
        local standing = nav:K2_ProjectPointToNavigation(model, { X = at.X, Y = at.Y, Z = at.Z - half }, own, nil, nil,
            { X = 40.0, Y = 40.0, Z = 60.0 }) == true
        if standing then return true, nil end
        local spawn = director.SpawnTransform.Translation
        local ground = {}
        if not nav:K2_ProjectPointToNavigation(model, { X = spawn.X, Y = spawn.Y, Z = spawn.Z }, ground, nil, nil,
            { X = 50.0, Y = 50.0, Z = 600.0 }) or type(ground.Z) ~= "number" then
            return false, nil
        end
        local floor = {}
        if nav:K2_ProjectPointToNavigation(model, { X = at.X, Y = at.Y, Z = ground.Z }, floor, nil, nil,
            { X = 40.0, Y = 40.0, Z = 80.0 }) and type(floor.Z) == "number" then
            -- above the floor (standing on something) counts as standing: only a Pal under it is misplaced
            if at.Z - half >= floor.Z - 50 then return true, nil end
            return false, { X = at.X, Y = at.Y, Z = floor.Z + half }
        end
        return false, nil
    end

    local function idKey(id)
        local ok, k = pcall(function()
            local g = id.InstanceId or id
            return string.format("%d:%d:%d:%d", g.A, g.B, g.C, g.D)
        end)
        return ok and k or nil
    end

    -- Where each Pal the game counts as WORKING at a station has that station (assignment State 2, WorkingState 2):
    -- id key -> world location. Only stations whose place the game has cached; never a transport job, whose
    -- worker walks across the whole base, nor a tree (its place is not cached).
    local function stations(time)
        local out = {}
        for _, assign in ipairs(cached("PalWorkAssign", time)) do
            if valid(assign) and assign.State == 2 and assign.WorkingState == 2 then
                local work = assign:GetOuter()
                if valid(work) and not work:GetFullName():find("TransportItem", 1, true) then
                    local t = work.Transform
                    if valid(t) then
                        local cls = t:GetClass():GetFName():ToString()
                        local at
                        if cls == "PalWorkProgressTransformStatic" then at = t.Transform.Translation
                        elseif cls == "PalWorkProgressTransformMapObject" and t.bCached then at = t.TransformCache.Translation end
                        local k = idKey(assign.AssignedIndividualId)
                        if at and k and (at.X ~= 0 or at.Y ~= 0) then
                            out[k] = { X = at.X, Y = at.Y, Z = at.Z, name = work:GetFullName():match("^(%S+)") }
                        end
                    end
                end
            end
        end
        return out
    end

    -- Walkable ground next to a station, where the Pal stands; nil when there is none.
    local function besideStation(model, actor, station)
        local nav = find(NAV)
        if not nav then return nil end
        local ground = {}
        if not nav:K2_ProjectPointToNavigation(model, { X = station.X, Y = station.Y, Z = station.Z }, ground, nil, nil,
            { X = 300.0, Y = 300.0, Z = 600.0 }) or type(ground.Z) ~= "number" then
            return nil
        end
        local capsule = actor.CapsuleComponent
        local half = valid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 0
        return { X = ground.X, Y = ground.Y, Z = ground.Z + half }
    end

    local function rescueSweep(time)
        local bases = cached(BASE, time) -- first: the bases are the one list a sweep cannot do without
        local working = stations(time)
        for _, model in ipairs(bases) do
            local list, director = workers(model)
            local spawn = #list > 0 and director.SpawnTransform.Translation
            for _, w in ipairs(list) do
                local at = w.actor:K2_GetActorLocation()
                local action, onNavmesh = aiAction(w.actor)
                -- in the column of the Palbox spawn point, at any height: on the floor in the pile, or under it
                local atSpawn = math.sqrt((at.X - spawn.X) ^ 2 + (at.Y - spawn.Y) ^ 2) <= cfg.rescue.spawnRadius
                local idle, misplaced, floor = false, false, nil
                if atSpawn then
                    local actions = w.actor.ActionComponent
                    local kind = valid(actions) and actions:GetCurrentActionType(false) or nil
                    idle = R.isIdle(kind)
                    if not R.isDown(kind) then
                        local standing
                        standing, floor = footing(model, director, w.actor, at)
                        misplaced = not standing
                    end
                end
                local walking = R.isWalking(action)
                local stranded, below, under = false, nil, nil
                if misplaced then under = true end
                if onNavmesh == false and not misplaced then
                    local actions = w.actor.ActionComponent
                    if valid(actions) and not R.mayFloat(actions:GetCurrentActionType(false)) then
                        local where
                        below, where = nearGround(model, director, w.actor, at)
                        if where then under = where == "under" or where == "none" end -- nil: could not be told
                        stranded = not walking and under == true
                    end
                end
                -- under a floor or under the map: nothing in the game frees it, so it is moved sooner
                local buried = misplaced or stranded
                local waited = buried and math.min(cfg.rescue.buriedSeconds, cfg.rescue.stuckSeconds) or cfg.rescue.stuckSeconds
                local station = w.id and working[idKey(w.id)] or nil
                local remote = station ~= nil and math.sqrt((at.X - station.X) ^ 2 + (at.Y - station.Y) ^ 2 + (at.Z - station.Z) ^ 2) > cfg.rescue.remoteDistance
                local verdict = R.observe(tracker, cfg.rescue, time, w.key,
                    { x = at.X, y = at.Y, z = at.Z, walking = walking, onNavmesh = onNavmesh, atSpawn = atSpawn, idle = idle,
                      working = R.isWorking(action), misplaced = misplaced, stranded = stranded, remote = remote, buried = buried,
                      below = under })
                if verdict == "ground" and stranded and not atSpawn then floor = below end
                local beside = verdict == "station" and besideStation(model, w.actor, station) or nil
                if verdict == "station" and beside then
                    local moved = w.actor:K2_SetActorLocation(beside, false, {}, true)
                    F.rescued = F.rescued + 1
                    log(string.format("Rescue: %s worked %s from %.0f m away for %d s, at (%.0f, %.0f, %.0f); %s beside it (%.0f, %.0f, %.0f)",
                        w.kind, tostring(station.name), math.sqrt((at.X - station.X) ^ 2 + (at.Y - station.Y) ^ 2) / 100,
                        waited, at.X, at.Y, at.Z, moved and "moved" or "the game refused the move",
                        beside.X, beside.Y, beside.Z))
                elseif verdict == "station" then
                    -- nothing walkable beside the station: leave the Pal where it is
                elseif verdict == "ground" and floor then
                    -- Only its height changes: it keeps its place and what it is doing.
                    local moved = w.actor:K2_SetActorLocation(floor, false, {}, true)
                    F.rescued = F.rescued + 1
                    log(string.format("Rescue: %s stood still for %d s off the ground %s (%s) at (%.0f, %.0f, %.0f); %s on the ground where it was (%.0f, %.0f, %.0f)",
                        w.kind, waited, atSpawn and "at the Palbox spawn point" or "at its work",
                        tostring(action), at.X, at.Y, at.Z,
                        moved and "set" or "the game refused to set it", floor.X, floor.Y, floor.Z))
                elseif verdict == "rescue" or verdict == "ground" then
                    local to, where = landing(model, director, w.actor)
                    local moved = w.actor:K2_SetActorLocation(to, false, {}, true)
                    F.rescued = F.rescued + 1
                    local why = (walking and onNavmesh == false) and "off the walkable ground while walking"
                        or (verdict == "ground" and atSpawn) and "off the ground at the Palbox spawn point"
                        or verdict == "ground" and "off the ground at its work, with no floor near it"
                        or "in the pile at the Palbox spawn point"
                    log(string.format("Rescue: %s stood still for %d s %s (%s) at (%.0f, %.0f, %.0f); %s to %s (%.0f, %.0f, %.0f)",
                        w.kind, waited, why, tostring(action), at.X, at.Y, at.Z,
                        moved and "moved" or "the game refused the move", where, to.X, to.Y, to.Z))
                elseif verdict == "gave-up" then
                    log(string.format("Rescue: %s is trapped again after %d rescues in %d s; left alone for %d min",
                        w.kind, cfg.rescue.maxPerWindow, cfg.rescue.windowSeconds, cfg.rescue.restSeconds // 60))
                end
            end
        end
        R.forget(tracker, time)
    end

    local function bedSweep(time)
        local spotClass
        for _, bed in ipairs(cached(BED, time)) do
            local key = bed:GetFullName()
            local obs, actor, spot
            local handle = bed:GetSleepingHandle()
            if valid(handle) then
                actor = handle:TryGetIndividualActor()
                local bedActor = bed:GetActor()
                if valid(actor) and valid(bedActor) then
                    spotClass = spotClass or find(BED_SPOT)
                    spot = spotClass and bedActor:GetComponentByClass(spotClass)
                    local actions = actor.ActionComponent
                    if valid(spot) and valid(actions) then
                        local capsule = actor.CapsuleComponent
                        local half = valid(capsule) and capsule:GetScaledCapsuleHalfHeight() or 0
                        obs = {
                            sleeper = actor:GetFullName(),
                            sleeping = actions:GetCurrentActionType(false) == SLEEP,
                            far = R.farFromBed(cfg.bedSnap, point(spot:K2_GetComponentLocation()),
                                point(actor:K2_GetActorLocation()), half),
                        }
                    end
                end
            end
            local verdict = R.bed(beds, cfg.bedSnap, key, obs)
            if verdict == "snap" then
                -- The game's own call: it lays the Pal on this transform, on the server and on every client.
                local t = spot:K2_GetComponentToWorld()
                actor:FixSleepingLocation_ToAll({
                    Rotation = { X = t.Rotation.X, Y = t.Rotation.Y, Z = t.Rotation.Z, W = t.Rotation.W },
                    Translation = { X = t.Translation.X, Y = t.Translation.Y, Z = t.Translation.Z },
                    Scale3D = { X = 1.0, Y = 1.0, Z = 1.0 },
                })
                F.snapped = F.snapped + 1
                log(string.format("Bed snap: %s slept %s from its bed; laid on the bed at (%.0f, %.0f, %.0f)",
                    (kindOf(actor)), metres(obs.far), t.Translation.X, t.Translation.Y, t.Translation.Z))
            elseif verdict == "gave-up" then
                log(string.format("Bed snap: %s is still %s from its bed after %d tries; left alone",
                    (kindOf(actor)), metres(obs.far), cfg.bedSnap.maxTries))
            end
        end
    end

    -- The fixes act only where the game is decided: a dedicated server, or the host. Known once a base exists.
    local function hasAuthority(time)
        if authority ~= nil then return authority end
        local base = cached(BASE, time)[1]
        local kismet = find(KISMET)
        if not base or not kismet then return nil end
        authority = kismet:IsServer(base) == true
        log(authority and "Pal fixes: this is the server, watching the bases"
            or "Pal fixes: this is a client of a server; the fixes belong on the server and stay idle here")
        return authority
    end

    function F.sweep()
        local time = now()
        searched = false
        local go = hasAuthority(time)
        if not go then return go end
        if cfg.rescue.enabled then rescueSweep(time) end
        if cfg.bedSnap.enabled then bedSweep(time) end
        if not announced then
            announced = true
            log(string.format("Pal fixes: first sweep done (rescue %s, bed snap %s, every %d s)",
                cfg.rescue.enabled and "on" or "off", cfg.bedSnap.enabled and "on" or "off", cfg.sweepSeconds))
        end
        return true
    end

    function F.start()
        if not (cfg.rescue.enabled or cfg.bedSnap.enabled) then return false end
        E.every(cfg.sweepSeconds * 1000, F.sweep)
        return true
    end

    return F
end
