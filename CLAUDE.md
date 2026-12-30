# CLAUDE.md

This file provides guidance to Claude Code (claude.ai/code) when working with code in this repository.

**[AGENTS.md](AGENTS.md) is the deep reference and takes precedence over this file.** It is a 600-line
record of bugs that were expensive to find — DFHack API traps, game-stability settings, worldgen
constraints, and field names verified against a live fort. Section 6 in particular is not optional
reading before touching any Lua. This file is the orientation; that one is the map of the minefield.

---

## Commands

```bash
./tests/run_all.sh                  # everything that does not need the game: syntax + all suites
./start_antfarm.sh                  # ONE BUTTON: world if needed, embark or continue, dashboard, play
./start_antfarm.sh --menu           # the individual pieces
./start_antfarm.sh --status         # what is running right now

python3.12 -m venv .venv
.venv/bin/python -m pip install -r requirements.txt

lua tests/test_antfarm_ui.lua       # one Lua suite
.venv/bin/python -m tests.test_engine                       # one Python suite
.venv/bin/python -m unittest tests.test_engine -k probe     # filter within a suite
.venv/bin/python -m unittest tests.test_engine.Claims.test_release_frees_the_viewer

luac -p game/hack/scripts/antfarm_ui.lua                    # Lua syntax only
.venv/bin/python -m compileall -q antfarm/                  # Python syntax only
```

The runtime imports only `textual` and `rich` directly. `requirements.txt` pins them and the
resolved transitive packages for Python 3.12 so the launcher and CI use the same environment.
Tests are plain `unittest` and hand-rolled Lua assertions; no test framework or linter is needed.

### Driving a live fortress

`tools/headless.sh` plays whole forts without a window or sound, in copies outside `game/`, at up to
ten times the usual speed. **Judge a change to the bot by the forts it plays, not only by the tests**:
nearly every fault fixed so far was invisible until a fort had run for a year or two.

```bash
tools/headless.sh new 1                      # fresh world, embarks and builds by itself
tools/headless.sh watch 1                    # population, idle, dead, drink, food, plan step
tools/headless.sh cmd 1 antfarm_checklist    # any DFHack command, against that game
tools/headless.sh restart 1                  # save, then go on with the current scripts
tools/headless.sh stop all
```

`sync` alone is not always enough: a changed module is reloaded, but the server's loop and the build
plan's timer keep the code they started with until `restart`.

The visible game can be driven the same way:

```bash
cd game && nohup ./dfhack &                  # launch
./dfhack-run antfarm_checklist               # can this fort survive? (read-only)
./dfhack-run antfarm_ui status               # any DFHack command, against the running game
./dfhack-run lua 'print(dfhack.gui.getCurFocus(true))'
./df -gen 1 RANDOM TOLKIEN_EPIC_MEDIUM       # generate a world, no keyboard needed
```

Script `print()` output lands in `game/stderr.log`, **not** the terminal. Note that
`./dfhack-run` prints ANSI escapes; strip them before parsing.

For an aggregate-only live capture, follow [docs/LIVE-SMOKE.md](docs/LIVE-SMOKE.md).
It requires a copied disposable fortress with the exact `.antfarm-disposable-save`
marker, and both `--confirm-disposable` and `--confirm-loaded-save` flags:

```bash
python3 tools/live_smoke.py --df-dir "/absolute/path/to/Dwarf Fortress" \
  --region region_smoke --confirm-disposable --confirm-loaded-save
```

The DFHack game must already be running with that copied region loaded. This
probe calls only `antfarm_orders.audit()`, `antfarm_quarters.report()` and
`antfarm_checklist.report()`; it never invokes the command-line repair or
construction verbs. It is not part of CI.

**Never point the test suites at `game/`.** They write a fake state file and send commands, and a
running fortress will execute them. `tests/test_engine.py` and `test_wire.py` set `ANTFARM_DF_DIR`
to a scratch directory for exactly this reason.

---

## Architecture

Two processes that share nothing but a directory of files.

```
game/  (Dwarf Fortress + DFHack, Lua)          antfarm/  (Python)
  antfarm_server.lua   the bridge   ──state──►   client.py    transport
  antfarm_ui.lua       watchdog     ◄──cmds───   engine.py    Director AI
  antfarm_blueprint.lua  build                   tui.py / twitch.py
  antfarm_embark.lua   site picker
  antfarm_common.lua   shared counts: citizens, usable goods, threats
  antfarm_lever.lua    links the gates; lockdown and release
  antfarm_rescue.lua   rejoins a split fort, claims goods, ends feuds
  antfarm_autoslab.lua coffins, slabs, memorials
  antfarm_nobles.lua   appointments
  antfarm_locations.lua zones/temples
  antfarm_orders.lua   order reaper
  antfarm_metals.lua   vein survey
  antfarm_trade.lua    depot/caravan
  antfarm_defence.lua  traps/guards
  antfarm_quarters.lua bedrooms; queues workshop furniture orders, counts
                        outstanding orders, and only schedules bed construction
                        when a free finished BED item exists
  antfarm_military.lua squads/training; asks antfarm_ui's military-screen
                        driver for a squad when below target
  antfarm_mood.lua     strange moods: demands, unforbid, missing workshop,
                        butcher for parts/leather, production orders,
                        opt-in last-resort createitem
  antfarm_sustenance.lua food/drink/labour
  antfarm_checklist.lua fort viability
  antfarm_autostart.lua title -> playing
```

**Transport** (`antfarm/client.py` ⟷ `antfarm_server.lua`): `game/antfarm_state.json` is rewritten
atomically every 200ms; commands go the other way as **one file per command** in
`game/antfarm_cmd/`, tmp-then-renamed, drained in lexical filename order. A single shared command
file cannot work — the once-a-second heartbeat overwrites anything queued within one tick. A TCP
path exists but files are the supported default (AGENTS.md 6.1.7: the luasocket `accept()` path has
segfaulted DF).

### Who decides what

This split is the thing worth internalising, and it has moved:

- **Lua owns anything needing frame timing or the UI.** Popup and viewscreen dismissal, pause
  classification, auto-unpause, camera restore, build gating. It has to: `pause_state = false` does
  nothing while a popup is queued, so unpausing *requires* clearing the popup first, from inside the
  game.
- **Python owns scoring and presentation.** Interest scores, camera target choice, the dashboard,
  chat. It reads state and sends verbs; it does not reason about screens.
- **Standing fortress automation is neither** — it lives in
  `game/dfhack-config/init/onMapLoad.init`, declarative, applied by DFHack on every load.
  `AntfarmEngine.execute_initial_payloads()` is only for things that depend on this being a
  *streamed* session. Duplicating init commands in Python double-registers the `repeat` jobs.

`antfarm_server.lua` drives the other Lua scripts via `reqscript` (module mode — it does not
re-run their CLI) and folds their reports into the state file. Adding a subsystem means: a module
with `tick()`/`report()`, a `reqscript` in the server's poll, and a key in `collect_state()`.

The state snapshot's `subsystems.health` map is the health contract for those projections:
each reporter publishes a report status and the age of its last successful report, while tick
exceptions are reported separately. The TUI flags missing, failing and stale reports; a zero or
absent subsystem value must never be interpreted as proof that the automation module is healthy.

### The watchdog (`antfarm_ui.lua`)

The single most load-bearing component, because the thing that stops an unattended fort is a dialog
box. Much of it is ported from [df-ai](https://github.com/BenLubar/df-ai) (`pause.cpp`, `ai.cpp`) —
read AGENTS.md 6.7.2 before reinventing any of it. Two mechanisms, because DF has two: popups in
`world.status.popups` are drawn *inside* the map view (so a screen-type check never finds them) and
clear with `CLOSE_MEGA_ANNOUNCEMENT`; real viewscreens get an escalating `LEAVESCREEN` ladder.

Three invariants:

- **Never send a key to a parentless screen.** `LEAVESCREEN` on `viewscreen_dwarfmodest` opens the
  abandon menu; `screen.dismiss` on a root screen exits DF immediately.
- **Never dismiss the world-setup screens** (title, load, embark, worldgen) — the operator is using
  them. Viewscreen dismissal is additionally gated on a client actually driving the fort.
- **Verify the screen before every keystroke.** `start_driver()` is the coroutine primitive for
  multi-step UI (a port of df-ai's `ExclusiveCallback`); blind keystrokes corrupt forts.

### Starting a fort (`antfarm_autostart.lua`)

`./start_antfarm.sh` with no arguments is the whole startup: generate a world with
`TOLKIEN_EPIC_MEDIUM` if there is none, continue an existing fort or embark a new
one, open the dashboard, and begin playing. The shell decides only *what* is on
disk (`world.sav` = a fort to continue, `world.dat` alone = a world needing an
embark); `antfarm_autostart` drives the screens.

The launcher never chooses the first filesystem glob match when multiple save
regions exist. It fails closed. Set `ANTFARM_REGION=regionN` to choose an
existing fortress explicitly through `+load-save`. A generated `world.dat`
among multiple candidates still requires manual selection from DF's **Start
Playing** list: DFHack's `load-save` does not load inactive worlds, and the
current title-screen driver does not select that list by folder name.

It is a screen-driven stepper, not a fixed script: each poll looks at what is on
screen and does the one thing that screen needs, so an unbounded wait (DF
advancing world history) needs no sleep guesses. The sequence was mapped against a
live 0.47 title screen — see the comment block in the file for the exact
viewscreens and fields.

Two things it must keep doing:

* **Dismiss the arrival text.** An unattended embark sat on that textviewer
  indefinitely. `antfarm_ui` can clear a textviewer, but its screen dismissal is
  armed only while a client is driving a fort, and at embark time there is no fort.
* **Start the build.** Reaching `dwarfmodest` is not playing; it anchors the
  blueprint and turns auto mode on, because the Python engine's autobuild
  heuristic reads a build plan that a brand-new embark has not got yet.

### Survival is never gated (`antfarm_sustenance.lua`)

Dreamfort's order assumes a player who will notice the fort has no booze and fix
it by hand. Unattended, nobody does: a live fort reached twelve drinks with no
still, no kitchen and no farm plot, because all three sit behind a dig gate held
by a two-pick bottleneck. `antfarm_sustenance` places them regardless of build
step, sites a ground-only gathering zone on the densest shrubs, and caps
tool-limited labours to the tools that exist so autolabor stops parking dwarves on
mining jobs they have no pick for. `docs/FORT-CHECKLIST.md` has the full list of
what a fort needs and the priority-order problem that is still open.

### The guided build (`antfarm_blueprint.lua`)

A 22-step state machine over DFHack's Dreamfort blueprints, persisted to `game/antfarm_plan.json`.
Each step declares a gate (`dig` / `build` / `none`) scoped **to its own level, not the whole fort** —
gating on the whole excavation starved a live fort of booze (AGENTS.md 6.9). Dreamfort's underground
levels are not independently placeable; only surface, farming and industry are free choices.

Steps are verified against quickfort's own output, because quickfort reports success having touched
nothing. While a gate is shut the plan digs again what DF dropped (damp stone), and lets a later step
whose own gate is open go first when a third of the fort is idle; finished steps are gone over every
ten minutes for buildings that got lost. A step that does no work is retried and then recorded as a warning rather than silently
skipped. `docs/fortress-build.md` has the full design.

---

## Testing without the game

`tests/df_stub.lua` is a fake `df`/`dfhack`: a viewscreen stack you can push screens onto, a popup
queue, an announcement log with `d_init` flags, a sparse map you can write geology columns into, and
a `gui.simulateInput` that records every key. That is what makes it possible to assert *which key*
the watchdog pressed at a cavern popup. **Extend the stub rather than reaching for a mock.**

The stub deliberately reproduces three real failure shapes, because each one was a bug the tests
originally missed (AGENTS.md 6.7.3):

- `w.async_keys = true` — keys are **queued**, applied on a later frame. Code that checks whether a
  screen closed in the same call reads the pre-keystroke screen.
- `region_map[x][y]` **raises**, as it does in DF. The y index is `region_map[x]:_displace(y)`.
- `utils.listpairs(nil)` **errors**, so a wrong field name fails a test instead of only failing live.

`tests/test_wire.py` generates command files with the real Python client and parses them with the
real Lua reader. Add a case there for any new command verb — both halves must agree, and they have
silently disagreed before (a stripped trailing space made every nickname *clear* a no-op).

---

## Things that will bite

- **DF vectors are 0-indexed.** In the live game DFHack's `ipairs()` does start at 0
  (measured on 0.47.05-r8), but on `tests/df_stub.lua` vectors under the system Lua it
  starts at 1 and silently skips element 0. Use `for i = 0, #vec - 1` so the tests and
  the game see the same elements.
- **`dfhack.timeout` has no real-time unit.** Only `frames`, `ticks`, `days`, `months`, `years`.
  Use **`frames`**, not `ticks`, for anything that must run while paused — the bridge, auto-unpause
  and the dashboard all must. Gate the actual work on `dfhack.getTickCount()` for a steady cadence.
- **Prefer `dfhack.units.*` over raw flag access.** `unit.flags1.dead` does not exist in this build
  and raised from inside the state serialiser, silently killing the whole bridge.
- **`pgrep -f` matches its own command line.** It has produced false "it's running" readings here
  more than once. Match the process name, or the interpreter's argv.
- **Raws are CP437**, not UTF-8. Read and write `game/data/init/*` and `game/raw/*` with that
  encoding or accented text is corrupted.
- **`game/data/init/` settings are load-bearing for stability.** `[TEMPERATURE:YES]` and
  `[PRINT_MODE:2D]` are not preferences — changing either crashes or hangs the game. AGENTS.md 6.2
  has the reasoning; verify before trusting any claim there, including that one.
- **Seed stockpiles must have `max_barrels = 0`.** Farmers haul the entire barrel across the fort for
  one seed, cancelling all other planting jobs with `Item inaccessible` (AGENTS.md 6.10).
- **Soap cannot be purchased from caravans.** It must be produced locally; `ban-cooking tallow` in
  `onMapLoad.init` is required so cooks do not eat the fat needed for soap (AGENTS.md 6.12).
- **Werebeasts smash normal doors.** They transform on the full moon (10th/11th) and are Level-2 building
  destroyers. Isolate suspects behind raising drawbridges, not doors (AGENTS.md 6.13).
- **Wagon roads must be 3-wide paved stone (`b-o-r`).** Dirt corridors sprout trees that block foreign
  trade wagons within 1–2 years (AGENTS.md 6.15).
- **Fortifications must be roofed with an overhang.** Constructed fortifications lack roofs; climbing
  invaders clamber directly over unroofed walls into the fort (AGENTS.md 6.20).
- **Wild animal training decays.** Captured war beasts revert to wild unless continually re-trained or
  bred to produce permanently domesticated offspring (AGENTS.md 6.21).
- **Stepladders get stolen.** Herbalists picking fruit in trees get stranded when haulers steal their
  ladder; gather ground fruit only to avoid starvation (AGENTS.md 6.22).
- **Marksdwarves require quivers.** Without a quiver (`ITEM_QUIVER`), dwarves cannot equip bolts and
  charge into melee with their crossbows as clubs (AGENTS.md 6.24).
- **Set military backpacks to 0.** Soldiers stash rations that rot inside barracks and bedrooms, creating
  miasma clouds and chronic stress (AGENTS.md 6.25).
- **Hospital patients drink water, not booze.** Patients refuse alcohol and die of thirst unless clean
  water is delivered in buckets; stagnant pool water causes 100% wound infection (AGENTS.md 6.26).
- **Never sell wooden containers to Elves.** Offering the wooden bin or barrel itself offends the Elves
  and triggers trade abandonment and war (AGENTS.md 6.27).
- **Magma buildings require melting point ≥ 12,000 °U.** Non-magma-safe stone melts instantly upon contact
  with magma, destroying the workshop and flooding the room (AGENTS.md 6.29).

- **Conjuring is the operator's call, never the code's.** `antfarm_mood` creates items only when
  `dfhack-config/antfarm_mood.json` has `createitem_last_resort: true` (`antfarm_mood createitem on`)
  *and* the mood has under `createitem_below_ticks` (default 12000, ~10 days) left. Default off: it is
  a cheat on stream. When it fires it picks the cheapest acceptable material and announces in game.
  Body parts are never conjured; butchering covers them.
- **Never butcher a pet, a trained war/hunting animal, or the last of a sex.** `pick_for_slaughter`
  prefers an animal autobutcher already marked; the live fix was a butcher's workshop, not a mark.

- **There is no `CRAFTS` item type.** `df.item_type.CRAFTS` is nil in this build; a craft job yields
  figurines, rings, scepters and so on, so count them as a list (`antfarm_trade.CRAFT_TYPES`).
- **The embark loadout is a community preset.** `antfarm_autostart.PROFILE_TITLE` names one from
  `data/init/embark_profiles.txt`. Pick from those rather than writing a new one.

- **A sidebar menu stops the game clock.** `pause_state` reads false while the map's sidebar is in a
  query or link menu, and time does not pass. A failed quickfort query can leave one open; `antfarm_ui`
  closes it. Read `cur_year_tick` to tell whether the game is really running.
- **`quickfort run` query steps are not safe to repeat.** A second pass over stockpiles it already
  configured fails. Retries are bounded, and manager orders import once per step.

- **Never write `manager_order.status` bits.** Forcing `validated`/`active` to make work
  orders issue segfaulted DF silently — no error, no core, nothing in the log (AGENTS.md 6.1.12).
  Read them; never write them.
- **A plan belongs to one fort.** `antfarm_plan.json` is stamped with the fort's identity and
  discarded when it does not match. `site_id` alone is not enough: two forts embarked without a
  save in between share one.
- **Furniture must be made before it can be placed.** `constructBuilding` for a bed or chair needs
  the item to exist; without it DF cancels the job and the building quietly disappears.

`config/` and `state/` hold operator data and are gitignored; `antfarm/` is code only.
