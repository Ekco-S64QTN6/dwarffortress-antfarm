# Remaining work

Updated 2026-12-29 after playing forts headlessly for years of game time. See
[`FORT-CHECKLIST.md`](FORT-CHECKLIST.md) for what a fort needs and how to check it
with one command, and [`REVIEW-2026-10-31.md`](REVIEW-2026-10-31.md) for the
finding-by-finding review of the earlier report.

---

## 0. What kills an unattended fort (2026-12-29)

Found by playing forts from embark with `tools/headless.sh`, not by reading code. Every row was
seen in a running fort and is now handled there without help.

| What happened | What the bot does now |
| :-- | :-- |
| No order was ever validated: DF looks officers up in `assignments_by_type`, which it only fills on loading a save | `antfarm_nobles` registers every appointment there; manager and bookkeeper get an office of their own |
| A stockpile over an undug stair tile split the fort in two; seven starved beside a full larder | `antfarm_blueprint` keeps the shaft clear, `antfarm_rescue` compares where dwarves and stores are and reopens the way |
| Damp stone under a pond: DF dropped three designations and 100 behind them waited for ever | While a dig gate is shut, the level's blueprint is applied again wherever no water would come in |
| Buildings lost to a cancelled job or a stockpile were never placed again (roof, walls, doors) | Finished steps are dry-run every ten minutes and touched up |
| **None of Dreamfort's quantum stockpiles worked**: a player assigns their minecarts by hand. Workshops clogged with finished goods, 33 of 37 dwarves idle | `antfarm_blueprint` puts a free minecart on every route without one; idle fell to under 5 within days |
| Not one usable log in the first summer, with 1,600 trees standing: nobody marks a tree after the building site is cleared, and `autochop` reads its switch only when a map loads | `antfarm_sustenance` marks the nearest reachable trees outside the fort when logs run low |
| Two mason's workshops for 200 doors, tables and coffins | Another one goes up while stone work piles up and hands are idle |
| Dwarf Fortress crashed when a build stood still for 15 minutes: the clean-up freed each job of the list it was walking, and would have thrown away every door waiting for a mason | The sites stay, and after a second full wait the plan goes on; `cancel_stuck` collects first |
| A fort at step 15 stood at step 1 with no anchor after a restart: asked on the loading screen, the bot took the fort's name off its plan and then threw it out as a stranger's | Without a map nothing is kept; changing forts reads the plan in that save |
| No fort ever had a temple: the guildhall rooms lost their meeting flag together with the field around the wagon, and only a meeting area can become one | The rooms keep it; two last steps, `/guildhall4` and `/guildhall3`, name and furnish a temple and a library |
| No animal was ever put on a pasture or a nest box: grazers starved, no wool, no eggs, and `autonestbox` needs one animal assigned before it does anything | `antfarm_locations` puts grazers out to grass, and shows `autonestbox` how with the first hen if there is no grazer |
| One weaver, one mason and one carpenter for 64 dwarves | Trades follow the population and the number of workshops with work waiting |
| One builder for 140 walls while a third of the fort was idle | Builders follow the number of waiting walls; the next step whose gate is open goes first |
| 0 drink in summer: the still waits behind a dig gate, and standing orders swallowed the emergency ones | An emergency still, and one-time orders counted on their own |
| Fighters lay in bed for good for want of a bandage | Thread, cloth and plant processing on demand; cloth on the shopping list |
| A brawl turned lethal and never ended: 19 dwarves ran for two months and died of thirst | A fight between citizens is ended after half a day if deadly, two days if not; never one with a berserk dwarf |
| Whoever was outside when the gates closed stayed outside; Dreamfort's "Siege" alert had no area | `antfarm_lever` draws the area (all below ground, and the levers) and sounds the alert while the danger lasts |
| Gates closed on a raid and stayed closed | They open again when the enemy is gone; traps stand in front of the gate, with a lane for wagons |
| Ghosts, because nobody was buried | Stone coffins and blank slabs on stock, memorials for whoever cannot be buried |

### Still open

1. **Stress in an old fort.** A fort that lost people early carries it for years: injuries, trauma,
   dead friends and ghosts, then tantrums, then more dead. A fort that never starved has none of it
   (median stress -188 after half a year, against 1,900 and 8,600). Nothing yet helps a dwarf who is already
   haggard; ending fights and burying the dead only stops it from getting worse.
2. **Rooms.** Dreamfort's query blueprints run before the furniture stands and are not repeated.
   Offices and bedrooms have their own module; dining room, tombs and barracks do not.
3. **Wasted orders:** gem cutting without gems, meals without ingredients, slabs waiting in a shop
   somebody else needs.
4. **Not yet seen live:** buying barrels and cloth from a caravan, farm plots on the surface, moving on
   after a second full wait, `/guildhall3` (dry run only).
5. **Two bundled repairs fail when they find something to repair:** `fix/empty-wheelbarrows` and
   `fix/general-strike` call things this DFHack does not have (`getReadableDescription`,
   `building_item_role_type`), so a stone stuck in a wheelbarrow stays there.
6. From the older list: justice (3.3), targeted mining (3.4), the arbiter (3.7).

---

## 0a. Sessions of 2026-10-31 and 11-01

### Fixed and verified on a live fort

| Thing | Evidence |
| :-- | :-- |
| **One-button startup** | `./start_antfarm.sh` took a cold machine to a playing fort in under 45s: world detect → DF window → dashboard → embark → build running |
| **Title→embark automation** | `antfarm_autostart.lua`; sequence mapped against a live 0.47 title screen, not guessed |
| **The arrival text** | An unattended embark sat on that textviewer indefinitely; now dismissed within a poll |
| **Embark on an occupied tile** | The scanner ranked a previous fort's own tile best, pressed `e` (which DF silently ignores) and logged "embarked." Now 4006 occupied tiles are rejected and the keypress is verified on a later frame |
| **Plan outliving its fort** | `antfarm_plan.json` is stamped with a fort identity and discarded on mismatch. A fresh 7-dwarf embark had been reporting "step 15/22, surface z=62" with its dwarves on z=63 of another map |
| **`site_id` is not a fort identity** | Two forts embarked without a save in between both came out id 460 ("Lemisber", "Odrozzas"). Identity now includes the embark origin and name |
| **A string in the z-level table** | `farming_mode` was stored in `levels`, which feeds `fort_zlevels()` (gate scans) and the `%d` status printer. Both broke; it lives on the plan now |
| **Six scripts using v50 APIs** | `fix/stuck-worship`, `fix/engravings`, `fix/stuck-squad`, `antfarm_autoslab`, `justice`, `allneeds` all raised on every run. Fixed and each verified by actually running it |
| **The stub was more permissive than the game** | It offered `getReadableName`, which 0.47 lacks — so autoslab's tests passed while the live fort raised. Removed; `isGhost` added |
| **Survival gated behind digging** | `antfarm_sustenance.lua`: still/kitchen/farmer's workshop placed regardless of build step, ground-only gathering zone on the densest shrubs, tool-limited labours capped to tools on hand |
| **Dwarves in the rain** | `antfarm_locations` now takes a bare dug indoor room as a meeting area when there is no dining furniture yet |
| **The fort checklist** | `antfarm_checklist.lua`: 19 read-only checks in five groups. First run found 2 critical failures and 4 gaps that had been invisible |

### Known gaps and live-validation work

1. **Furniture-order / bed-placement safety — implemented in PR #14; offline CI
   passed, live-fort behavior not yet verified.** `antfarm_quarters` omits the
   invalid `"material":"INORGANIC"` category field. It submits
   `__reduce_amount=true`; the vendored DFHack 0.47 `workorder.lua` matcher
   subtracts `amount_left` from equivalent open orders before creating only any
   remainder. The target is reported as submitted only when
   `dfhack.run_command()` returns `CR_OK`. Bed construction requires a free,
   finished `df.item_type.BED`; logs alone are not treated as finished beds.
   Accessory furniture is queued independently of the bed shortfall. Tick order
   submits workshop targets before scheduling bed construction, and status text
   says "queued" rather than claiming completed buildings. The 17-case quarters
   Lua suite and full no-game CI pass. Manager validation, actual item production,
   room ownership/extents and completed bedroom quality still need checking on a
   disposable live fort.
2. **Work orders were not issuing at all — cause found 2026-12-29.** 61 manager orders, every one
   `status.validated = false`. The manager had been appointed by script, and DF only knows an officer
   it finds in `historical_entity.assignments_by_type`, a table it fills when a save is loaded. That
   is why the same setup worked in one fort (loaded from a save) and not in the next. See AGENTS.md
   6.1.12. `antfarm_orders audit` (read-only) shows how many orders are validated and whether the
   manager has the office DF asks for from 20 citizens on. **An audit taken while paused, or right
   after an import, shows every order unvalidated; that is not a fault.**
3. **I crashed the fort chasing that.** Writing `status.validated`/`status.active`
   across the order list segfaulted DF silently — no error, no core, nothing in
   the log. Recorded as AGENTS.md 6.1.12: read those bits, never write them. The
   fort autosaved first and was recoverable.
4. **`frequency = Daily`** on the brew orders is worth checking — a daily order
   issues a limited batch per day, which on a young fort may simply be too slow.
5. **DFHack's load screen cannot be driven.** `dfhack/lua/load_screen` replaces the
   vanilla `viewscreen_loadgamest`, and `antfarm_autostart` has no handler for it —
   it sat there logging "DFHack is loading the save" indefinitely. The launcher now
   avoids the screen entirely by passing `+load-save <region>` when a fort exists,
   and autostart gives up after 60s with instructions rather than waiting in
   silence. Driving the screen properly is still unimplemented, so launching
   `./dfhack` bare on a fort save still needs one human keypress.
6. **A vendored init file errored on every startup.** `dfhack-dwarftherapist-labors.init`
   contained `:lua df.global.game.external_flag = 1`; `df.global.game` is a v50
   structure and does not exist here. Now commented out with the reasoning, and the
   v50 API test scans `.init` files as well as `.lua` — it had only looked at
   scripts, which is why this one survived the previous sweep.
7. **`Parse error: param job df.job`** appears during quickfort's startup config
   read. It is upstream quickfort, not ours, and appears harmless — but it has not
   been traced.
8. **Disposable live-smoke capture is implemented in PR #16; offline CI
   passed, and the first live run succeeded on 2026-10-31 against the operator's
   separate `region_smoke` copy (DF 0.47.05 linux64, DFHack 0.47.05-r8).
   `dfhack.getSavePath()` matched the exact selected folder, the map was loaded,
   all three read-only module reports completed, and the game was unpaused.
   The captured baseline was 7 citizens, 0 beds/bedrooms, 4 manager orders (all
   4 validated), 0 stalled jobs, 0 unmet requirements, and manager office
   `not_required`. The survival checklist reported 10 pass, 4 fail, 5 todo,
   0 warn. This proves the live diagnostic paths and active-save identity guard
   work; it does not prove future orders, furniture production, bedroom
   completion, or long-term survival. See
   [the live-smoke procedure](LIVE-SMOKE.md) for the recorded result.

### Cross-cutting hardening completed 2026-10-31

| Thing | Evidence |
| :-- | :-- |
| **Automated offline test gate** | `.github/workflows/tests.yml` runs `./tests/run_all.sh` on pushes and pull requests; the first workflow run passed |
| **Twitch claim persistence** | `ClaimRegistry` rolls back failed writes, fails closed on malformed JSON, preserves the damaged file, and keeps the in-game nickname intact when a release cannot be saved; regression tests pass in CI |
| **IPC contract validation** | Python rejects malformed or unknown protocol-2 snapshots without overwriting the last valid state; title-screen/live-fort and rejection cases pass in CI |
| **Bounded Twitch cooldowns** | Per-viewer cooldowns use monotonic time, expire opportunistically, and fail closed at a 2,048-login cap rather than evicting active viewers |
| **Save-selection safety** | The launcher refuses ambiguous save folders; a single fort can be selected explicitly; generated-world selection among multiple candidates remains a documented manual step |
| **Dreamfort catalogue contract** | Static test parses all 22 Lua plan entries and verifies each corresponds to an actual `#meta` or `#config` label in vendored `dreamfort.csv` |
| **Pinned Python runtime** | `requirements.txt` pins the TUI's direct and transitive dependencies to the versions exercised by Python 3.12 CI |
| **Subsystem health telemetry** | The Lua bridge distinguishes module-load, report, mapping and tick failures, retains last-success age, and the dashboard surfaces unhealthy/stale modules instead of silently omitting them |
| **High-risk checklist guidance** | The governance checklist no longer presents direct-memory squad creation as a routine fix; the operator is directed to a disposable fort and the roadmap's explicit risk note |
| **Manager-order diagnosis** | `antfarm_orders audit` reports tri-state validation/activity flags, stalled jobs/unmet inputs, and manager office readiness (including the 20-citizen threshold); stub tests prove it does not write protected flags |
| **Quarters furniture safety** | Furniture workorders omit the invalid material token, use the vendored `__reduce_amount` matcher to subtract equivalent open orders' `amount_left`, require `CR_OK` before reporting submission, and bed construction requires a free finished BED item; offline regressions guard these contracts |
| **Disposable live-smoke runner** | PR #16 merged; 11 fake-runner safety tests and full offline CI passed. PR #19 records a successful read-only run on a separately copied `region_smoke` save (DF 0.47.05 / DFHack 0.47.05-r8): 7 citizens, 4 validated orders, 0 stalled jobs, 0 unmet requirements. This verifies report paths and exact save identity only, not production completion or survival |
| **Brewing job priorities** | PR #20 replaces the nonexistent `Brew` job token with DFHack 0.47 `CustomReaction --reaction-name` filters for both plant-brewing reactions; a config regression test and CI pass guard it |
| **Dreamfort order-library retry** | PR #21 records an import as complete only after DFHack returns `CR_OK`; rejected imports remain pending and are retried after a later completed build step |
| **Autolabor command observability** | PR #22 checks `CR_OK` for MINE/CUTWOOD/HERBALIST/PLANT and publishes rejected command settings rather than claiming success; Lua tests cover return-code and thrown-error paths |
| **Post-job assignment gap** | PR #23 merged with passing CI; DFHack `workNow 2` pokes assignment when a dwarf finishes a job. It reduces post-job idle delay but does not create jobs or bypass labor eligibility |
| **A still with no brew orders** | Live `region1` sat at build step 4 with a finished still and `orders_done` empty: `library/basic` waits for step 5, which waits on surface digging. `antfarm_sustenance` now imports it once a still is finished, via `antfarm_blueprint.import_order_library()`, which also adopts brew orders already in the fort instead of duplicating 46 orders after a re-anchor. **Verified live:** imported on load, recorded in the plan, not re-imported at step 6; all 53 orders validated about nine in-game days after load |
| **The idle dwarves** | `prioritize -j` and `autolabor status` on the live fort: the only unclaimed work was 59 dig/stair jobs, so four dwarves had nothing they *could* do. Once step 5 placed workshops and stockpiles, every dwarf had a job |
| **The idle opening** | A fresh embark sampled every 10s: five of seven dwarves idle for 4 real minutes (about 20 game days), until `/surface2` placed workshops and stockpiles. Every step was held 60s behind the last, and Play Now brought 2 picks and 12 drinks. Ungated steps now run back to back and `antfarm_autostart` loads the `GORNYS EASY PEASY START` preset. **Verified live:** step 7 about 40s after embark, at most 3 of 7 idle |
| **The farming level never built** | Vents stopped a level short of the farms, sealing 17 designated tiles and holding `/farming2` for 25 minutes while food fell from 47 to 14; `/farming_link` then left the UI in a menu that stops the game clock. Vents and links now follow the real depth, a stray menu is closed, retries are bounded and orders import once. **Verified live on a fresh world:** 9 plots by about minute 10, seeds planted and harvested, step 10 by minute 25, all dwarves connected, drink 34 to 162 units |
| **A pick on the floor** | `tune_labour()` set each tool labour's minimum to 1, below DFHack's MINE default of 2; past the minimum autolabor only adds skilled dwarves or acts when 2+ are idle (`autolabor.cpp`, 0.47.05-r8). 110 dig jobs had one miner. Minimum now equals the tool count. **Verified live:** both picks held, two dig jobs worked |

These are code/CI checks, not live-fort verification. The military squad-creation
path and the other items in §2 remain subject to their stated live-game checks.

---

## 1. Verified in earlier sessions

These were exercised on the running fort (year 25, pop 31→59) in an earlier
session and produced the stated effect:

| Thing | Evidence |
| :-- | :-- |
| Embark metals survey | Reported 8 metals, correctly found **no iron** (only pyrite, which yields nothing) |
| Impossible-order reaper | Cancelled the `ForgeAnvil/IRON` order that had been cancel-spamming for a season |
| Trade depot placement | Built depot #229 at 101,96,62 — the fort had none, and had already missed two caravans |
| Noble appointments | Filled militia commander, sheriff, captain of the guard, dungeon master, hammerer |
| Meeting hall relocation | Moved the meeting area off the surface (z=62) into the dining room (z=61); retired the wagon zone |
| Bed room definition | Defined and assigned all 6 existing beds; queued 20 each of beds/doors/chests/cabinets |
| Survey hazard fix | Corrected survey now picks farming z=60 (99.8% soil, dry) instead of z=61 (37 water tiles) |
| Dashboard vitals | `sleepiness/hunger/thirst` counters now render; previously all three gauges read a needs list that has no such entries |

## 2. Done this pass, **unverified** (no live game)

| Thing | Risk | What verification needs to do |
| :-- | :-- | :-- |
| **Subsystem tick dispatcher** | Low | Confirm `subsystems` in `antfarm_state.json` updates and that each module's notes appear over ~15 min |
| **State aggregator rewrite** | Low | Confirm `housing.shortfall`, `trade.has_depot`, `metals.missing` show real values, not `0`/`true`/`[1,2]` |
| **`antfarm_military` enlist / schedule** | Medium | **Enlist verified live 2026-11-01** against a squad the new driver created: target 1 soldier for 7 able citizens, the commander DF seats in position 0 counted, nobody extra drafted. Schedule `min_count` still unverified |
| **`antfarm_military create`** | — | **Resolved 2026-11-01:** building `df.squad` from Lua is impossible in 0.47, so squads are created through DF's military screen (`antfarm_ui squad`), verified live. See below |
| **Meeting-hall population sizing** | Low | Confirm the hall grows past the furniture box without swallowing corridors |
| **Grazing pasture + farmer workshop** | Medium | Confirm the zone is created on grass and the workshop lands adjacent |
| **Elven caravan detection** | Low | Needs an elven caravan on the map |

### The one to be careful with — resolved: it could never have worked

`antfarm_military create` built `df.squad` by hand, ported from df-ai's
`military_find_free_squad`. Tested 2026-10-31 on a **detached** squad that was
never linked into the world: `squad.schedule` is a
`vector<squad_schedule_entry[12]*>` (one contiguous twelve-month block per
alert, which df-ai allocated with a raw `malloc`), and DFHack 0.47 Lua rejects
every way of building one: `Cannot allocate arrays of non-primitive types`,
and inserting a table of twelve entries is refused. Each attempt would have
failed at the schedule step after consuming a squad id; the world-linking-last
ordering meant it never corrupted anything.

`enlist` writes the same three fields df-ai's `military_find_new_soldier` does
and only touches squads DF itself created.

**Resolved 2026-11-01: squads are created through DF's own military screen.**
`antfarm_ui`'s `squad` driver (a `start_driver()` coroutine, like petitions)
was mapped against the live screen and verified on `region_smoke`:
`D_MILITARY` opens `viewscreen_layer_militaryst` on page 0 with
`squads.list[i] == nil` for each leader position that has no squad;
the driver moves `layer_objects[0].cursor` to that slot, presses
`D_MILITARY_CREATE_SQUAD` (`in_create_squad` turns true: the uniform choice),
`SELECT`, and reads success only from the fort entity's squad count, then
`LEAVESCREEN`. Live: 0 → 1 squad, back on `dwarfmode/Default`, no driver
failure, the game ran on normally. `antfarm_military` asks for a squad when
soldier slots are below df-ai's one-in-five target and an appointed leader
(militia commander, captain...) has none -- only while a client drives the
fort; `antfarm_military create` / `antfarm_ui squad` run it once on the
operator's say-so. The first uniform entry is taken; choosing armour is still
manual.

---

## 3. Not implemented

### 3.1. Trade-screen driver — implemented and verified live

`antfarm_trade` and `antfarm_ui`'s trade driver request the broker, send finished
goods to the depot and buy from a shopping list, while a client drives the fort.
**Verified live 2026-11-02** on `region_smoke` with a forced caravan: 40 goods
hauled, then 3 picks and 4 metal bars bought for goods worth 1800, confirmed by
the purchased items losing their `trader` flag. Test goods were conjured, because
that fort had made none.

Exports are finished goods only, so containers and wood cannot go to elves
(AGENTS.md 6.27); that rule has tests but no elven caravan has tested it live.

Not re-verified: the liaison meeting handlers. Their keys were mapped on a live
fort on 2026-11-01 and are covered by stub tests, but `force Diplomat` produced no
new meeting on 2026-11-02, so the fill-in of import requests has not been watched
end to end. Next autumn caravan on a fort with a client attached will show it.

### 3.2. Strange moods — implemented and verified live

`antfarm_mood.lua` (dispatched first in the server's subsystem list, every 60s)
reads each mood job's `job_items` exactly as DFHack's `showmood` does. It reports
needed / gathered / reachable / forbidden per requirement, unforbids just enough
when only forbidden matches exist, warns once when nothing in the fort matches,
and **places the workshop a mood needs when the fort has none of that kind**
(never a magma forge). The dashboard shows a `STRANGE MOOD` line.

**Verified 2026-10-31 on the disposable `region_smoke` copy:** `strangemood
-force -type fey` gave a jeweller mood in a fort with no Jeweler's workshop. The
module placed one, it was built and claimed, and the dwarf made *Osdin Giken, a
perfect brown zircon*. The live run also caught a bug the stub hid:
`dfhack.job.isSuitableItem` does not check item type, so a rough-gem demand had
matched 1086 stones; the module now checks type and subtype itself, and the stub
behaves like the real function.

**Second half implemented and verified live 2026-11-01** (same disposable copy).
When nothing in the fort matches a requirement, `antfarm_mood` escalates:

| Demand | Route | Live evidence |
| :-- | :-- | :-- |
| bone, shell, horn/hoof, ivory/tooth, pearl | ensure a butcher's workshop; use an animal already marked for slaughter, else mark one that yields the material -- never a pet, a war/hunting animal, or the last of its sex | (first bone mood resolved itself from a slaughtered yak before the route ran; the leather run below exercises the same marking path) |
| tanned leather | as above for SKIN, plus a tanner's workshop and a `CustomReaction` `TAN_A_HIDE` order (no `TanAHide` job exists in 0.47) | leatherworker mood: butcher's + tanner's placed, a spare dog marked, order validated and run, **2/2 leather gathered** |
| stone blocks, cut gems | `ConstructBlocks` / `CutGems` manager order with `__reduce_amount`, workshop placed if missing; gems name a material the fort holds as rough | offline only |
| anything else (e.g. *any bar* on a metal-less map) | **opt-in only** (`antfarm_mood createitem on`) and only under `createitem_below_ticks` of mood time left: `dfhack.items.createItem` at the dwarf's feet, cheapest acceptable material, in-game announcement | bar created, gathered at once, **artifact made** ("Teskomvumshar Sanad"); the run created iron, which led to the cheapest-material rule (copper) |

`report()` adds `days_left` and each requirement's `route`. Still open:
smelting for bar demands when ore and fuel exist (today only the opt-in conjure
serves them), cloth/thread, and logs.

### 3.3. Justice

Gap #9. `justice.lua` was downloaded but is **not wired into anything** — no
antfarm module, no verb, no tick. The sheriff and captain of the guard are now
appointed, but nothing reads the justice tab, interviews anyone, or convicts.
There is also still no jail: Dreamfort builds one at step 22 of 24, and the fort
is stalled at 11.

Note the trap recorded in AUTOMATION-GAPS §9(d): many "crimes" in an unattended
fort are unsatisfiable production mandates. On this embark a mandate for iron
goods is impossible *by construction*, and jailing a dwarf for the geology would
be worse than doing nothing. Justice must share the "impossible vs. not yet"
logic that `antfarm_orders.lua` already implements.

### 3.4. Targeted mining

Gap #3. The metals survey knows where every ore is (`min_z`/`max_z` per ore), so
the hard part is done, but nothing designates a tunnel to any of it. All the
fort's ore lies outside the Dreamfort footprint and mostly far below it —
tetrahedrite runs to z=1, the fort bottoms out around z=52.

### 3.5. Dedicated temples, guildhalls and petitions

Every fort gets a tavern, one temple for all gods and a library, through Dreamfort's own
`/guildhall4`. Not done: a temple of their own for the larger faiths (the deity census in
`antfarm_locations deities` lists them) and a guildhall for a guild that asks.

Consequence: `antfarm_ui.lua` still **declines every temple and guildhall petition** (the
`OPTION2` path). Six of the eight guildhall rooms are free for them.

### 3.6. Fenced pasture

The pasture zone is created on grass with a farmer's workshop beside it, but it
is not **fenced** — no wall ring, no door. Building the enclosure is a
construction job the module does not queue.

### 3.6a. A known-good opening order

`docs/FORT-CHECKLIST.md` §3 now names the reference: **Captain Duck's 2012 tutorial
series**, the opening most players learned. Matching the subsystems against that
sequence — and asserting each step either happens or is deliberately skipped — is
the difference between a fort that does not die and a fort that is played well.

### 3.6b. Priority order

Knowing what a fort needs is not knowing when. Dreamfort's 24 steps are a curated
build order, but it assumes a player who notices the fort has no booze at step 7
and fixes it by hand. The rule now followed is **survival items are never gated** —
see `FORT-CHECKLIST.md` §3 — but that is a rule of thumb, not a schedule. Matching
a known-good step-by-step order (the 0.47-era tutorial series encode one) against
the subsystems is still to do.

### 3.7. No arbiter

Gap #11, and the structural one. `subsystems_summary()` is a reporter; the
dispatcher is round-robin. Nothing budgets labour between subsystems, so mining,
hauling, construction and military all draft from the same idle dwarves with no
notion of priority. The `assess()` / `decide()` / `act()` contract proposed in
AUTOMATION-GAPS §11 is unimplemented.

### 3.8. Housing at scale

`antfarm_quarters` is an interim survival path, not a replacement for Dreamfort's
full apartment phases. It submits manager workorder targets for beds, doors, chests and
cabinets using the vendored workorder script's `__reduce_amount` matcher, which
subtracts equivalent open orders' `amount_left` from the requested total before
creating a remainder.
It only queues a bed building when a free finished BED item exists. It
can place that bed in already-dug indoor floor and define/assign existing beds as
rooms. It does not yet prove that the full furniture set is completed, that every
room has correct extents/quality, or that the manager's workorders actually issue.
Dreamfort's `/apartments2` and `/apartments3` remain the curated housing phases
(steps 18 and 21). Live verification on a disposable fort is still required.

### 3.9. Phase 4 blueprint swap

Untouched. The 99 curated community blueprints are in
`game/blueprints/community/`, but nothing selects Raynard Whirlpool housing or
Andrelius Windmill Villas over Dreamfort's boxy quarters.

---

## 4. Easily-mistaken facts

* `MIN_FARMING_DEPTH = 2` is **deliberate**, not a typo for 3: the soil column
  on this embark is two levels deep, and a depth of 3 puts the farms in bare
  rock where no plot can be built without irrigating the floor to mud first.
  Do not "fix" it to 3. Dreamfort itself assumes a depth of 1 in exactly two
  places, both handled in `antfarm_blueprint`: the miasma vents (`extend_vents`)
  and the `<` in `/farming_link` (`link_blueprint_text`).
* `fix/sleepers.lua` is a genuine DFHack script but **adventure-mode only** — it
  clears `ALARM_INTRUDER` on camp army controllers — so it is correctly *not*
  scheduled in `onMapLoad.init`. Do not add it.
* `community_blueprints/` is gitignored: it contains four nested `.git`
  directories from cloned repos, which git would record as broken submodule
  links. The curated, used copies live in `game/blueprints/community/`.

---

## 5. Suggested order

1. **Keep the live build moving.** The current fort (`region1`, Erushavuz) went
   from step 4 to step 7 on 2026-10-31 once brewing orders and both picks were
   in use. Digging is now limited by having two picks: more need a smelter and
   forge (Dreamfort `/industry2`, step 10) or the trade driver below.
2. ~~**Strange moods, second half**~~ — done 2026-11-01 (§3.2). Left: smelting
   for bar demands, cloth, logs.
3. ~~**Military-screen driver**~~ — done 2026-11-01 (§2). Left: picking a
   uniform instead of the first entry.
4. ~~**Trade-screen driver**~~ — done 2026-11-02 (§3.1). Left: watch one real
   liaison meeting through.
5. **Locations**, then flip the petition handler from decline to accept.
6. **Justice**, reusing the orders module's impossible-vs-not-yet logic.
7. **Targeted mining**, then the arbiter.
