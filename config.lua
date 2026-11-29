-- Palatable settings. Delete a line to get its default back; a value of the wrong kind is refused and logged.
return {
    sweepSeconds = 5,         -- how often the bases are looked at

    -- A base Pal that is walking somewhere, stands off the walkable ground (under a floor, under the ground)
    -- and has not moved is trapped: it is put back at its Palbox. So is a Pal left in the pile at the Palbox.
    rescue = {
        enabled = true,
        stuckSeconds = 45,    -- how long it must stand still, while walking, before it is moved
                              -- (the game's own unstick takes about 20 s and gets the first try)
        cooldownSeconds = 120, -- the same Pal is not moved again before this
        maxPerWindow = 3,     -- after this many rescues of one Pal in windowSeconds, it is left alone
        windowSeconds = 600,
        restSeconds = 3600,   -- after that, it is left alone this long
        spawnRadius = 250,    -- cm around the Palbox spawn point: a Pal that stays there doing nothing, in the
                              -- pile where every Pal of the base appears, is put down a few metres aside
        spreadRadius = 600,   -- cm around the Palbox spawn point where a moved Pal is put down
        remoteDistance = 1500, -- cm; a Pal the game counts as working at a station further than this is put beside it
        buriedSeconds = 10,   -- a Pal under a floor or under the map is moved after this many seconds instead
    },

    -- A Pal that a bed counts as its sleeper, but that sleeps somewhere else, is laid on that bed.
    bedSnap = {
        enabled = true,
        distance = 150,       -- cm from the bed beyond which the Pal is "not in its bed"
    },

    -- Each inventory pouch gives a full row of 6 slots instead of 3. OFF unless you turn it on, because it is
    -- ONE WAY: the game never takes a slot back, so the bigger inventories stay if you turn this off or remove
    -- the mod later. Make a backup of the world before the first start with it on.
    pouches = {
        enabled = false,
        slots = 6,            -- 3 to 6
    },
}
