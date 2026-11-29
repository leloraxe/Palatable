# Palatable

Small gameplay tweaks that make Palworld go down easier. A sibling of
Palished: Palished polishes the interface, Palatable smooths how the game plays.

**Not released yet.** Nothing here has been published or packaged.

## What this build does

Two fixes for the Pals of a base, and one optional change. They act on the server: a dedicated server,
or the host of a solo or co-op game. Players who join need nothing.

- **Trapped Pals are freed.** When a server restarts, every Pal of a base
  appears at the Palbox in the same instant, and some are pushed under the
  floor or under the ground, where they stay. A base Pal that is walking
  somewhere, stands off the walkable ground and has not moved for 45 seconds
  is put back on the ground at its Palbox. So is a Pal left doing nothing in
  the pile at the Palbox, a few metres aside.
- **A Pal sleeps in its bed.** A bed can count a Pal as its sleeper while that
  Pal sleeps somewhere else. The Pal is laid on its bed, with the call the
  game itself uses to lay a Pal down.

- **Pouches give a full row (off by default).** Each inventory pouch adds 6
  slots to the player's inventory instead of 3. It is one way: the game never
  takes a slot back, so bigger inventories stay if you turn it off later. Make
  a backup of the world before you turn it on in `config.lua`.

Settings are in `config.lua`; each change has its own switch. What the mod does is
written to `palatable.log` beside it.

## Install

Copy the `Palatable` folder (with `enabled.txt`, `config.lua` and `Scripts`)
into `Pal/Binaries/Win64/ue4ss/Mods` of the server, then restart it. It needs
a UE4SS build that has `LoopInGameThreadWithDelay`.

## What is planned

- **Chest memory.** A chest remembers the materials that belong in it, so the
  game's own quick stack still brings them back when the chest holds none.
- **Less waiting.** Two short animations are skipped while their action is kept.

Every change goes through the game's own calls: Palatable creates no item
and edits no save.

## Share your experience

Comments, stories from your own bases and bug reports will be very welcome once
the mod has its pages. They are not open yet; this section will link them.

## Credits and permissions

Made with OpenAI Codex and Claude under lelorax's direction. Unofficial Palworld
mod, not affiliated with Pocketpair. All rights reserved; see
[LICENSE.txt](LICENSE.txt).
