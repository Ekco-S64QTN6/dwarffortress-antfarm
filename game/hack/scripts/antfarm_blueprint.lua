-- antfarm_blueprint.lua
-- Drives a real fortress build instead of just punching holes in rock.
--
-- Dwarf Fortress ships (via DFHack) the Dreamfort blueprint set: a complete,
-- community-tuned fortress with proper traffic flow, a trap-corridor entrance,
-- farming, industry, services, guildhalls and apartments -- including the
-- furniture, stockpiles, zones and room assignments, not just the digging.
-- This script surveys the embark's geology, picks sensible z-levels for each
-- Dreamfort layer, and walks the official build checklist, gating each step on
-- whether the previous one's digging and construction actually finished.
--
--   antfarm_blueprint survey            report geology and level choices
--   antfarm_blueprint here              anchor the fort at the cursor
--   antfarm_blueprint autostart         pick a site by itself and start building
--   antfarm_blueprint status            progress through the checklist
--   antfarm_blueprint list              the full plan
--   antfarm_blueprint next [--force]    apply the next step
--   antfarm_blueprint auto on|off       apply steps as their gates clear
--   antfarm_blueprint orders            enqueue manager orders for what is next
--   antfarm_blueprint unstick           clear designations the miners keep
--                                       cancelling (damp/warm stone)
--   antfarm_blueprint reset             forget progress (designations stay)
--   antfarm_blueprint simple [-d N]     the old standalone digger; works anywhere
--
-- See AGENTS.md 6.1.1-6.1.3 for the designation-API pitfalls encoded here.

--@module = true

local json = require('json')
local utils = require('utils')

local PLAN_FILE = 'antfarm_plan.json'
local DREAMFORT = 'library/dreamfort.csv'

-- Dreamfort's surface fort is about 45x45; the underground levels are smaller.
local FOOTPRINT = 45
local SURVEY_SAMPLE = 5     -- half-width of the column we sample for geology

-- Dreamfort's underground levels are NOT independently placeable. Its /dig_all
-- blueprint is anchored once, on the industry level, and digs everything below
-- at fixed offsets (read straight out of dreamfort.csv):
--     /industry1  #>  /services1  #>4  /guildhall1  #>  /suites1  #>
--     /apartments1 repeat(down 5)
-- so only the surface, the farming level and the industry level are free
-- choices; the rest follow. Surveying them independently would place blueprints
-- where /dig_all never dug.
local DREAMFORT_ZOFF = {
    industry   = 0,
    services   = -1,
    guildhall  = -5,
    suites     = -6,
    apartments = -7,     -- and four more below it, via repeat(down 5)
}
local DREAMFORT_DEPTH = 12   -- levels of rock needed below the industry level
-- Never put the top dug level directly under open sky. Surface pools, rain
-- runoff and tree roots all live at surface-1, and a farming level there shares
-- a ceiling with whatever is standing on the grass. Two is the shallowest depth
-- that reliably clears them; three would be safer still, but on a fort with only
-- two soil layers it lands the farms in bare rock, where no plot can be built
-- without irrigating the floor first.
local MIN_FARMING_DEPTH = 2

-- A quickfort run that reports success but touches nothing has not actually
-- done the step. Retry it this many times before giving up and moving on with
-- a recorded warning -- silently skipping a build step is how a fort ends up
-- with no still and no farm plots. (Report finding F-05.)
local MAX_STEP_ATTEMPTS = 3
-- A gate that has not moved in this long is not "waiting", it is stuck.
local STALL_SEC = 900
-- Cap the damp-stone sweep: it walks tiles and must not hitch the game.
local UNSTICK_CAP = 4000

antfarm_plan = antfarm_plan or nil

-- ---------------------------------------------------------------- --
-- the build checklist                                              --
-- ---------------------------------------------------------------- --
-- Transcribed from Dreamfort's own `#notes checklist` blueprint, which is the
-- authoritative build order. `level` names which surveyed z-level the blueprint
-- is anchored on; `gate` says what must be quiet before the step may run:
--   dig   - no outstanding dig designations ON THE LEVELS THAT STEP NEEDS
--   build - the above, plus no outstanding construction jobs
--   none  - safe to run immediately after the previous step
--
-- `gate_levels` names which surveyed levels must be clear; it defaults to the
-- step's own level. This matters enormously: gating every 'dig' step on the
-- WHOLE excavation meant /surface2 -- which builds the starting workshops,
-- including the still -- waited behind all ~6000 tiles of /dig_all. The fort ran
-- out of booze with no still and no farm plots built. Dreamfort's checklist is
-- explicit that each step waits only on its own level ("Run when the farming
-- level has been dug out").
local PLAN = {
    {bp = '/setup',        level = 'surface',  gate = 'none',  orders = false,
     note = 'fort-wide settings; must run before manual tweaks'},
    {bp = '/surface1',     level = 'surface',  gate = 'none',  orders = false,
     note = 'clear trees and mark the central stairs'},
    {bp = '/dig_all',      level = 'industry', gate = 'none',  orders = false,
     note = 'designate industry, services, guildhall, suites and apartments'},
    {bp = '/central_stairs', level = 'stairs_top', gate = 'none', orders = false,
     repeat_down = true,
     note = 'spiral stairs linking the farming level down to industry'},
    -- Starting workshops and stockpiles. No still: /farming2 brings the first one.
    -- Dreamfort: "Run after initial trees are cleared" -- surface only.
    {bp = '/surface2',     level = 'surface',  gate = 'dig',   orders = true,
     gate_levels = {'surface'},
     note = 'starting workshops and stockpiles'},
    -- Dreamfort: "Run when channels are dug and the additional designated
    -- trees are cleared" -- that work is on the surface, not the farm level.
    {bp = '/farming1',     level = 'farming',  gate = 'dig',   orders = false,
     gate_levels = {'surface'},
     note = 'dig the farming level in the soil layer'},
    {bp = '/farming2',     level = 'farming',  gate = 'dig',   orders = true,
     parts = {'/farming_build', '/farming_place', '/farming_traffic',
              '/farming_query_stockpiles'},
     link = 'farming_link',
     note = 'farm plots, workshops and stockpiles'},
    {bp = '/surface3',     level = 'surface',  gate = 'none',  orders = true,
     note = 'surface walls and floors'},
    {bp = '/farming3',     level = 'farming',  gate = 'build', orders = true,
     note = 'configure rooms, build farm plots and furniture'},
    {bp = '/industry2',    level = 'industry', gate = 'dig',   orders = true,
     note = 'industry workshops and stockpiles'},
    {bp = '/surface4',     level = 'surface',  gate = 'build', orders = true,
     note = 'remaining surface construction'},
    {bp = '/services2',    level = 'services', gate = 'dig',   orders = true,
     note = 'well, hospital and dining room'},
    {bp = '/surface5',     level = 'surface',  gate = 'build', orders = true,
     note = 'surface roof and defences'},
    {bp = '/surface6',     level = 'surface',  gate = 'build', orders = true,
     note = 'bridges and beehives'},
    {bp = '/surface7',     level = 'surface',  gate = 'build', orders = true,
     note = 'complete the outer walls'},
    {bp = '/suites2',      level = 'suites',   gate = 'dig',   orders = true,
     note = 'noble suites'},
    {bp = '/apartments2',  level = 'apartments', gate = 'dig', orders = true,
     note = 'apartment beds and doors'},
    {bp = '/services3',    level = 'services', gate = 'build', orders = true,
     note = 'grand dining hall and tavern'},
    {bp = '/guildhall2',   level = 'guildhall', gate = 'dig',  orders = true,
     note = 'guildhalls'},
    {bp = '/apartments3',  level = 'apartments', gate = 'build', orders = true,
     note = 'assign apartments as bedrooms'},
    {bp = '/farming4',     level = 'farming',  gate = 'build', orders = true,
     note = 'seasonal fertilisation (needs a potash stock)'},
    {bp = '/services4',    level = 'services', gate = 'build', orders = true,
     note = 'jail and decorative furniture'},
    -- Last in the list so that a saved step number keeps its meaning. `free`: it only
    -- names rooms, so it is done as soon as the guildhall level has them.
    {bp = '/guildhall4',   level = 'guildhall', gate = 'dig',  orders = false, free = true,
     note = 'declare a temple and a library'},
    {bp = '/guildhall3',   level = 'guildhall', gate = 'build', orders = true,
     note = 'furnish the temples, library and guildhalls'},
}

-- Orders libraries worth importing once the fort has the dwarves to use them.
local ORDER_LIBS = {
    -- Imported as soon as the starting workshops exist (step 5 = /surface2),
    -- not deep into the build: it carries the food and plant-processing orders,
    -- and waiting until step 6+ left the fort with nothing brewing.
    {after = 5,  lib = 'library/basic',     note = 'basic production (food/drink)'},
    {after = 12, lib = 'library/furnace',   note = 'furnace products'},
    {after = 18, lib = 'library/smelting',  note = 'metal bars'},
    {after = 18, lib = 'library/rockstock', note = 'stock of rock furniture'},
}

-- A manager order that only this library creates, so an import that already
-- happened can be recognised in the game itself. The plan's orders_done flag is
-- not enough on its own: re-anchoring resets it while the fort keeps every
-- order, and importing again duplicates all of them.
local ORDER_LIB_SIGNATURE = {
    ['library/basic'] = 'BREW_DRINK_FROM_PLANT',
}

-- ---------------------------------------------------------------- --
-- plan persistence                                                 --
-- ---------------------------------------------------------------- --

-- Set by survey(); read by whoever stores the plan. survey() already returns
-- two values and threading a third through every call site buys nothing.
plan_farming_mode = nil

local function default_plan()
    return {
        -- Which fort this plan describes; see fort_identity().
        fort = nil,
        -- 'soil' | 'soil-shallow' | 'irrigate': how the farming level can be
        -- farmed. 'irrigate' means there is no dry soil and plots need a muddied
        -- rock floor (or surface farms) before they can be built at all.
        farming_mode = nil,
        anchor = nil,       -- {x=, y=}
        levels = nil,       -- {surface=, farming=, industry=, ...}
        step = 1,           -- next index into PLAN
        auto = false,
        last_run = 0,
        orders_done = {},
        vents_extended = false,
        entrance_tries = 0,
        -- Per-step attempt counts, so a step that quietly does nothing is
        -- retried a bounded number of times rather than skipped on the spot.
        attempts = {},
        -- Steps that were applied but did no work, kept so the dashboard can
        -- say which parts of the fort may be missing.
        warnings = {},
        -- Stall detection: when the current gate was first seen closed, and how
        -- much work was outstanding then. If that number never falls the fort
        -- is not slow, it is stuck.
        gate_since = 0,
        gate_pending = -1,
        stalled = false,
        stall_reason = nil,
    }
end

-- Which fort a plan belongs to.
--
-- The plan file survives across forts, and nothing used to notice. Embarking a
-- new fort inherited the previous one's anchor, z-levels and step counter: a
-- fresh 7-dwarf fort reported "step 15/22, surface z=62" while its dwarves stood
-- on z=63 of a different map, with auto mode ON and the gate open. It then
-- applied late-stage surface blueprints at coordinates belonging to a fort that
-- no longer existed. Silent, and ruinous.
--
-- site_id alone is NOT enough. It is assigned at embark and only persisted when
-- the game is saved, so two forts embarked in one session without a save both
-- come out as id 460 -- measured: "Lemisber" and "Odrozzas", different embarks on
-- different tiles, identical ids, and the second happily inherited the first's
-- plan. The embark rectangle's world origin and the fort's generated name are
-- what actually differ.
local function fort_identity()
    local ok, id = pcall(function()
        local dir = df.global.world.cur_savegame.save_dir
        local site = df.global.world.world_data.active_site[0]
        return ('%s/%d/%d,%d/%s'):format(
            tostring(dir), site.id, site.global_min_x, site.global_min_y,
            dfhack.TranslateName(site.name))
    end)
    return ok and id or nil
end

-- A plan describes this fort only if it is stamped with this fort's identity.
-- An unstamped plan that already has an anchor predates stamping and cannot be
-- attributed, so it counts as foreign: re-surveying costs seconds, building
-- another fort's blueprint costs the fort.
local function plan_is_foreign(plan, fort)
    if not fort then return false end          -- no map loaded; nothing to judge
    if not plan.anchor then return false end   -- no progress to be wrong about
    return plan.fort ~= fort
end

local function discard_foreign_plan(plan, fort)
    local why = plan.fort and ('belongs to fort ' .. tostring(plan.fort))
                          or 'predates fort stamping'
    dfhack.printerr(('antfarm_blueprint: discarding a plan that %s -- this fort '
                     .. 'is %s; re-survey before building'):format(why, tostring(fort)))
end

-- The plan is also stored inside the save (dfhack.persistent), and that copy wins.
--
-- The file on its own is one plan for every fort and every moment: after a crash
-- DF comes back from the last seasonal autosave while the file still describes the
-- fort as it was at the crash, so steps count as done that the loaded map has never
-- seen. The copy in the save rolls back together with the map, follows a renamed or
-- copied save folder, and cannot be deleted by accident. The file stays for the
-- tools that read it, and for forts saved before this existed.
local PLAN_KEY = 'antfarm/plan'

local function plan_from_save()
    if not (dfhack.persistent and dfhack.isMapLoaded()) then return nil end
    local ok, data = pcall(function()
        local entry = dfhack.persistent.get(PLAN_KEY)
        return entry and entry.value ~= '' and json.decode(entry.value) or nil
    end)
    return ok and type(data) == 'table' and data or nil
end

-- The same fort whatever its save folder is called. The rest of the identity must
-- match: a world keeps this storage when its fort is lost and another is founded.
local function same_site(a, b)
    local function site(id) return tostring(id or ''):match('^[^/]*/(.+)$') end
    return site(a) ~= nil and site(a) == site(b)
end

local function write_plan(plan)
    pcall(json.encode_file, plan, PLAN_FILE)
    if not (dfhack.persistent and dfhack.isMapLoaded()) then return end
    pcall(function()
        dfhack.persistent.save{key = PLAN_KEY, value = json.encode(plan, {pretty = false})}
    end)
end

-- Fields added after a plan file may have been written; a fort mid-build must not break
-- because its saved plan predates them.
local function complete_plan(plan)
    plan.orders_done = plan.orders_done or {}
    plan.attempts = plan.attempts or {}
    plan.warnings = plan.warnings or {}
    plan.gate_since = plan.gate_since or 0
    if plan.gate_pending == nil then plan.gate_pending = -1 end
    return plan
end

local function load_plan()
    local fort = fort_identity()
    -- Asked on the title or loading screen: show what the file says, and keep nothing.
    -- A plan kept from here had no fort's name on it, so the map that then loaded took it
    -- for a stranger's and wrote an empty plan over its own, in the save as well. Letting
    -- go of the last fort's plan also means the next load reads the plan of that save.
    if not dfhack.isMapLoaded() then
        antfarm_plan = nil
        local ok, data = pcall(json.decode_file, PLAN_FILE)
        return complete_plan(ok and type(data) == 'table' and data or default_plan())
    end
    -- Validate the cached plan too, not just a freshly loaded one. reqscript
    -- re-runs the file but `antfarm_plan` is a true global and survives the
    -- reload, so an unvalidated cache outlived the fort it described.
    if antfarm_plan then
        if not plan_is_foreign(antfarm_plan, fort) then return antfarm_plan end
        discard_foreign_plan(antfarm_plan, fort)
        antfarm_plan = nil      -- this fort may have a plan of its own in its save
    end
    local saved = plan_from_save()
    if saved and same_site(saved.fort, fort) then
        -- It came out of this very save: a renamed folder does not make it foreign.
        antfarm_plan = saved
        antfarm_plan.fort = fort
    else
        local ok, data = pcall(json.decode_file, PLAN_FILE)
        antfarm_plan = (ok and type(data) == 'table') and data or default_plan()
    end
    if plan_is_foreign(antfarm_plan, fort) then
        discard_foreign_plan(antfarm_plan, fort)
        antfarm_plan = default_plan()
    end
    antfarm_plan.fort = fort or antfarm_plan.fort
    return complete_plan(antfarm_plan)
end

local function save_plan()
    if not antfarm_plan then return end
    -- Stamp every write, so a plan can always be matched back to its fort.
    if not antfarm_plan.fort then antfarm_plan.fort = fort_identity() end
    write_plan(antfarm_plan)
end

-- ---------------------------------------------------------------- --
-- orders libraries                                                 --
-- ---------------------------------------------------------------- --

local function library_in_game(lib)
    local reaction = ORDER_LIB_SIGNATURE[lib]
    if not reaction then return false end
    local ok, found = pcall(function()
        for _, o in ipairs(df.global.world.manager_orders) do
            if o.reaction_name == reaction then return true end
        end
        return false
    end)
    return ok and found or false
end

-- Import an orders library into this fort at most once. Returns true when the
-- library is (now) present, or false plus a reason.
--
-- Public because sustenance imports library/basic ahead of the build schedule:
-- it carries the brewing orders, and a still nobody is told to use is how a
-- fort with idle dwarves runs dry.
--
-- Completion is persisted only when DFHack accepts the command. A Lua pcall
-- reports only thrown errors; run_command can return a failure code without
-- throwing, and marking the library first would suppress every retry.
function import_order_library(lib)
    local plan = load_plan()
    if plan.orders_done[lib] then return true end
    if library_in_game(lib) then
        plan.orders_done[lib] = true
        save_plan()
        return true
    end
    local ok, result = pcall(dfhack.run_command, 'orders import ' .. lib)
    if ok and result == CR_OK then
        plan.orders_done[lib] = true
        save_plan()
        return true
    end
    return false, ok and ('command returned ' .. tostring(result)) or tostring(result)
end

-- ---------------------------------------------------------------- --
-- geology survey                                                   --
-- ---------------------------------------------------------------- --

local function tile_at(x, y, z)
    local block = dfhack.maps.getTileBlock(x, y, z)
    if not block then return nil end
    return block, block.designation[x % 16][y % 16], block.tiletype[x % 16][y % 16]
end

local function tile_material(x, y, z)
    local block, _, tt = tile_at(x, y, z)
    if not block then return nil end
    return df.tiletype.attrs[tt].material, df.tiletype.attrs[tt].shape
end

local function has_aquifer(x, y, z)
    local _, des = tile_at(x, y, z)
    return des and des.water_table
end

-- Classify one z-level by sampling a column around the anchor: what most of the
-- tiles are made of decides whether this level is soil, rock, or already open.
local WALKABLE = {
    [df.tiletype_shape.FLOOR] = true,
    [df.tiletype_shape.RAMP] = true,
    [df.tiletype_shape.STAIR_UP] = true,
    [df.tiletype_shape.STAIR_DOWN] = true,
    [df.tiletype_shape.STAIR_UPDOWN] = true,
    [df.tiletype_shape.BOULDER] = true,
    [df.tiletype_shape.PEBBLES] = true,
    [df.tiletype_shape.SHRUB] = true,
    [df.tiletype_shape.SAPLING] = true,
}

-- Water and aquifer must be judged over the area actually built on, not the
-- little probe used to decide whether a level is soil or rock.
--
-- This is the bug that put a live fort's farming level into two lakes:
-- `classify_level` samples an 11x11 box (SURVEY_SAMPLE = 5) while the blueprint
-- occupies 45x45 (FOOTPRINT). Measured on that fort, the chosen farming level
-- held 37 water tiles across the footprint and zero inside the probe, so the
-- `water == 0` test passed on a level that was part lake. Material can be
-- sampled from the centre -- geology layers are flat -- but hazards cannot.
local function scan_hazards(cx, cy, z)
    local half = math.floor(FOOTPRINT / 2)
    local counts = {water = 0, aquifer = 0, total = 0}
    for x = cx - half, cx + half, 3 do
        for y = cy - half, cy + half, 3 do
            local mat = tile_material(x, y, z)
            if mat then
                counts.total = counts.total + 1
                if has_aquifer(x, y, z) then counts.aquifer = counts.aquifer + 1 end
                if mat == df.tiletype_material.POOL or mat == df.tiletype_material.RIVER
                        or mat == df.tiletype_material.BROOK then
                    counts.water = counts.water + 1
                end
            end
        end
    end
    return counts
end

local function classify_level(cx, cy, z)
    local counts = {solid = 0, open = 0, floor = 0, empty = 0,
                    soil = 0, rock = 0, water = 0, aquifer = 0, total = 0}
    for x = cx - SURVEY_SAMPLE, cx + SURVEY_SAMPLE do
        for y = cy - SURVEY_SAMPLE, cy + SURVEY_SAMPLE do
            local mat, shape = tile_material(x, y, z)
            if mat then
                counts.total = counts.total + 1
                if has_aquifer(x, y, z) then counts.aquifer = counts.aquifer + 1 end
                if mat == df.tiletype_material.MAGMA or mat == df.tiletype_material.POOL
                        or mat == df.tiletype_material.RIVER or mat == df.tiletype_material.BROOK then
                    counts.water = counts.water + 1
                elseif shape == df.tiletype_shape.WALL then
                    counts.solid = counts.solid + 1
                    if mat == df.tiletype_material.SOIL then
                        counts.soil = counts.soil + 1
                    elseif mat == df.tiletype_material.STONE or mat == df.tiletype_material.MINERAL
                            or mat == df.tiletype_material.LAVA_STONE then
                        counts.rock = counts.rock + 1
                    end
                else
                    counts.open = counts.open + 1
                    -- Air and walkable ground are both "not wall", but only one
                    -- of them is a surface a dwarf can stand on.
                    if shape == df.tiletype_shape.EMPTY then
                        counts.empty = counts.empty + 1
                    elseif WALKABLE[shape] then
                        counts.floor = counts.floor + 1
                    end
                end
            end
        end
    end
    return counts
end

-- Walk down from the sky to pick a z-level for each Dreamfort layer:
-- surface (first mostly-solid ground), farming (uppermost soil), then four
-- rock levels for industry, services, guildhall, suites and apartments.
function survey(cx, cy)
    local _, _, mz = dfhack.maps.getTileSize()
    local levels, report = {}, {}

    -- The surface is the level dwarves WALK ON, which is the floor sitting on
    -- top of the ground -- not the first solid level. Picking the first solid
    -- one puts the whole surface fort a z-level inside the dirt, so nothing
    -- connects to where the dwarves actually are.
    local surface_z
    for z = mz - 1, 1, -1 do
        local c = classify_level(cx, cy, z)
        if c.total > 0 and c.floor > c.total * 0.5 and c.water == 0
                and scan_hazards(cx, cy, z).water == 0 then
            surface_z = z
            break
        end
    end
    if not surface_z then
        return nil, 'could not find walkable ground under the anchor'
    end
    levels.surface = surface_z
    -- The connecting stairway starts one level UNDER the surface. Store it:
    -- fort_zlevels() and every gate scoped to 'stairs_top' read this key, and
    -- while nothing wrote it those gates silently saw zero pending work.
    levels.stairs_top = surface_z - 1
    table.insert(report, ('surface   z=%d  (walkable ground)'):format(surface_z))

    -- Farming wants soil; it is dug in the uppermost soil layer below grade.
    -- surface_z is walkable, so the first *diggable* level is surface_z - 1.
    local function soil_level_is_good(z)
        local c = classify_level(cx, cy, z)
        if c.soil <= c.total * 0.5 then return false end
        local h = scan_hazards(cx, cy, z)
        return h.aquifer == 0 and h.water == 0
    end

    local farming_z, farming_mode
    -- Preferred: dry soil at or below the minimum depth.
    for z = surface_z - MIN_FARMING_DEPTH, math.max(1, surface_z - 30), -1 do
        if soil_level_is_good(z) then
            farming_z, farming_mode = z, 'soil'
            break
        end
    end
    -- A shallow dry soil layer still beats farming in bare rock, so relax the
    -- depth rule before abandoning soil altogether.
    if not farming_z then
        for z = surface_z - 1, math.max(1, surface_z - MIN_FARMING_DEPTH + 1), -1 do
            if soil_level_is_good(z) then
                farming_z, farming_mode = z, 'soil-shallow'
                break
            end
        end
    end
    -- No dry soil anywhere under the anchor. Farming is still possible, but not
    -- by digging a plot: the fort must either farm on the surface or muddy a
    -- rock floor first (flood it, let it drain, build on the mud). Record which,
    -- so the build does not silently designate plots that can never be built.
    if not farming_z then
        farming_z = math.max(1, surface_z - MIN_FARMING_DEPTH)
        farming_mode = 'irrigate'
    end
    levels.farming = farming_z
    -- NOT stored in `levels`: that table is name -> z-level and is fed straight
    -- to fort_zlevels(), which would add the mode string to the set of z-levels
    -- the dig/build gates scan, and to cmd_status, which formats every value
    -- with %d. Both broke on it. The mode rides on the plan instead.
    plan_farming_mode = farming_mode
    local mode_note = ({
        ['soil'] = ' (soil)',
        ['soil-shallow'] = ' (soil, shallower than preferred -- no deeper dry soil)',
        ['irrigate'] = ' (NO dry soil: farm on the surface, or irrigate this rock floor to mud)',
    })[farming_mode] or ''
    table.insert(report, ('farming   z=%d%s'):format(levels.farming, mode_note))

    -- One rock anchor: the industry level. Everything below it is derived from
    -- Dreamfort's own offsets, so the blueprints land where /dig_all dug.
    local industry_z
    for z = levels.farming - 1, DREAMFORT_DEPTH, -1 do
        local c = classify_level(cx, cy, z)
        -- Must be *rock*, not merely solid: a soil layer passes a solidity test
        -- but Dreamfort's industry level wants stone for furniture and forges.
        local h = scan_hazards(cx, cy, z)
        if h.aquifer == 0 and h.water == 0 and c.rock > c.total * 0.8 then
            -- Check there is enough clean rock beneath for the whole stack.
            local clear = true
            for dz = 1, DREAMFORT_DEPTH - 1 do
                local below = classify_level(cx, cy, z - dz)
                local bh = scan_hazards(cx, cy, z - dz)
                if below.total == 0 or bh.aquifer > 0 or bh.water > 0
                        or below.solid < below.total * 0.6 then
                    clear = false
                    break
                end
            end
            if clear then
                industry_z = z
                break
            end
        end
    end
    if not industry_z then
        return nil, ('no rock column with %d clear levels found below the farming level')
            :format(DREAMFORT_DEPTH)
    end

    for name, off in pairs(DREAMFORT_ZOFF) do
        levels[name] = industry_z + off
    end
    table.insert(report, ('industry  z=%d  (services %d, guildhall %d, suites %d, apartments %d..%d)')
        :format(industry_z, levels.services, levels.guildhall, levels.suites,
                levels.apartments, levels.apartments - 4))

    return levels, table.concat(report, '\n  ')
end

-- How much of the Dreamfort footprint is actually usable at the anchor.
local function footprint_quality(cx, cy, z)
    local half = math.floor(FOOTPRINT / 2)
    local ok_tiles, total = 0, 0
    for x = cx - half, cx + half, 3 do
        for y = cy - half, cy + half, 3 do
            local mat, shape = tile_material(x, y, z)
            total = total + 1
            if mat and mat ~= df.tiletype_material.MAGMA and mat ~= df.tiletype_material.POOL
                    and mat ~= df.tiletype_material.RIVER and mat ~= df.tiletype_material.BROOK then
                ok_tiles = ok_tiles + 1
            end
        end
    end
    if total == 0 then return 0 end
    return math.floor(100 * ok_tiles / total)
end

-- ---------------------------------------------------------------- --
-- gates: is the fort ready for the next step?                      --
-- ---------------------------------------------------------------- --

-- Counting designated tiles runs inside DF's event loop, so it has to stay
-- cheap: a 4x4 embark has thousands of blocks on the fort's levels and 256
-- tiles each, which is millions of indexed reads per sweep and a visible hitch.
--
-- Two bounds keep it honest: only the z-levels the fort actually occupies are
-- examined, and counting stops at DIG_COUNT_CAP. The gate only needs to know
-- whether anything is outstanding, so an exact count above the cap is wasted
-- work; the caller renders it as "400+".
local DIG_COUNT_CAP = 400

-- The apartments blueprint repeats down five levels, so gating on the anchor
-- level alone would miss most of its digging.
local function fort_zlevels(levels)
    local zs = {}
    if levels.stairs_top then zs[levels.stairs_top] = true end
    for name, z in pairs(levels) do
        -- Only numbers are z-levels. A stray string here silently turned the
        -- gate scan's level set into nonsense once already.
        if type(z) ~= 'number' then goto continue end
        zs[z] = true
        if name == 'apartments' then
            for dz = 1, 4 do zs[z - dz] = true end
        end
        ::continue::
    end
    return zs
end

-- `only` optionally restricts the scan to named levels (e.g. {'surface'}).
function count_pending_digs(levels, only)
    if not levels then return 0 end
    local n = 0
    local scope = levels
    if only then
        scope = {}
        for _, name in ipairs(only) do
            if levels[name] then scope[name] = levels[name] end
        end
    end
    local zs = fort_zlevels(scope)
    -- AGENTS.md 6.1.4: DF vectors are 0-indexed. ipairs() starts at 1, so the
    -- first map block was never examined -- 256 tiles that could hold the last
    -- outstanding designation and hold a gate open forever.
    local blocks = df.global.world.map.map_blocks
    for i = 0, #blocks - 1 do
        local block = blocks[i]
        if block and zs[block.map_pos.z] then
            local des = block.designation
            for bx = 0, 15 do
                local col = des[bx]
                for by = 0, 15 do
                    if col[by].dig ~= df.tile_dig_designation.No then
                        n = n + 1
                        if n >= DIG_COUNT_CAP then return n, true end
                    end
                end
            end
        end
    end
    return n, false
end

-- Renders a possibly-capped count for display.
local function dig_count_text(n, capped)
    if capped then return ('%d+'):format(n) end
    return tostring(n)
end

-- `zs` optionally restricts the count to a set of z-levels. Counting
-- construction jobs fort-wide is the same mistake as gating a dig step on the
-- whole excavation: /farming3 would wait behind a mason still working on the
-- surface, on a level it does not care about.
function count_pending_builds(zs)
    local n = 0
    -- utils.listpairs is the supported way to walk DF's intrusive job list.
    -- The list is world.jobs.list, NOT world.job_list -- the latter does not
    -- exist in this build and reading it raises, which killed every 'build'
    -- gate and, because auto_tick called gate_open unguarded, stopped auto
    -- mode dead at the first such step with nothing in the log.
    for _, job in utils.listpairs(df.global.world.jobs.list) do
        if job and (job.job_type == df.job_type.ConstructBuilding
                or job.job_type == df.job_type.DestroyBuilding) then
            if not zs then
                n = n + 1
            else
                local ok, z = pcall(function() return job.pos.z end)
                if not ok or z == nil or zs[z] then n = n + 1 end
            end
        end
    end
    return n
end

local function gate_open(step, plan)
    if step.gate == 'none' then return true, 'ready', 0 end
    -- Default the scope to the step's own level; that is what "run when the X
    -- level has been dug out" means.
    local scope = step.gate_levels or {step.level}
    local scope_name = table.concat(scope, '+')

    if step.gate == 'dig' then
        local pending, capped = count_pending_digs(plan.levels, scope)
        if pending > 0 then
            return false, ('waiting on %s dig designation(s) on %s')
                :format(dig_count_text(pending, capped), scope_name), pending
        end
        return true, scope_name .. ' digging complete', 0
    end
    if step.gate == 'build' then
        local digs, capped = count_pending_digs(plan.levels, scope)
        if digs > 0 then
            return false, ('waiting on %s dig designation(s) on %s')
                :format(dig_count_text(digs, capped), scope_name), digs
        end
        local builds = count_pending_builds(fort_zlevels(
            (function()
                local sc = {}
                for _, name in ipairs(scope) do
                    if plan.levels[name] then sc[name] = plan.levels[name] end
                end
                return sc
            end)()))
        if builds > 0 then
            return false, ('waiting on %d construction job(s) on %s')
                :format(builds, scope_name), builds
        end
        return true, 'construction complete', 0
    end
    return true, 'ready', 0
end

-- ---------------------------------------------------------------- --
-- running steps                                                    --
-- ---------------------------------------------------------------- --

local function cursor_arg(plan, level)
    if not plan.levels then return nil end
    local z = plan.levels[level]
    -- Synthetic anchor: the connecting stairs start one level under the SURFACE.
    -- Anchoring at farming-1 left z-levels between the surface and the farming
    -- level with no stairway at all -- /surface1 digs the surface, /dig_all digs
    -- from industry down, and nothing joined them, so the fort was unreachable.
    if level == 'stairs_top' then z = plan.levels.surface - 1 end
    if not z then return nil end
    return ('%d,%d,%d'):format(plan.anchor.x, plan.anchor.y, z)
end

-- Stat labels quickfort prints for work it did NOT do. Everything else counts
-- as progress. Matched as substrings because the dig labels are built with a
-- prefix ("Tiles designated for digging" / "Tiles marked for digging").
local NON_PROGRESS = {
    'outside map boundary',
    'Invalid key sequences',
    'could not be designated',
    'Unsuitable tiles',
    'missing buildings',
    'skipped',
}

local function is_progress(label)
    for _, bad in ipairs(NON_PROGRESS) do
        if label:find(bad, 1, true) then return false end
    end
    return true
end

-- Run one quickfort command and find out what it actually did.
--
-- `dfhack.run_command` only reports Lua errors through pcall; quickfort
-- returning "0 tiles affected" because the cursor was out of bounds, or the
-- blueprint matched nothing, looks exactly like success. That is how build
-- steps were being marked complete without ever running (report finding F-05).
-- run_command_silent hands us the output, which quickfort ends with
-- "<command> successfully completed" and a line per statistic.
local function run_quickfort(verb, bp, cursor, repeat_arg, file)
    local cmd = ('quickfort %s %s -n %s --cursor %s'):format(verb, file or DREAMFORT, bp, cursor)
    if repeat_arg then cmd = cmd .. ' --repeat ' .. repeat_arg end
    print('  > ' .. cmd)

    local ok, output, status = pcall(dfhack.run_command_silent, cmd)
    if not ok then
        dfhack.printerr('antfarm_blueprint: ' .. tostring(output))
        return {ok = false, reason = tostring(output), effective = 0}
    end
    output = output or ''
    if status ~= nil and status ~= CR_OK then
        dfhack.printerr(('antfarm_blueprint: %s returned %s'):format(cmd, tostring(status)))
        local first = output:match('[^\n]+') or 'no output'
        dfhack.printerr('  ' .. first)
        return {ok = false, reason = 'quickfort reported failure: ' .. first:sub(1, 200),
                effective = 0, output = output}
    end

    local completed = output:find('successfully completed', 1, true) ~= nil
    local effective, wasted = 0, 0
    for label, value in output:gmatch('\n%s+([^:\n]+):%s*(%d+)') do
        local n = tonumber(value) or 0
        if is_progress(label) then effective = effective + n else wasted = wasted + n end
    end

    for line in output:gmatch('[^\n]+') do
        if line:find('^%s*%*') or line:lower():find('error') then print('  ' .. line) end
    end

    if not completed then
        return {ok = false, reason = 'quickfort did not report completion',
                effective = effective, output = output}
    end
    return {ok = true, effective = effective, wasted = wasted, output = output}
end

-- The fort's front door. /surface1 designates two down-stairs on the surface above
-- the central shaft, but DF can drop them ("damp stone located"). A live fort then
-- reached its shaft only through vent ramps, lost that route, and left one dwarf
-- starving below with the picks while six stood on the surface beside the food.
-- Nothing else ever puts these back, so check them on every poll.
--
-- /surface2 lays stockpiles over the same tiles. Laid before the stairs are dug, they
-- stop them for good: DF cancels the job ("Inappropriate dig square") every time. A
-- fort starved in two halves that way, so the stockpile gives up those tiles.
local ENTRANCE_DX = {-1, 1}     -- /surface_clear_small's two `j` tiles
local MAX_ENTRANCE_TRIES = 5

-- What stands on a tile: the building that is really in the way, or nil; and the
-- stockpile marked out there, if that is all there is.
local function obstacle_at(x, y, z)
    local ok, b = pcall(dfhack.buildings.findAtTile, xyz2pos(x, y, z))
    if not ok or not b then return nil end
    local okt, kind = pcall(function() return b:getType() end)
    if okt and kind == df.building_type.Stockpile then return nil, b end
    if okt and kind == df.building_type.Civzone then return nil end
    return b
end

-- Take one tile out of a stockpile; the rest of it, and what lies there, stays.
local function release_tile(pile, x, y, z)
    return pcall(function()
        local room = pile.room
        room.extents[(x - room.x) + (y - room.y) * room.width] = 0
        dfhack.maps.getTileBlock(x, y, z).occupancy[x % 16][y % 16].building = 0
    end)
end

-- ---------------------------------------------------------------- --
-- lost work                                                        --
-- ---------------------------------------------------------------- --

-- A step counts as done once it is applied, but what it laid down can still go: DF
-- drops a cancelled job together with its building, a troll knocks a door in, and
-- quickfort leaves out every tile it finds covered. Two forts never got the wall their
-- roof ramp leans on, so nobody could climb up and 49 floors held the plan for a year.
--
-- Quickfort leaves alone what already stands, so applying a finished step's #build
-- sections again adds only what is missing.

-- The #build sections behind each blueprint in Dreamfort's file, with the levels its
-- meta blueprint moves up or down first: {['/surface7'] = {{label=, dz=}, ...}}.
function build_sections(csv_text)
    local mode, members, current, dz = {}, {}, nil, 0
    for line in (csv_text .. '\n'):gmatch('(.-)\r?\n') do
        local kind, label = line:match('^"?#(%a+) label%(([%w_]+)%)')
        if kind then
            mode[label] = kind
            current, dz = kind == 'meta' and {} or nil, 0
            members['/' .. label] = current or {{label = label, dz = 0}}
        elseif line:match('^"?#%a') then
            current = nil
        elseif current then
            local dir, n = line:match('^#([<>])(%d*)')
            if dir then dz = dz + (dir == '<' and 1 or -1) * (tonumber(n) or 1) end
            local member = line:match('^[%w_]+/([%w_]+)')
            if member then table.insert(current, {label = member, dz = dz}) end
        end
    end
    local out = {}
    for bp, list in pairs(members) do
        out[bp] = {}
        for _, m in ipairs(list) do
            if mode[m.label] == 'build' then table.insert(out[bp], m) end
        end
    end
    return out
end

local sections

local function step_builds(step)
    if not sections then
        local f = io.open('blueprints/' .. DREAMFORT, 'r')
        if not f then return {} end
        sections = build_sections(f:read('*a'))
        f:close()
    end
    if not step.parts then return sections[step.bp] or {} end
    local out = {}
    for _, part in ipairs(step.parts) do
        for _, m in ipairs(sections[part] or {}) do table.insert(out, m) end
    end
    return out
end

-- DF gives a building its material by distance, not by whether anyone can get there. A
-- boulder in a sealed pocket then holds the job for good: it is not suspended, it has its
-- item, and nobody ever takes it. Set that boulder aside and drop the building; the
-- touch-up, or whichever module placed it, puts it down again with another.
local MAX_DROPPED = 20

function drop_unreachable()
    local common = reqscript('antfarm_common')
    local home, stuck = {}, {}
    for _, u in ipairs(common.citizens()) do
        home[common.walk_group(u.pos.x, u.pos.y, u.pos.z)] = true
    end
    if next(home) == nil then return 0 end
    for _, b in ipairs(df.global.world.buildings.all) do
        local job = #b.jobs > 0 and b.jobs[0]
        if job and job.job_type == df.job_type.ConstructBuilding and #stuck < MAX_DROPPED then
            for i = 0, #job.items - 1 do
                local it = job.items[i].item
                if it and it.flags.on_ground
                        and not home[common.walk_group(it.pos.x, it.pos.y, it.pos.z)] then
                    table.insert(stuck, {building = b, item = it})
                    break
                end
            end
        end
    end
    for _, s in ipairs(stuck) do
        s.item.flags.forbid = true
        pcall(dfhack.buildings.deconstruct, s.building)
    end
    return #stuck
end

local MAX_TOUCH_UPS = 3

-- Rebuild what finished steps have lost. A section that will not stay up is left alone
-- after a few tries. Returns how many buildings were placed.
function touch_up(plan)
    if not plan.levels or not plan.anchor then return 0 end
    plan.touched = plan.touched or {}
    drop_unreachable()
    local placed, changed = 0, false
    for i = 1, math.min(plan.step - 1, #PLAN) do
        local z = plan.levels[PLAN[i].level]
        for _, m in ipairs(z and step_builds(PLAN[i]) or {}) do
            local cursor = ('%d,%d,%d'):format(plan.anchor.x, plan.anchor.y, z + m.dz)
            local ok, output = pcall(dfhack.run_command_silent,
                ('quickfort run %s -n /%s --cursor %s -d -v'):format(DREAMFORT, m.label, cursor))
            output = ok and output or ''
            local missing = tonumber(output:match('Buildings designated: (%d+)')) or 0
            -- Only a stockpile in the way: the building was planned there, the stock can
            -- lie elsewhere. Not for floors, which Dreamfort does lay under stockpiles.
            local covered = {}
            for what, sx, sy, sz in output:gmatch('no room for ([^\n]-) at %((%d+), (%d+), (%d+)%)') do
                local at = {tonumber(sx), tonumber(sy), tonumber(sz)}
                local building, pile = obstacle_at(at[1], at[2], at[3])
                if pile and not building and what ~= 'Floor' then
                    table.insert(covered, {pile, at[1], at[2], at[3]})
                end
            end
            local tries = plan.touched[m.label] or 0
            if missing + #covered == 0 then
                if tries > 0 then plan.touched[m.label], changed = nil, true end
            elseif tries < MAX_TOUCH_UPS then
                for _, c in ipairs(covered) do release_tile(c[1], c[2], c[3], c[4]) end
                local r = run_quickfort('run', '/' .. m.label, cursor)
                placed = placed + (r.effective or 0)
                plan.touched[m.label], changed = tries + 1, true
            end
        end
    end
    if changed then save_plan() end
    return placed
end

function ensure_entrance(plan)
    if not plan.levels or not plan.anchor or plan.step <= 2 then return 0 end
    local S = df.tiletype_shape
    local z, y = plan.levels.surface, plan.anchor.y
    local tiles, blocked = {}, {}
    for _, dx in ipairs(ENTRANCE_DX) do
        local x = plan.anchor.x + dx
        local block = dfhack.maps.getTileBlock(x, y, z)
        if not block then return 0 end
        local shape = df.tiletype.attrs[block.tiletype[x % 16][y % 16]].shape
        local des = block.designation[x % 16][y % 16]
        if shape == S.STAIR_DOWN or shape == S.STAIR_UPDOWN then
            plan.entrance_tries = 0     -- a working door; a later loss starts afresh
            return 0
        end
        if des.dig ~= df.tile_dig_designation.No then return 0 end   -- on its way
        local building, pile = obstacle_at(x, y, z)
        if building then table.insert(blocked, building) end
        table.insert(tiles, {x = x, block = block, des = des, pile = pile,
                             floor = not building and shape ~= S.WALL and shape ~= S.EMPTY})
    end
    if (plan.entrance_tries or 0) >= MAX_ENTRANCE_TRIES then return 0 end
    for _, job in utils.listpairs(df.global.world.jobs.list) do
        local ok, here = pcall(function()
            return job.pos.z == z and job.pos.y == y
                and (job.pos.x == tiles[1].x or job.pos.x == tiles[2].x)
        end)
        if ok and here then return 0 end
    end
    local placed = 0
    for _, t in ipairs(tiles) do
        if t.floor then
            if t.pile then release_tile(t.pile, t.x, y, z) end
            t.des.dig = df.tile_dig_designation.DownStair
            t.block.flags.designated = true
            placed = placed + 1
        end
    end
    -- Both tiles built over: no workshop is worth the only way in. Take one down;
    -- a later poll finds the tile free.
    if placed == 0 and #blocked == #tiles then
        pcall(dfhack.buildings.deconstruct, blocked[1])
        print('antfarm_blueprint: both surface stair tiles are built over; removing one building')
    end
    if placed > 0 or #blocked == #tiles then
        plan.entrance_tries = (plan.entrance_tries or 0) + 1
        print(('antfarm_blueprint: surface stairs were missing; designated %d again (try %d/%d)')
            :format(placed, plan.entrance_tries, MAX_ENTRANCE_TRIES))
        save_plan()
    end
    return placed
end

-- The other thing Dreamfort assumes about a farming level one z below the surface:
-- /farming_link's stockpile links press `<` once to reach the surface. Deeper, the
-- cursor lands on bare dirt, nothing can be selected, and the game stays in the
-- link menu with its clock stopped. Those are the only z-crossing query keys in the
-- whole file, so generate that one section with the `<` the real depth needs.
local LINK_FILE = 'antfarm_farming_link.csv'

function link_blueprint_text(csv_text, label, depth)
    local out, inside = {}, false
    for line in (csv_text .. '\n'):gmatch('(.-)\r?\n') do
        if line:find('label(' .. label .. ')', 1, true) then
            inside = true
        elseif inside and (line:find('^#') or line:find('^"#')) then
            break
        end
        if inside then
            local fixed = line:gsub('<&', ('<'):rep(depth) .. '&')
            table.insert(out, fixed)
        end
    end
    if #out == 0 then return nil end
    return table.concat(out, '\n') .. '\n'
end

local function write_link_blueprint(label, depth)
    local src = io.open('blueprints/' .. DREAMFORT, 'r')
    if not src then return false, 'could not read ' .. DREAMFORT end
    local text = link_blueprint_text(src:read('*a'), label, depth)
    src:close()
    if not text then return false, 'no label ' .. label .. ' in ' .. DREAMFORT end
    local out = io.open('blueprints/' .. LINK_FILE, 'w')
    if not out then return false, 'could not write ' .. LINK_FILE end
    out:write(text)
    out:close()
    return true
end

-- Run a step's blueprint. A meta blueprint cannot skip a section, so a step with
-- a level-crossing link runs its sections one by one when the level is deeper than
-- Dreamfort expects. Links only move stock around: a failed one is a warning, never
-- a reason to hold back the farm plots behind it.
local function run_step_blueprint(step, plan, cursor, repeat_arg)
    local depth = plan.levels.surface - plan.levels.farming
    if not step.parts or depth <= 1 then
        return run_quickfort('run', step.bp, cursor, repeat_arg)
    end
    local total = {ok = true, effective = 0}
    for _, part in ipairs(step.parts) do
        local r = run_quickfort('run', part, cursor)
        if not r.ok then return r end
        total.effective = total.effective + r.effective
    end
    local wrote, why = write_link_blueprint(step.link, depth)
    if wrote then
        local r = run_quickfort('run', '/' .. step.link, cursor, nil, LINK_FILE)
        if not r.ok then why = r.reason end
    end
    if why then total.link_problem = tostring(why) end
    return total
end

-- Dreamfort's miasma vents are channels from the surface into a farming level one
-- z below it, and some farming rooms are only reachable through them. We farm
-- deeper than that (MIN_FARMING_DEPTH), so the channels stopped a level short: a
-- live fort sealed 17 designated tiles, held /farming2 for 25 minutes and never
-- placed a farm plot while food ran out. Repeat the same channels down to the
-- level above farming, which also makes the vents reach the farms as intended.
function extend_vents(plan)
    if plan.vents_extended or not plan.levels or not plan.anchor then return 0 end
    local tiles = 0
    for z = plan.levels.surface - 1, plan.levels.farming + 1, -1 do
        local r = run_quickfort('run', '/surface_channel',
                                ('%d,%d,%d'):format(plan.anchor.x, plan.anchor.y, z))
        if not r.ok then return tiles, r.reason end
        tiles = tiles + r.effective
    end
    plan.vents_extended = true
    return tiles
end

-- Lay the central shaft again. Tiles that are already stairs are left alone, so this
-- only fills in what DF dropped or a cave-in took. For antfarm_rescue, when citizens
-- cannot reach their food. Returns how many tiles were designated.
function repair_shaft(plan)
    local index
    for i, step in ipairs(PLAN) do if step.repeat_down then index = i end end
    if not index or not plan.levels or plan.step <= index then return 0 end
    local cursor = cursor_arg(plan, PLAN[index].level)
    if not cursor then return 0 end
    local span = (plan.levels.surface - 1) - plan.levels.industry + 1
    local r = run_quickfort('run', PLAN[index].bp, cursor,
                            'down,' .. math.max(1, math.ceil(span / 2)))
    return r.ok and r.effective or 0
end

-- Levels of the central shaft that cannot be walked to from the surface, although their
-- stairs are dug. Every level below the first one listed is out of reach too.
function severed_levels(plan)
    local out = {}
    if not plan.levels or not plan.anchor or plan.step <= 4 then return out end
    local ax, ay = plan.anchor.x, plan.anchor.y
    local function groups(z)
        local set, any = {}, false
        for _, o in ipairs({{-1, 0}, {1, 0}, {0, -1}, {0, 1}}) do
            local block = dfhack.maps.getTileBlock(ax + o[1], ay + o[2], z)
            local g = block and block.walkable[(ax + o[1]) % 16][(ay + o[2]) % 16] or 0
            if g ~= 0 then set[g], any = true, true end
        end
        return set, any
    end
    local home, known = groups(plan.levels.surface)
    if not known then return out end
    for z = plan.levels.surface - 1, plan.levels.industry, -1 do
        local here, dug = groups(z)
        local joined = not dug
        for g in pairs(here) do if home[g] then joined = true end end
        if not joined then table.insert(out, z) end
    end
    return out
end

-- The surface stairs can only be dug from the surface. When the picks are below, dig
-- the other way: a ramp cut from the top of the shaft opens the floor above it, and a
-- dwarf walks up and out. Returns the number of tiles designated.
function dig_out(plan)
    if not plan.levels or not plan.anchor or plan.step <= 2 then return 0 end
    local S = df.tiletype_shape
    local top, y = plan.levels.surface, plan.anchor.y
    local function shape_at(x, z)
        local block = dfhack.maps.getTileBlock(x, y, z)
        return block and df.tiletype.attrs[block.tiletype[x % 16][y % 16]].shape, block
    end
    for _, dx in ipairs(ENTRANCE_DX) do
        local stair, x = shape_at(plan.anchor.x + dx, top - 1), plan.anchor.x + 2 * dx
        local wall, block = shape_at(x, top - 1)
        local above = shape_at(x, top)
        local building, pile = obstacle_at(x, y, top)
        if (stair == S.STAIR_UP or stair == S.STAIR_UPDOWN) and wall == S.WALL
                and above ~= S.WALL and above ~= S.EMPTY and above ~= S.RAMP_TOP
                and not building then
            if pile then release_tile(pile, x, y, top) end
            local des = block.designation[x % 16][y % 16]
            if des.dig ~= df.tile_dig_designation.No then return 0 end
            des.dig = df.tile_dig_designation.Ramp
            block.flags.designated = true
            return 1
        end
    end
    return 0
end

-- The game must actually be on the map before quickfort touches anything.
-- Ported from df-ai ai.cpp is_dwarfmode_viewscreen(): applying a blueprint
-- while a menu is open sends its keystrokes into that menu.
local function game_is_drivable()
    local ok, ui = pcall(reqscript, 'antfarm_ui')
    if ok and ui and ui.is_dwarfmode then
        local ok2, drivable = pcall(ui.is_dwarfmode)
        if ok2 then return drivable end
    end
    -- antfarm_ui unavailable: fall back to the map check alone.
    return dfhack.isMapLoaded()
end

local function record_warning(plan, step, index, text)
    table.insert(plan.warnings, {step = index, bp = step.bp, note = text})
    while #plan.warnings > 12 do table.remove(plan.warnings, 1) end
    dfhack.printerr(('antfarm_blueprint: step %d (%s) %s'):format(index, step.bp, text))
end

function apply_step(index, force, ahead)
    local plan = load_plan()
    local step = PLAN[index]
    if not step then
        print('antfarm_blueprint: the checklist is complete.')
        return false
    end
    if not plan.anchor or not plan.levels then
        dfhack.printerr('antfarm_blueprint: no anchor set. Put the cursor where the '
            .. 'central stairs should go and run: antfarm_blueprint here'
            .. '  (or: antfarm_blueprint autostart)')
        return false
    end

    if not game_is_drivable() then
        print('antfarm_blueprint: the game is not on the map right now '
              .. '(menu, popup or pause screen); holding step ' .. index .. '.')
        return false
    end

    local open, why = gate_open(step, plan)
    if not open and not force then
        print(('antfarm_blueprint: step %d (%s) held -- %s'):format(index, step.bp, why))
        return false
    end

    local cursor = cursor_arg(plan, step.level)
    if not cursor then
        dfhack.printerr('antfarm_blueprint: no z-level surveyed for ' .. step.level)
        return false
    end

    print(('antfarm_blueprint: step %d/%d  %s (%s level) -- %s')
        :format(index, #PLAN, step.bp, step.level, step.note))

    -- Only a meeting area can become a location.
    if step.bp == '/guildhall4' then
        local okh, err = pcall(function() reqscript('antfarm_locations').open_halls() end)
        if not okh then dfhack.printerr('antfarm_blueprint: guildhall rooms: ' .. tostring(err)) end
    end

    -- /central_stairs lays two levels per application; repeat it from just
    -- below the surface all the way down to the industry level so every level
    -- in between is joined. Overlapping the farming level's own stairs is
    -- harmless -- it is the same designation on the same tile.
    local repeat_arg
    if step.repeat_down then
        local span = (plan.levels.surface - 1) - plan.levels.industry + 1
        repeat_arg = 'down,' .. math.max(1, math.ceil(span / 2))
    end

    -- Once per step. A retry re-importing them took a live fort from 63 work
    -- orders to 99 in under a minute.
    plan.orders_applied = plan.orders_applied or {}
    if step.orders and not plan.orders_applied[tostring(index)] then
        local o = run_quickfort('orders', step.bp, cursor, repeat_arg)
        if o.ok then plan.orders_applied[tostring(index)] = true end
    end
    local result = run_step_blueprint(step, plan, cursor, repeat_arg)

    -- Whatever a query left open is ours to close, or the game clock stays stopped.
    pcall(function()
        if df.global.ui.main.mode ~= df.ui_sidebar_mode.Default then
            reqscript('antfarm_ui').arm_stray_cleanup()
        end
    end)

    if result.link_problem then
        record_warning(plan, step, index, 'stockpile links not all set -- ' .. result.link_problem)
    end

    local attempts = (plan.attempts[tostring(index)] or 0) + 1
    plan.attempts[tostring(index)] = attempts

    if not result.ok then
        -- Hold the step and retry, but not forever. A query that half ran cannot
        -- succeed on a second pass over stockpiles it already configured, and
        -- holding here keeps every later step, farm plots included, from the fort.
        -- Moving on is loud: whatever failed is recorded as missing.
        record_warning(plan, step, index, 'failed -- ' .. tostring(result.reason))
        plan.last_run = os.time()
        if attempts < MAX_STEP_ATTEMPTS or force then
            save_plan()
            return false
        end
        record_warning(plan, step, index,
            ('still failing after %d attempts; moving on -- part of it is NOT there'):format(attempts))
        result.effective = 1
    end

    if result.effective == 0 and not force then
        if attempts < MAX_STEP_ATTEMPTS then
            -- Quickfort said "successfully completed" and touched nothing. The
            -- usual causes are transient (the level is not dug yet, materials
            -- are missing), so hold the step and try again next cycle.
            plan.last_run = os.time()
            save_plan()
            print(('antfarm_blueprint: step %d (%s) affected 0 tiles; '
                   .. 'retrying (attempt %d/%d)')
                  :format(index, step.bp, attempts, MAX_STEP_ATTEMPTS))
            return false
        end
        -- Out of retries. Move on rather than wedging the whole build, but
        -- record it loudly: something this step should have built is missing.
        record_warning(plan, step, index,
            ('affected 0 tiles after %d attempts; moving on -- whatever it '
             .. 'builds is NOT there'):format(attempts))
    end

    if step.bp == '/surface2' then
        local _, why = extend_vents(plan)
        if why then record_warning(plan, step, index, 'vents not extended -- ' .. tostring(why)) end
    end

    plan.last_run = os.time()
    plan.ahead = plan.ahead or {}
    if ahead then
        plan.ahead[tostring(index)] = true
    else
        plan.step = index + 1
        while plan.ahead[tostring(plan.step)] do plan.step = plan.step + 1 end
        plan.gate_since = 0
        plan.gate_pending = -1
        plan.stalled = false
        plan.stall_reason = nil
    end
    save_plan()

    -- Import an orders library once the fort is far enough along to use it.
    for _, ol in ipairs(ORDER_LIBS) do
        if plan.step > ol.after and not plan.orders_done[ol.lib] then
            print('  > orders import ' .. ol.lib .. '  (' .. ol.note .. ')')
            local ok, reason = import_order_library(ol.lib)
            if not ok then
                dfhack.printerr(('antfarm_blueprint: orders import %s failed (%s); '
                    .. 'will retry after a later build step'):format(ol.lib, reason))
            end
        end
    end
    save_plan()

    -- Freshly placed workshops are worthless until someone builds them.
    pcall(dfhack.run_command, 'prioritize ConstructBuilding')
    return true
end

function skip_step()
    local plan = load_plan()
    local old_step = plan.step
    if old_step > #PLAN then
        print('antfarm_blueprint: the checklist is already complete.')
        return false
    end
    plan.step = old_step + 1
    while (plan.ahead or {})[tostring(plan.step)] do plan.step = plan.step + 1 end
    plan.last_run = os.time()
    plan.gate_since = 0
    plan.gate_pending = -1
    plan.stalled = false
    plan.stall_reason = nil
    save_plan()
    print(('antfarm_blueprint: skipped step %d (%s); now at step %d/%d'):format(
        old_step, PLAN[old_step] and PLAN[old_step].bp or 'unknown', plan.step, #PLAN))
    return true
end

-- ---------------------------------------------------------------- --
-- picking a site without a human                                    --
-- ---------------------------------------------------------------- --
-- The guided build used to require someone to place the cursor and type
-- `antfarm_blueprint here`. Nothing ever did, so on an unattended stream the
-- checklist sat at "not anchored" forever and the fort never got built. This
-- picks a site the way a player would: start where the dwarves actually are,
-- try a few offsets around them, and take the best one the survey accepts.

-- Where the fortress currently lives: the average position of its citizens,
-- which on a fresh embark is the wagon.
local function citizen_centroid()
    local n, sx, sy = 0, 0, 0
    local ok = pcall(function()
        local active = df.global.world.units.active
        for i = 0, #active - 1 do
            local u = active[i]
            local is_cit = select(2, pcall(dfhack.units.isCitizen, u))
            local alive = select(2, pcall(dfhack.units.isActive, u))
            if is_cit and alive then
                n = n + 1
                sx = sx + u.pos.x
                sy = sy + u.pos.y
            end
        end
    end)
    if not ok or n == 0 then return nil end
    return math.floor(sx / n), math.floor(sy / n)
end

-- Candidate anchors: the centroid first, then a ring at one footprint out, so
-- a site rejected for water or shallow rock has somewhere to move to.
local function candidate_anchors(cx, cy)
    local mx, my = dfhack.maps.getTileSize()
    local half = math.floor(FOOTPRINT / 2) + 2
    local out = {{x = cx, y = cy}}
    local step = FOOTPRINT
    for _, d in ipairs({{1,0},{-1,0},{0,1},{0,-1},{1,1},{1,-1},{-1,1},{-1,-1}}) do
        table.insert(out, {x = cx + d[1] * step, y = cy + d[2] * step})
    end
    -- Drop anything whose footprint would hang off the map.
    local keep = {}
    for _, c in ipairs(out) do
        if c.x - half >= 1 and c.y - half >= 1 and c.x + half < mx - 1 and c.y + half < my - 1 then
            table.insert(keep, c)
        end
    end
    return keep
end

-- Survey every candidate and score it. Returns the best {x, y, levels, report,
-- quality, score} or nil plus the reasons each candidate was rejected.
function best_anchor(cx, cy, min_quality)
    min_quality = min_quality or 70
    local rejected = {}
    local best
    for _, c in ipairs(candidate_anchors(cx, cy)) do
        local levels, report = survey(c.x, c.y)
        local mode = plan_farming_mode
        if not levels then
            table.insert(rejected, ('%d,%d: %s'):format(c.x, c.y, tostring(report)))
        else
            local quality = footprint_quality(c.x, c.y, levels.surface)
            -- Prefer a usable footprint, then staying near the dwarves: a
            -- perfect site half the map away means a long haul for every item
            -- the fort starts with.
            local dist = math.abs(c.x - cx) + math.abs(c.y - cy)
            local score = quality - dist * 0.05
            if quality < min_quality then
                table.insert(rejected, ('%d,%d: footprint only %d%% usable')
                    :format(c.x, c.y, quality))
            elseif not best or score > best.score then
                best = {x = c.x, y = c.y, levels = levels, report = report,
                        quality = quality, score = score, farming_mode = mode}
            end
        end
    end
    return best, rejected
end

-- Anchor the fort somewhere sensible and start building. Idempotent: calling it
-- on a fort that is already anchored just makes sure auto mode is running.
-- Start the plan at a new spot. Everything it remembered was about the old one: orders
-- counted as placed, attempts, warnings, lost buildings.
local function found(x, y, levels, farming_mode)
    local old = load_plan()
    antfarm_plan = default_plan()
    antfarm_plan.fort, antfarm_plan.auto = old.fort, old.auto
    antfarm_plan.anchor = {x = x, y = y}
    antfarm_plan.levels = levels
    antfarm_plan.farming_mode = farming_mode
    save_plan()
end

function autostart(min_quality)
    if not dfhack.isMapLoaded() then
        dfhack.printerr('antfarm_blueprint: no fortress map loaded')
        return false
    end
    local plan = load_plan()
    if plan.anchor and plan.levels then
        if not plan.auto then set_auto(true) end
        print(('antfarm_blueprint: already anchored at %d,%d (step %d/%d); auto is on.')
            :format(plan.anchor.x, plan.anchor.y, plan.step, #PLAN))
        return true
    end

    local cx, cy = citizen_centroid()
    if not cx then
        local mx, my = dfhack.maps.getTileSize()
        cx, cy = math.floor(mx / 2), math.floor(my / 2)
        print('antfarm_blueprint: no citizens found; searching from the map centre.')
    else
        print(('antfarm_blueprint: searching for a site around the dwarves at %d,%d')
            :format(cx, cy))
    end

    local best, rejected = best_anchor(cx, cy, min_quality)
    if not best then
        dfhack.printerr('antfarm_blueprint: no usable site found near the dwarves.')
        for _, r in ipairs(rejected) do dfhack.printerr('  rejected ' .. r) end
        dfhack.printerr('  Place the cursor somewhere better and run: antfarm_blueprint here')
        return false
    end

    found(best.x, best.y, best.levels, best.farming_mode)

    print(('antfarm_blueprint: anchored at %d,%d  (footprint %d%% usable)')
        :format(best.x, best.y, best.quality))
    print('  ' .. best.report)
    set_auto(true)
    return true
end

-- ---------------------------------------------------------------- --
-- getting unstuck                                                   --
-- ---------------------------------------------------------------- --
-- "Digging designation cancelled: damp stone located" repeats forever: the
-- designation stays, the miner refuses it, and the gate never clears. df-ai
-- treats DIG_CANCEL_DAMP as a pause to be dismissed; that stops the popups but
-- not the stall. Removing the designations that touch water is the actual fix.

local function tile_is_wet(x, y, z)
    local block, des, tt = tile_at(x, y, z)
    if not block then return false end
    if des.water_table then return true end
    if des.flow_size and des.flow_size > 0 then return true end
    local mat = df.tiletype.attrs[tt].material
    return mat == df.tiletype_material.MAGMA or mat == df.tiletype_material.POOL
        or mat == df.tiletype_material.RIVER or mat == df.tiletype_material.BROOK
end

-- Would digging this tile let water in? Water beside it on the same level does, and so
-- does an aquifer on any side. A pond overhead, or one below, does not: a dug tile
-- keeps its ceiling and its floor. DF calls that "damp" and drops the order all the same.
local function would_flood(x, y, z, dig)
    for dx = -1, 1 do
        for dy = -1, 1 do
            if tile_is_wet(x + dx, y + dy, z) then return true end
        end
    end
    for _, dz in ipairs({1, -1}) do
        local _, des = tile_at(x, y, z + dz)
        if des and des.water_table then return true end
    end
    if dig == df.tile_dig_designation.Default then return false end
    return tile_is_wet(x, y, z + 1) or tile_is_wet(x, y, z - 1)
end

-- Undesignate dig orders on tiles next to water (in any of the 6 directions).
-- Returns how many were cleared.
function unstick(levels)
    if not dfhack.isMapLoaded() then
        dfhack.printerr('antfarm_blueprint: no fortress map loaded')
        return 0
    end
    local plan = load_plan()
    levels = levels or plan.levels
    if not levels then
        dfhack.printerr('antfarm_blueprint: no surveyed levels; nothing to sweep.')
        return 0
    end
    local zs = fort_zlevels(levels)
    local cleared, looked = 0, 0
    local blocks = df.global.world.map.map_blocks
    for i = 0, #blocks - 1 do
        local block = blocks[i]
        if block and zs[block.map_pos.z] then
            for bx = 0, 15 do
                for by = 0, 15 do
                    local des = block.designation[bx][by]
                    if des.dig ~= df.tile_dig_designation.No then
                        looked = looked + 1
                        if looked > UNSTICK_CAP then
                            print(('antfarm_blueprint: unstick stopped at %d tiles examined '
                                   .. '(cap); run it again to continue.'):format(UNSTICK_CAP))
                            return cleared
                        end
                        local x = block.map_pos.x + bx
                        local y = block.map_pos.y + by
                        local z = block.map_pos.z
                        if would_flood(x, y, z, des.dig) then
                            des.dig = df.tile_dig_designation.No
                            block.flags.designated = true
                            cleared = cleared + 1
                        end
                    end
                end
            end
        end
    end
    if cleared > 0 then
        print(('antfarm_blueprint: cleared %d dig designation(s) touching water.')
            :format(cleared))
    end
    return cleared
end

-- Cancel every suspended construction job and take away its unbuilt site. Only for the
-- operator (`antfarm_blueprint cancel_stuck`): most of them are doors and coffins that wait
-- for a mason, and nothing lays them out again.
function cancel_suspended_builds(zs)
    if not dfhack.isMapLoaded() then return 0 end
    local plan = load_plan()
    zs = zs or (plan.levels and fort_zlevels(plan.levels))
    -- Collect first. Removing a job frees the list node the loop stands on, and the next
    -- step then reads freed memory: that took the whole game down.
    local suspended = {}
    for _, job in utils.listpairs(df.global.world.jobs.list) do
        if job and job.job_type == df.job_type.ConstructBuilding and job.flags and job.flags.suspend then
            local ok, z = pcall(function() return job.pos.z end)
            if not zs or (ok and z and zs[z]) then table.insert(suspended, job) end
        end
    end
    local count = 0
    for _, job in ipairs(suspended) do
        local bld = dfhack.job.getHolder(job)
        -- Taking the site away takes its job with it.
        if bld and not bld.flags.exists then
            pcall(dfhack.buildings.deconstruct, bld)
        else
            pcall(dfhack.job.removeJob, job)
        end
        count = count + 1
    end
    if count > 0 then
        print(('antfarm_blueprint: cancelled %d suspended construction job(s).'):format(count))
    end
    return count
end

-- Try to get a held gate moving again. Cheap remediations first.
-- The backstop for a gate nothing can ever clear: every tile left on the gate's
-- own levels is walled in, with no job and nothing walkable beside it, on a level
-- dwarves have already reached. Only then are the designations dropped. A level
-- not reached yet looks the same, and it is why lower levels are never touched.
function clear_sealed(plan, scope)
    local zs = fort_zlevels((function()
        local sc = {}
        for _, name in ipairs(scope) do
            if plan.levels[name] then sc[name] = plan.levels[name] end
        end
        return sc
    end)())
    local working = {}
    for _, job in utils.listpairs(df.global.world.jobs.list) do
        local ok, key = pcall(function() return job.pos.x .. ',' .. job.pos.y .. ',' .. job.pos.z end)
        if ok then working[key] = true end
    end
    local function walkable(x, y, z)
        local b = dfhack.maps.getTileBlock(x, y, z)
        return b ~= nil and b.walkable ~= nil and b.walkable[x % 16][y % 16] > 0
    end
    local sealed, reached = {}, false
    local blocks = df.global.world.map.map_blocks
    for i = 0, #blocks - 1 do
        local block = blocks[i]
        if block and zs[block.map_pos.z] then
            local z = block.map_pos.z
            for bx = 0, 15 do
                for by = 0, 15 do
                    if block.walkable and block.walkable[bx][by] > 0 then reached = true end
                    local des = block.designation[bx][by]
                    if des.dig ~= df.tile_dig_designation.No then
                        local x, y = block.map_pos.x + bx, block.map_pos.y + by
                        if working[x .. ',' .. y .. ',' .. z] then return 0 end
                        for dx = -1, 1 do
                            for dy = -1, 1 do
                                for dz = -1, 1 do
                                    if walkable(x + dx, y + dy, z + dz) then return 0 end
                                end
                            end
                        end
                        table.insert(sealed, des)
                    end
                end
            end
        end
    end
    if not reached then return 0 end
    for _, des in ipairs(sealed) do des.dig = df.tile_dig_designation.No end
    return #sealed
end

-- DF drops a digging order when the miner finds damp stone, and says so once. Under a
-- pond that took the three tiles joining the north rooms to the rest: 100 designations
-- behind them stood for good, and no farm was ever laid out. Known damp stone can be dug,
-- so do what a player does and designate it again, unless water would come in.
local DIG_BLUEPRINT = {farming = '/farming1', industry = '/industry1', services = '/services1',
                       guildhall = '/guildhall1', suites = '/suites1', apartments = '/apartments1'}
local DIG_REACH = 40        -- no level of Dreamfort is wider
local MAX_REDIGS = 60       -- each row dug can turn up the next damp one
local REDIG_EVERY_SEC = 30

function redesignate(plan, scope)
    local working = {}
    for _, job in utils.listpairs(df.global.world.jobs.list) do
        local ok, key = pcall(function() return job.pos.x .. ',' .. job.pos.y .. ',' .. job.pos.z end)
        if ok then working[key] = true end
    end
    local function designated(z)
        local out = {}
        for x = plan.anchor.x - DIG_REACH, plan.anchor.x + DIG_REACH do
            for y = plan.anchor.y - DIG_REACH, plan.anchor.y + DIG_REACH do
                local block, des = tile_at(x, y, z)
                if block and des.dig ~= df.tile_dig_designation.No then
                    out[x .. ',' .. y .. ',' .. z] = {x = x, y = y, des = des}
                end
            end
        end
        return out
    end
    plan.redug = plan.redug or {}
    local total = 0
    for _, level in ipairs(scope) do
        local z, bp = plan.levels[level], DIG_BLUEPRINT[level]
        if z and bp and (plan.redug[level] or 0) < MAX_REDIGS then
            local before, added = designated(z), 0
            pcall(dfhack.run_command_silent, ('quickfort run %s -n %s --cursor %d,%d,%d')
                :format(DREAMFORT, bp, plan.anchor.x, plan.anchor.y, z))
            for key, t in pairs(designated(z)) do
                if not before[key] then
                    if working[key] or would_flood(t.x, t.y, z, t.des.dig) then
                        t.des.dig = df.tile_dig_designation.No
                    else
                        added = added + 1
                    end
                end
            end
            if added > 0 then
                plan.redug[level] = (plan.redug[level] or 0) + 1
                total = total + added
            end
        end
    end
    if total > 0 then
        print(('antfarm_blueprint: %d tile(s) DF had dropped are to be dug again'):format(total))
        save_plan()
    end
    return total
end

local function remediate(plan, reason)
    print('antfarm_blueprint: build stalled -- ' .. tostring(reason))
    -- Suspended constructions are the commonest cause and the cheapest fix.
    pcall(dfhack.run_command, 'unsuspend')
    pcall(dfhack.run_command, 'unforbid', 'all')
    pcall(dfhack.run_command, 'prioritize -a Dig CarveFortification DetailWall '
                              .. 'ConstructBuilding DestroyBuilding')
    local cleared = unstick(plan.levels)
    if cleared > 0 then
        return ('cleared %d damp designation(s)'):format(cleared)
    end
    -- Forts already past /surface2 when this was added get their vents here.
    if plan.step > 5 then
        local vents = extend_vents(plan)
        if vents > 0 then return ('extended the vents through %d tile(s)'):format(vents) end
    end
    local step = PLAN[plan.step]
    if step then
        local sealed = clear_sealed(plan, step.gate_levels or {step.level})
        if sealed > 0 then
            record_warning(plan, step, plan.step,
                ('dropped %d sealed dig designation(s) nothing could reach'):format(sealed))
            plan.redug = plan.redug or {}
            for _, level in ipairs(step.gate_levels or {step.level}) do plan.redug[level] = MAX_REDIGS end
            return ('dropped %d sealed designation(s)'):format(sealed)
        end
    end
    return 'unsuspended constructions, unforbid items, and re-prioritised digging'
end

-- ---------------------------------------------------------------- --
-- auto mode                                                        --
-- ---------------------------------------------------------------- --

-- Seconds to let jobs get picked up before a 'build' step, or between retries of
-- a step that did nothing. Not applied to the rest: a 'none' step waits on nothing
-- and a 'dig' gate reads designations, which exist the moment they are placed.
-- Pacing every step cost a live embark four real minutes (about twenty game days)
-- before /surface2 gave anyone but the miners a job, with five of seven idle.
local MIN_STEP_INTERVAL = 60
local AUTO_POLL_SEC = 10
local TOUCH_UP_SEC = 600
local AUTO_FRAMES = 30         -- see antfarm_server: 'frames' is the only unit
                               -- that keeps running while the game is paused
local auto_timer
local auto_last = 0
-- Dreamfort moves goods out of its workshops with quantum stockpiles, each fed by a
-- minecart, and says after five of its blueprints: "remember to assign minecarts". Nobody
-- did. Blocks piled up in the masons' shops until they barely worked, every full stockpile
-- stayed full, and 33 of 37 dwarves had nothing to do.
local CARTS_EVERY_SEC = 60
local carts_last = 0

function assign_minecarts()
    local waiting = 0
    for _, route in ipairs(df.global.ui.hauling.routes) do
        if #route.stops > 0 and #route.vehicle_ids == 0 then waiting = waiting + 1 end
    end
    if waiting == 0 then return 0 end
    local free = 0
    for _, v in ipairs(df.global.world.vehicles.all) do
        if v.route_id == -1 then free = free + 1 end
    end
    if free == 0 then return 0 end
    pcall(dfhack.run_command_silent, 'assign-minecarts all -q')
    local left = 0
    for _, route in ipairs(df.global.ui.hauling.routes) do
        if #route.stops > 0 and #route.vehicle_ids == 0 then left = left + 1 end
    end
    if left < waiting then
        print(('antfarm_blueprint: %d hauling route(s) got a minecart'):format(waiting - left))
    end
    return waiting - left
end

local touch_last = 0
local redig_last = 0

local function wall_sec()
    local ok, ms = pcall(dfhack.getTickCount)
    if ok and ms then return ms / 1000 end
    return os.time()
end

-- A gate that is merely slow has a pending count that keeps falling. One that
-- is stuck -- unreachable designations, damp stone, suspended constructions --
-- sits on the same number forever, and the fort quietly stops building. Notice
-- that, try the cheap fixes, and record it where the dashboard can see it.
-- A handful of tiles or jobs that will not finish must not cost the fort its next
-- step. One stubborn tile held /farming2 for 40 minutes with 18 of 19 dwarves idle
-- and food running out. Small leftovers get a shorter wait, then are stepped past.
local GATE_LEFTOVER = 25
local LEFTOVER_STALL_SEC = 300

local function track_stall(plan, why, pending)
    local now = os.time()
    pending = pending or -1
    if plan.gate_since == 0 or plan.gate_pending < 0 or pending < plan.gate_pending then
        plan.gate_since = now
        plan.gate_pending = pending
        plan.stalls = 0
        plan.stalled = false
        plan.stall_reason = nil
        save_plan()
        return
    end
    local limit = (pending > 0 and pending <= GATE_LEFTOVER) and LEFTOVER_STALL_SEC or STALL_SEC
    if now - plan.gate_since < limit then return end

    plan.stalled = true
    plan.stalls = (plan.stalls or 0) + 1
    local did = remediate(plan, why)
    plan.stall_reason = ('%s -- no progress for %dm; %s')
        :format(why, math.floor((now - plan.gate_since) / 60), did)
    -- Give the remediation a full stall window to take effect before trying
    -- anything else, so this does not fire every poll.
    plan.gate_since = now
    save_plan()
end

-- Dreamfort's list is one line, but its levels do not wait for each other: a single wall
-- on the surface kept 53 of a fort's 72 dwarves idle and 38 without a bed, above an
-- apartment level that was dug and empty. While the next step is held and a good part of
-- the fort has nothing to do, furnish another level: the first later step whose own gate
-- is open and whose level has had all its earlier steps.
local AHEAD_FROM_STEP = 10      -- up to /industry2 every step leans on the one before
local AHEAD_IDLE_SHARE = 0.34
local AHEAD_EVERY_SEC = 300
local ahead_last = -AHEAD_EVERY_SEC

function step_ahead(plan, only_free)
    plan.ahead = plan.ahead or {}
    local held = {}
    for i = plan.step, #PLAN do
        local step = PLAN[i]
        if not plan.ahead[tostring(i)] then
            if i > plan.step and not held[step.level] and (step.free or not only_free)
                    and gate_open(step, plan) then
                return i
            end
            held[step.level] = true
        end
    end
    return nil
end

local function work_ahead(plan, now)
    if plan.step < AHEAD_FROM_STEP or now - ahead_last < AHEAD_EVERY_SEC then return end
    local index = step_ahead(plan, reqscript('antfarm_common').idle_share() < AHEAD_IDLE_SHARE)
    if not index then return end
    ahead_last = now
    print(('antfarm_blueprint: step %d is held; doing step %d meanwhile'):format(plan.step, index))
    apply_step(index, false, true)
end

local function auto_tick()
    local plan = load_plan()
    if not plan.auto then
        -- Drop the handle as the chain ends, or set_auto's `if not auto_timer`
        -- guard sees a stale one and never restarts the loop.
        auto_timer = nil
        return
    end

    -- Called every AUTO_FRAMES; only does work every AUTO_POLL_SEC of real time,
    -- so the cadence holds whatever the frame rate is doing.
    local now = wall_sec()
    if now - auto_last >= AUTO_POLL_SEC then
        auto_last = now
        if dfhack.isMapLoaded() and plan.anchor then pcall(ensure_entrance, plan) end
        if now - carts_last >= CARTS_EVERY_SEC and dfhack.isMapLoaded() and game_is_drivable() then
            carts_last = now
            local safe, err = pcall(assign_minecarts)
            if not safe then dfhack.printerr('antfarm_blueprint: minecarts: ' .. tostring(err)) end
        end
        if now - touch_last >= TOUCH_UP_SEC and dfhack.isMapLoaded() and game_is_drivable()
                and not reqscript('antfarm_common').threats().serious then
            touch_last = now
            local safe, n = pcall(touch_up, plan)
            if not safe then
                dfhack.printerr('antfarm_blueprint: touch-up failed: ' .. tostring(n))
            elseif n > 0 then
                print(('antfarm_blueprint: put back %d thing(s) finished steps had lost'):format(n))
            end
        end
        if dfhack.isMapLoaded() and plan.anchor and plan.step <= #PLAN then
            local step = PLAN[plan.step]
            local paced = step.gate == 'build' or (plan.attempts[tostring(plan.step)] or 0) > 0
            if not paced or os.time() - (plan.last_run or 0) >= MIN_STEP_INTERVAL then
                -- Guarded: an error in here used to propagate out of auto_tick
                -- and break the timeout chain, so auto mode stopped for the
                -- rest of the session without saying anything.
                -- First of all put back what DF dropped, or the gate opens on a level
                -- with a room missing.
                if step.gate == 'dig' and now - redig_last >= REDIG_EVERY_SEC then
                    redig_last = now
                    local okd, err = pcall(redesignate, plan, step.gate_levels or {step.level})
                    if not okd then
                        dfhack.printerr('antfarm_blueprint: digging again failed: ' .. tostring(err))
                    end
                end
                local safe, open, why, pending = pcall(gate_open, step, plan)
                if not safe then
                    dfhack.printerr('antfarm_blueprint: gate check failed for step '
                        .. tostring(plan.step) .. ': ' .. tostring(open))
                    open, why, pending = false, 'gate check error', -1
                end
                if open then
                    plan.gate_since = 0
                    plan.gate_pending = -1
                    plan.stalled = false
                    plan.stall_reason = nil
                    -- Moved on: look at the next step on the next frame poll
                    -- rather than the next AUTO_POLL_SEC.
                    if apply_step(plan.step, false) then auto_last = 0 end
                else
                    local was_stalled = plan.stalled
                    track_stall(plan, why, pending)
                    pcall(work_ahead, plan, now)
                    -- Remediation had its chance on the last stall; still stuck.
                    -- A big leftover of furniture waits for the workshops, and keeps its
                    -- sites; a big leftover of digging is a missing level.
                    if was_stalled and plan.stalled and pending and pending > 0
                            and (pending <= GATE_LEFTOVER or (plan.stalls or 0) >= 2
                                 and tostring(why):find('construction job', 1, true)) then
                        record_warning(plan, step, plan.step,
                            ('moved on with %s'):format(tostring(why)))
                        plan.gate_since, plan.gate_pending = 0, -1
                        plan.stalled, plan.stall_reason = false, nil
                        -- Forced: apply_step checks this same gate itself.
                        if apply_step(plan.step, true) then auto_last = 0 end
                    end
                end
            end
        end
    end

    auto_timer = dfhack.timeout(AUTO_FRAMES, 'frames', auto_tick)
end

function set_auto(on)
    local plan = load_plan()
    plan.auto = on and true or false
    save_plan()
    if plan.auto then
        if not auto_timer then auto_tick() end
        print('antfarm_blueprint: auto mode ON -- steps apply as their gates clear.')
    else
        print('antfarm_blueprint: auto mode OFF.')
    end
end

-- Published into the Antfarm state file so the dashboard and chat can report
-- build progress without re-deriving any of this.
-- Where the fort is and which z-level each layer landed on. Several other
-- subsystems (trade, locations, military, mining) need to place things
-- relative to the fort rather than re-deriving the geology themselves, and
-- `progress()` is a dashboard payload, not a geometry accessor.
function plan_summary()
    local plan = load_plan()
    if not plan.anchor then return nil end
    return {
        anchor = {x = plan.anchor.x, y = plan.anchor.y},
        levels = plan.levels,
        step = plan.step,
        stalled = plan.stalled and true or false,
    }
end

function progress()
    local plan = load_plan()
    local step = PLAN[plan.step]
    local out = {
        step = plan.step,
        total = #PLAN,
        auto = plan.auto and true or false,
        anchored = plan.anchor ~= nil,
        label = step and step.bp or 'complete',
        note = step and step.note or 'the checklist is finished',
    }
    out.stalled = plan.stalled and true or false
    out.stall_reason = plan.stall_reason or ''
    out.attempts = plan.attempts[tostring(plan.step)] or 0
    -- The steps that ran but built nothing. This is the difference between a
    -- fort that is behind schedule and one that is missing its still.
    local warns = {}
    for _, w in ipairs(plan.warnings) do
        table.insert(warns, ('%d %s: %s'):format(w.step, w.bp, w.note))
    end
    out.warnings = warns
    if plan.anchor then
        out.anchor = ('%d,%d'):format(plan.anchor.x, plan.anchor.y)
    end
    if plan.anchor and dfhack.isMapLoaded() then
        local open, why = true, 'done'
        if step then
            local safe, o2, w2 = pcall(gate_open, step, plan)
            if safe then open, why = o2, w2
            else open, why = false, 'gate check error: ' .. tostring(o2) end
        end
        out.ready = open and true or false
        out.status = why
    else
        out.ready = false
        out.status = plan.anchor and 'no map' or 'not anchored'
    end
    return out
end

-- ---------------------------------------------------------------- --
-- the standalone digger (works on any embark, no Dreamfort needed)  --
-- ---------------------------------------------------------------- --

local simple_stats

local function simple_designate(x, y, z, kind)
    local mx, my, mz = dfhack.maps.getTileSize()
    if x < 1 or y < 1 or z < 0 or x >= mx - 1 or y >= my - 1 or z >= mz then return false end
    local block, des, tt = tile_at(x, y, z)
    if not block then return false end
    if des.water_table then simple_stats.aquifer = simple_stats.aquifer + 1; return false end
    if des.flow_size and des.flow_size > 0 then simple_stats.liquid = simple_stats.liquid + 1; return false end

    local attrs = df.tiletype.attrs[tt]
    local mat = attrs.material
    if mat == df.tiletype_material.MAGMA or mat == df.tiletype_material.POOL
            or mat == df.tiletype_material.RIVER or mat == df.tiletype_material.BROOK then
        simple_stats.liquid = simple_stats.liquid + 1
        return false
    end
    if attrs.shape ~= df.tiletype_shape.WALL then
        simple_stats.open = simple_stats.open + 1
        return false
    end
    if des.dig ~= df.tile_dig_designation.No then
        simple_stats.already = simple_stats.already + 1
        return false
    end

    des.dig = kind or df.tile_dig_designation.Default
    block.flags.designated = true
    simple_stats.dug = simple_stats.dug + 1
    return true
end

local function simple_rect(x1, y1, x2, y2, z)
    for x = math.min(x1, x2), math.max(x1, x2) do
        for y = math.min(y1, y2), math.max(y1, y2) do
            simple_designate(x, y, z)
        end
    end
end

function simple(depth)
    depth = depth or 4
    simple_stats = {dug = 0, open = 0, aquifer = 0, liquid = 0, already = 0}

    if not dfhack.isMapLoaded() then
        dfhack.printerr('antfarm_blueprint: no fortress map loaded')
        return
    end

    local mx, my = dfhack.maps.getTileSize()
    local cx, cy, z_top
    local cursor = df.global.cursor
    if cursor and cursor.x and cursor.x >= 0 then
        cx, cy, z_top = cursor.x, cursor.y, cursor.z
    else
        cx, cy = math.floor(mx / 2), math.floor(my / 2)
        z_top = df.global.window_z
    end
    local z_bottom = math.max(0, z_top - depth)

    -- Levels connect only when the upper tile has a DOWN component and the
    -- lower tile has an UP component. Capping the shaft with a bare DownStair
    -- leaves the bottom level -- where every room below is dug -- unreachable.
    for z = z_top, z_bottom + 1, -1 do
        simple_designate(cx, cy, z, df.tile_dig_designation.UpDownStair)
    end
    simple_designate(cx, cy, z_bottom, df.tile_dig_designation.UpStair)

    -- Trunk corridor, meeting hall, stockpile bay, workshops, bedroom rows.
    simple_rect(cx - 18, cy - 1, cx + 18, cy + 1, z_bottom)
    simple_rect(cx - 29, cy - 4, cx - 18, cy + 4, z_bottom)
    simple_rect(cx + 18, cy - 4, cx + 29, cy + 4, z_bottom)
    for i = 0, 1 do
        local wx = cx + 4 + i * 9
        simple_rect(wx, cy - 7, wx + 7, cy - 2, z_bottom)
    end
    for row = 0, 3 do
        local by = cy + 3 + row * 3
        simple_rect(cx - 18, by, cx + 18, by, z_bottom)
        simple_rect(cx - 1, cy + 2, cx + 1, by, z_bottom)
        for slot = -4, 4 do
            if slot ~= 0 then simple_rect(cx + slot * 3, by + 1, cx + slot * 3 + 1, by + 1, z_bottom) end
        end
    end

    print(('antfarm_blueprint simple: %d tiles designated at %d,%d (z%d..%d)')
        :format(simple_stats.dug, cx, cy, z_bottom, z_top))
    print(('  skipped: %d open, %d aquifer, %d liquid, %d already designated')
        :format(simple_stats.open, simple_stats.aquifer, simple_stats.liquid, simple_stats.already))
end

-- ---------------------------------------------------------------- --
-- commands                                                         --
-- ---------------------------------------------------------------- --

local function cmd_here()
    if not dfhack.isMapLoaded() then
        dfhack.printerr('antfarm_blueprint: no fortress map loaded')
        return
    end
    local cursor = df.global.cursor
    local cx, cy
    if cursor and cursor.x and cursor.x >= 0 then
        cx, cy = cursor.x, cursor.y
    else
        local mx, my = dfhack.maps.getTileSize()
        cx, cy = math.floor(mx / 2), math.floor(my / 2)
        print('antfarm_blueprint: no cursor, anchoring at the map centre.')
    end

    local levels, report = survey(cx, cy)
    if not levels then
        dfhack.printerr('antfarm_blueprint: survey failed -- ' .. tostring(report))
        return
    end

    found(cx, cy, levels, plan_farming_mode)

    local quality = footprint_quality(cx, cy, levels.surface)
    print(('antfarm_blueprint: anchored at %d,%d'):format(cx, cy))
    print('  ' .. report)
    print(('  surface footprint usable: %d%%'):format(quality))
    if quality < 85 then
        print('  WARNING: Dreamfort wants a large flat area. Water or cliffs here')
        print('           will make the surface fort awkward; consider re-anchoring.')
    end
    print('Next: antfarm_blueprint next   (or: antfarm_blueprint auto on)')
end

local function cmd_status()
    local plan = load_plan()
    if not plan.anchor then
        print('antfarm_blueprint: not anchored. Place the cursor and run: antfarm_blueprint here')
        return
    end
    print(('antfarm_blueprint: anchor %d,%d   step %d/%d   auto %s')
        :format(plan.anchor.x, plan.anchor.y, plan.step, #PLAN, plan.auto and 'ON' or 'off'))
    if plan.levels then
        local names = {}
        for name, z in pairs(plan.levels) do
            if type(z) == 'number' then
                table.insert(names, ('%s=%d'):format(name, z))
            end
        end
        table.sort(names)
        print('  levels: ' .. table.concat(names, '  '))
        if plan.farming_mode and plan.farming_mode ~= 'soil' then
            print('  farming: ' .. plan.farming_mode ..
                (plan.farming_mode == 'irrigate'
                    and '  -- no dry soil: needs surface farms or a muddied floor'
                    or '  -- shallower than preferred'))
        end
    end
    local step = PLAN[plan.step]
    if not step then
        print('  the checklist is complete.')
        return
    end
    local safe, open, why = pcall(gate_open, step, plan)
    if not safe then open, why = false, 'gate check error: ' .. tostring(open) end
    print(('  next:   %s (%s) -- %s'):format(step.bp, step.level, step.note))
    print(('  gate:   %s -- %s'):format(open and 'OPEN' or 'HELD', why))
    if plan.stalled then
        print('  STALLED: ' .. tostring(plan.stall_reason))
        print('           try: antfarm_blueprint unstick   or   antfarm_blueprint next --force')
    end
    local attempts = plan.attempts[tostring(plan.step)] or 0
    if attempts > 0 then
        print(('  retries: %d/%d on this step'):format(attempts, MAX_STEP_ATTEMPTS))
    end
    if #plan.warnings > 0 then
        print('  warnings (steps that ran but built nothing):')
        for _, w in ipairs(plan.warnings) do
            print(('    step %d %s: %s'):format(w.step, w.bp, w.note))
        end
    end
end

local function cmd_list()
    local plan = load_plan()
    for i, step in ipairs(PLAN) do
        local mark = i < plan.step and 'x' or (i == plan.step and '>' or ' ')
        print(('  [%s] %2d. %-14s %-11s %-6s %s')
            :format(mark, i, step.bp, step.level, step.gate, step.note))
    end
end

local function cmd_orders()
    local plan = load_plan()
    local step = PLAN[plan.step]
    if not step or not plan.anchor then
        print('antfarm_blueprint: nothing to order.')
        return
    end
    local cursor = cursor_arg(plan, step.level)
    if cursor then run_quickfort('orders', step.bp, cursor) end
end

-- Auto mode has the same reload problem as the bridge: `antfarm_plan.auto`
-- persists (it is on disk) but the pending timeout does not survive a world
-- unload, so after a save-and-reload the plan claimed auto was on while nothing
-- was driving it. Re-arm on map load, and drop the stale handle on unload.
dfhack.onStateChange.antfarm_blueprint = function(code)
    if code == SC_MAP_UNLOADED or code == SC_WORLD_UNLOADED then
        auto_timer = nil
        antfarm_plan = nil       -- force a re-read of the plan file next time
    elseif code == SC_MAP_LOADED then
        local plan = load_plan()
        if plan.auto and not auto_timer then
            auto_last = 0
            auto_tick()
            print('antfarm_blueprint: auto mode resumed after load.')
        end
    end
end

if dfhack_flags and dfhack_flags.module then
    return
end

local args = {...}
local verb = (args[1] or 'status'):lower()

if verb == 'here' or verb == 'anchor' then
    cmd_here()
elseif verb == 'survey' then
    if not dfhack.isMapLoaded() then
        dfhack.printerr('antfarm_blueprint: no fortress map loaded')
    else
        local cursor = df.global.cursor
        local mx, my = dfhack.maps.getTileSize()
        local cx = (cursor and cursor.x and cursor.x >= 0) and cursor.x or math.floor(mx / 2)
        local cy = (cursor and cursor.y and cursor.y >= 0) and cursor.y or math.floor(my / 2)
        local levels, report = survey(cx, cy)
        if levels then
            print(('antfarm_blueprint survey at %d,%d:'):format(cx, cy))
            print('  ' .. report)
            print(('  surface footprint usable: %d%%'):format(footprint_quality(cx, cy, levels.surface)))
        else
            dfhack.printerr('survey failed -- ' .. tostring(report))
        end
    end
elseif verb == 'status' then
    cmd_status()
elseif verb == 'list' then
    cmd_list()
elseif verb == 'next' then
    local force = args[2] == '--force' or args[2] == '-f'
    local plan = load_plan()
    apply_step(plan.step, force)
elseif verb == 'autostart' then
    local q
    for i = 2, #args do
        if (args[i] == '-q' or args[i] == '--min-quality') and args[i + 1] then
            q = tonumber(args[i + 1])
        end
    end
    autostart(q)
elseif verb == 'touchup' then
    print(('antfarm_blueprint: put back %d lost building(s)'):format(touch_up(load_plan())))
elseif verb == 'unstick' then
    local n = unstick()
    if n == 0 then print('antfarm_blueprint: no designations were touching water.') end
elseif verb == 'auto' then
    -- Strict on/off. `auto foo` used to silently enable auto mode because the
    -- test was `args[2] ~= 'off'`, so any typo turned the build loose.
    local arg = (args[2] or ''):lower()
    if arg == 'on' then
        set_auto(true)
    elseif arg == 'off' then
        set_auto(false)
    else
        local plan = load_plan()
        print(('antfarm_blueprint: auto is %s. Usage: antfarm_blueprint auto on|off')
            :format(plan.auto and 'ON' or 'off'))
    end
elseif verb == 'skip' then
    skip_step()
elseif verb == 'cancel_stuck' or verb == 'clearsuspended' then
    local n = cancel_suspended_builds()
    if n == 0 then print('antfarm_blueprint: no suspended construction jobs found.') end
elseif verb == 'orders' then
    cmd_orders()
elseif verb == 'reset' then
    antfarm_plan = default_plan()
    save_plan()
    print('antfarm_blueprint: progress reset (existing designations are untouched).')
elseif verb == 'simple' then
    local depth = 4
    for i = 2, #args do
        if (args[i] == '-d' or args[i] == '--depth') and args[i + 1] then
            depth = tonumber(args[i + 1]) or 4
        end
    end
    simple(depth)
else
    print(dfhack.script_help and dfhack.script_help() or
        'usage: antfarm_blueprint survey|here|autostart|status|list|next|skip|auto|orders|'
        .. 'touchup|unstick|cancel_stuck|reset|simple')
end
