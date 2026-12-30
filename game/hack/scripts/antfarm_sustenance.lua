-- antfarm_sustenance.lua
-- Keep the fort fed and watered, independently of the build schedule.
--
-- WHY
--
-- A live fort reached twelve drinks with no still, no kitchen and no farm plot,
-- while four dwarves stood idle. Everything that produces food or drink sits in
-- Dreamfort's /farming2 step, which is gated on the farming level being fully
-- dug -- and digging was limited to two dwarves because the embark carried two
-- picks. So the fort's entire food industry waited on its slowest possible
-- bottleneck. AGENTS.md 6.9 records the same shape of failure once already:
-- gating on excavation starved a fort of booze.
--
-- Sustenance must not be gated on anything. This module guarantees it:
--
--   * a still, a kitchen and a farmer's workshop exist on the surface early,
--     whatever the blueprint is doing;
--   * a plant-gathering zone sits on the densest shrubs near the fort, which is
--     the cheapest possible jump-start for brewing -- no workshop, no farm, no
--     dug level, just dwarves walking outside;
--   * labours that need a tool are capped to the number of tools on hand, so
--     autolabor stops parking dwarves on mining jobs they have no pick for;
--   * gathering and planting keep a guaranteed minimum of staff.
--
-- Gathering is ground-only on purpose. AGENTS.md 6.22: herbalists sent up trees
-- get stranded when a hauler steals the stepladder.
--
-- Usage:
--   antfarm_sustenance            report stocks, workshops and labour caps
--   antfarm_sustenance gather     site (or re-site) the gathering zone
--   antfarm_sustenance workshops  build still / kitchen / farmer's workshop
--   antfarm_sustenance labour     cap tool labours, guarantee gatherers
--   antfarm_sustenance brew       import the brewing orders once a still is built
--   antfarm_sustenance all        do all four

--@module = true

local GATHER_SIZE = 20
local GATHER_SEARCH = 26
local MIN_HERBALISTS = 3
local MIN_PLANTERS = 2
-- Below this many drinks per citizen the fort is heading for trouble.
local DRINK_PER_CITIZEN = 2

-- Tool-limited labours: assigning more dwarves than there are tools just parks
-- them, and assigning fewer leaves a tool on the floor. The item subtype that
-- each one needs. `share` caps the labour at a fraction of the fort, so a small
-- fort with plenty of picks still has hands left to build and haul: miners do
-- not haul.
local TOOL_LABOURS = {
    {labor = 'MINE',    tool = 'ITEM_WEAPON_PICK',       floor = 1, share = 0.6},
    {labor = 'CUTWOOD', tool = 'ITEM_WEAPON_AXE_BATTLE', floor = 1, share = 0.3},
}

local BUILDABLE = {
    [df.tiletype_shape.FLOOR] = true,
    [df.tiletype_shape.PEBBLES] = true,
    [df.tiletype_shape.BOULDER] = true,
    [df.tiletype_shape.SHRUB] = true,
    [df.tiletype_shape.SAPLING] = true,
}

local common = reqscript('antfarm_common')
local citizens, count_items = common.citizens, common.count_units

local function count_tool(subtype_id)
    local n = 0
    for _, it in ipairs(df.global.world.items.all) do
        local t = it:getType()
        -- A pick nobody may touch digs nothing: caravan stock and forbidden finds do
        -- not count.
        if (t == df.item_type.WEAPON or t == df.item_type.TOOL) and common.usable(it) then
            local ok, def = pcall(function() return it.subtype end)
            if ok and def and def.id == subtype_id then n = n + 1 end
        end
    end
    return n
end

local function anchor()
    local ok, bp = pcall(reqscript, 'antfarm_blueprint')
    if ok and bp and bp.plan_summary then
        local okp, s = pcall(bp.plan_summary)
        if okp and s and s.anchor and s.levels and s.levels.surface then
            return s.anchor.x, s.anchor.y, s.levels.surface, true
        end
    end
    for _, u in ipairs(citizens()) do return u.pos.x, u.pos.y, u.pos.z end
    return nil
end

-- ---------------------------------------------------------------- --
-- gathering                                                        --
-- ---------------------------------------------------------------- --

local function civzones()
    local out = {}
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == df.building_type.Civzone then table.insert(out, b) end
    end
    return out
end

function gather_zone()
    for _, z in ipairs(civzones()) do
        local ok, g = pcall(function() return z.zone_flags.gather end)
        if ok and g then return z end
    end
    return nil
end

local function shrubs_in(x0, y0, w, z)
    local n = 0
    for x = x0, x0 + w - 1 do
        for y = y0, y0 + w - 1 do
            local b = dfhack.maps.getTileBlock(x, y, z)
            if not b then return nil end
            if df.tiletype.attrs[b.tiletype[x % 16][y % 16]].shape
                    == df.tiletype_shape.SHRUB then
                n = n + 1
            end
        end
    end
    return n
end

-- Score on SHRUB tiles, not grass. Scoring grass picked a meadow 50 tiles away
-- holding eight gatherable shrubs while 1223 sat nearer the fort.
function ensure_gather_zone(force)
    local ax, ay, z = anchor()
    if not ax then return false, 'no anchor and no citizens' end

    local existing = gather_zone()
    if existing and not force then
        local n = shrubs_in(existing.x1, existing.y1,
                            existing.x2 - existing.x1 + 1, existing.z) or 0
        -- Shrubs regrow where they stood, and a harvested zone looks empty for a
        -- while, so a high threshold here just moves the zone around forever.
        -- Only abandon a zone that is genuinely barren.
        if n >= 3 then return false, ('gather zone already has %d shrubs'):format(n) end
        pcall(dfhack.buildings.deconstruct, existing)
    elseif existing then
        pcall(dfhack.buildings.deconstruct, existing)
    end

    local best, best_score
    for ox = -GATHER_SEARCH, GATHER_SEARCH, 4 do
        for oy = -GATHER_SEARCH, GATHER_SEARCH, 4 do
            local n = shrubs_in(ax + ox, ay + oy, GATHER_SIZE, z)
            if n then
                -- Shrub density first, nearness as a tie-break: a closer zone
                -- means less walking and it regrows under the dwarves' feet.
                local score = n - (math.abs(ox) + math.abs(oy)) * 0.15
                if not best_score or score > best_score then
                    best_score, best = score, {x = ax + ox, y = ay + oy, n = n}
                end
            end
        end
    end
    if not best then return false, 'nowhere to put a gathering zone' end

    local cx = best.x + math.floor(GATHER_SIZE / 2)
    local cy = best.y + math.floor(GATHER_SIZE / 2)
    local ok, zone = pcall(dfhack.buildings.constructBuilding, {
        type = df.building_type.Civzone,
        subtype = df.civzone_type.ActivityZone,
        pos = xyz2pos(cx, cy, z),
        width = GATHER_SIZE, height = GATHER_SIZE,
        abstract = true,
    })
    if not ok or not zone then return false, 'zone creation failed: ' .. tostring(zone) end
    pcall(function()
        zone.zone_flags.active = true
        zone.zone_flags.gather = true
        zone.gather_flags.pick_shrubs = true
        zone.gather_flags.gather_fallen = true
        -- Never trees: AGENTS.md 6.22.
        zone.gather_flags.pick_trees = false
    end)
    return true, ('gathering zone %dx%d at %d,%d (%d shrubs)')
        :format(GATHER_SIZE, GATHER_SIZE, best.x, best.y, best.n)
end

-- ---------------------------------------------------------------- --
-- workshops                                                        --
-- ---------------------------------------------------------------- --

local WANTED_SHOPS = {
    {name = 'Still',   subtype = df.workshop_type.Still},
    {name = 'Kitchen', subtype = df.workshop_type.Kitchen},
    {name = 'Farmers', subtype = df.workshop_type.Farmers},
}

-- A workshop's kind lives in `type` (df.workshop_type); `subtype` does not
-- exist on building_workshopst in this build and raises. Furnaces likewise.
function have_building(btype, kind)
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == btype then
            local ok, t = pcall(function() return b.type end)
            if ok and t == kind then return true end
        end
    end
    return false
end

local function have_shop(kind)
    return have_building(df.building_type.Workshop, kind)
end

local function clear_3x3(x0, y0, z)
    for x = x0, x0 + 2 do
        for y = y0, y0 + 2 do
            local b = dfhack.maps.getTileBlock(x, y, z)
            if not b then return false end
            local a = df.tiletype.attrs[b.tiletype[x % 16][y % 16]]
            local d = b.designation[x % 16][y % 16]
            if not BUILDABLE[a.shape] then return false end
            if d.dig ~= df.tile_dig_designation.No then return false end
            if d.flow_size and d.flow_size > 0 then return false end
            if dfhack.buildings.findAtTile(xyz2pos(x, y, z)) then return false end
        end
    end
    return true
end

-- Something a dwarf can build with right now. A workshop placed without any is
-- cancelled ("Needs building material non-economic item") and the building
-- quietly disappears, which is what happened on every fresh embark: the wagon's
-- logs are stuck inside the wagon until it is taken apart, so the first try found
-- nothing and the next was five minutes away. Public: trade checks it for the depot.
function building_material_on_hand()
    for _, key in ipairs({'WOOD', 'BOULDER', 'BLOCKS'}) do
        local items = df.global.world.items.other[key]
        if items then
            for i = 0, #items - 1 do
                local f = items[i].flags
                if not (f.in_building or f.forbid or f.in_job or f.garbage_collect or f.trader) then
                    return true
                end
            end
        end
    end
    return false
end

-- The guided build is still laying out the surface: /surface2 places its first
-- workshops and the trade depot. Public: trade waits on this for its depot.
--
-- The still is not among them. Dreamfort builds that on the farming level, months
-- later, or never where digging stalls, so a thirsty fort does not wait for it.
function opening_in_progress()
    local ok, bp = pcall(reqscript, 'antfarm_blueprint')
    if not ok or not bp or not bp.plan_summary then return false end
    local okp, s = pcall(bp.plan_summary)
    return okp and s and s.anchor ~= nil and (s.step or 99) <= 5 or false
end

-- The central stairs and the ground around them are never free for building.
local STAIR_MARGIN = 3

function clear_of_stairs(x0, y0, w, h)
    local ax, ay = anchor()
    if not ax then return true end
    return x0 + w - 1 < ax - STAIR_MARGIN or x0 > ax + STAIR_MARGIN
        or y0 + h - 1 < ay - STAIR_MARGIN or y0 > ay + STAIR_MARGIN
end

-- Place one 3x3 building (workshop or furnace) on the nearest clear surface
-- ground around the fort's anchor, spiralling outwards. Public: antfarm_mood
-- uses it when a moody dwarf needs a workshop the fort has not got.
--
-- Outside Dreamfort's surface plan while there is one. A workshop on a tile the plan
-- wants later costs it a wall, a gate or the stairs themselves.
local PLAN_REACH, SEARCH_REACH = 18, 36

local function in_surface_plan(x0, y0, w, h)
    local ax, ay, _, planned = anchor()
    if not planned then return false end
    return x0 + w - 1 >= ax - PLAN_REACH and x0 <= ax + PLAN_REACH
        and y0 + h - 1 >= ay - PLAN_REACH and y0 <= ay + PLAN_REACH
end

function place_building(btype, kind)
    local ax, ay, z = anchor()
    if not ax then return false, 'no anchor and no citizens' end
    for r = 2, SEARCH_REACH do
        for dx = -r, r do
            for dy = -r, r do
                if math.max(math.abs(dx), math.abs(dy)) == r then
                    local x0, y0 = ax + dx, ay + dy
                    if clear_of_stairs(x0, y0, 3, 3) and not in_surface_plan(x0, y0, 3, 3)
                            and clear_3x3(x0, y0, z) then
                        local ok, b = pcall(dfhack.buildings.constructBuilding, {
                            type = btype,
                            subtype = kind,
                            pos = xyz2pos(x0 + 1, y0 + 1, z),
                        })
                        if ok and b then
                            pcall(dfhack.run_command, 'prioritize', '-a', 'ConstructBuilding')
                            return true
                        end
                    end
                end
            end
        end
    end
    return false, ('no clear 3x3 ground within %d tiles of the anchor'):format(SEARCH_REACH)
end

-- Drink per head below which the fort stops waiting for the plan to provide.
local THIRSTY_PER_CITIZEN = 6

function thirsty()
    return count_items(df.item_type.DRINK) < #citizens() * THIRSTY_PER_CITIZEN
end

function ensure_workshops()
    local ax = anchor()
    if not ax then return {}, 'no anchor and no citizens' end
    local opening = opening_in_progress()
    if opening and not thirsty() then return {}, 'the guided build comes first' end
    if not building_material_on_hand() then return {}, 'nothing to build with yet' end
    local placed = {}
    for _, want in ipairs(WANTED_SHOPS) do
        if (not opening or want.name == 'Still') and not have_shop(want.subtype)
                and place_building(df.building_type.Workshop, want.subtype) then
            table.insert(placed, want.name)
        end
    end
    return placed
end

-- ---------------------------------------------------------------- --
-- brewing orders                                                   --
-- ---------------------------------------------------------------- --

-- A still is only half the job; nobody brews without a manager order. The
-- brewing orders ship in Dreamfort's library/basic, which the build schedule
-- imports after step 5 -- and step 5 waits on surface digging. A live fort sat
-- at step 4 with a finished still, a gathering zone and four idle dwarves, and
-- not one brew order. So import that library as soon as a still is finished,
-- through the blueprint, which records it so step 5 does not import it again.
local BREW_LIBRARY = 'library/basic'

local function still_finished()
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == df.building_type.Workshop then
            local ok, done = pcall(function()
                return b.type == df.workshop_type.Still
                    and b:getBuildStage() >= b:getMaxBuildStage()
            end)
            if ok and done then return true end
        end
    end
    return false
end

-- Returns true when the brewing orders are (now) in place, false plus a reason
-- otherwise. Waiting for a still is not a failure, so it returns nil.
function ensure_brew_orders()
    if not still_finished() then return nil, 'no finished still yet' end
    local ok, bp = pcall(reqscript, 'antfarm_blueprint')
    if not ok or not bp or not bp.import_order_library then
        return false, 'antfarm_blueprint unavailable: ' .. tostring(bp)
    end
    local okc, done, reason = pcall(bp.import_order_library, BREW_LIBRARY)
    if not okc then return false, tostring(done) end
    if not done then return false, reason end
    return true
end

-- The library's brewing orders wait for fifteen plants and brew two stacks a day. That
-- is right for a fort with a cellar and useless for one with none, which holds a dozen
-- plants and never starts. When thirsty, brew what there is. Returns the size of the
-- batch asked for.
local BREW_BATCH = 8

-- What the still accepts is written on the material itself: a DRINK_MAT product. Some
-- plants (dimple cups, hemp) have none, and fruit is a different reaction.
local function brewable_stacks(kind)
    local n = 0
    local items = df.global.world.items.other[kind]
    for i = 0, #items - 1 do
        if common.usable(items[i]) and not items[i].flags.in_job then
            local mat = dfhack.matinfo.decode(items[i])
            local products = mat and mat.material.reaction_product.id or {}
            for k = 0, #products - 1 do
                if products[k].value == 'DRINK_MAT' then n = n + 1; break end
            end
        end
    end
    return n
end

local BREWS = {{kind = 'PLANT', reaction = 'BREW_DRINK_FROM_PLANT'},
               {kind = 'PLANT_GROWTH', reaction = 'BREW_DRINK_FROM_PLANT_GROWTH'}}

function brew_now()
    if not thirsty() or not still_finished() then return 0 end
    local total = 0
    for _, b in ipairs(BREWS) do
        local batch = math.min(brewable_stacks(b.kind), BREW_BATCH)
        if batch > 0 then
            total = total + common.order_once('CustomReaction', batch, b.reaction)
        end
    end
    return total
end

-- ---------------------------------------------------------------- --
-- bandages                                                         --
-- ---------------------------------------------------------------- --

-- A wounded dwarf stays in bed until somebody dresses the wound, and without cloth
-- nobody ever does: 16 of a fort's 42 lay there for a year beside 15 spools of thread.
-- The standing orders weave from five spools of one kind up, so weave what there is.

local THREADS = {{flag = 'THREAD_PLANT', category = 'plant'},
                 {flag = 'SILK', category = 'silk'}, {flag = 'YARN', category = 'yarn'}}
local CLOTH_BATCH = 8
local FULL_SPOOL = 15000    -- a suture takes a little; what is left cannot be woven

local function undressed()
    local n = 0
    for _, u in ipairs(citizens()) do
        local ok, waiting = pcall(function() return u.health.flags.rq_dressing end)
        if ok and waiting then n = n + 1 end
    end
    return n
end

-- Returns how many jobs were ordered for want of a bandage.
function bandages_now()
    if undressed() == 0 or count_items(df.item_type.CLOTH) > 0 then return 0 end
    local spools, stalks, total = {}, 0, 0
    local threads, plants = df.global.world.items.other.THREAD, df.global.world.items.other.PLANT
    for i = 0, #threads - 1 do
        local mat = common.usable(threads[i], true) and not threads[i].flags.spider_web
            and dfhack.matinfo.decode(threads[i])
        for _, t in ipairs(mat and THREADS or {}) do
            if mat.material.flags[t.flag] and threads[i].dimension >= FULL_SPOOL then
                spools[t.category] = (spools[t.category] or 0) + 1
            end
        end
    end
    for i = 0, #plants - 1 do
        local mat = common.usable(plants[i], true) and dfhack.matinfo.decode(plants[i])
        if mat and mat.plant and mat.plant.flags.THREAD then stalks = stalks + 1 end
    end
    for _, t in ipairs(THREADS) do
        local n = math.min(spools[t.category] or 0, CLOTH_BATCH)
        if n > 0 then total = total + common.order_once('WeaveCloth', n, nil, t.category) end
    end
    if stalks > 0 then
        total = total + common.order_once('ProcessPlants', math.min(stalks, CLOTH_BATCH))
    end
    return total
end

-- ---------------------------------------------------------------- --
-- farms where there is no soil to dig into                         --
-- ---------------------------------------------------------------- --

-- Plots on the farming level need soil, or mud on rock, and nothing here floods a
-- level. On such a site plant above ground instead, outside the walls: gathered plants
-- leave seeds, and autofarm decides what to sow. Returns how many plots were placed.
local OUTDOOR_PLOTS, PLOT_SIZE = 6, 3

function ensure_outdoor_farms()
    local ax, ay, z = anchor()
    local okb, bp = pcall(reqscript, 'antfarm_blueprint')
    local plan = okb and bp and bp.plan_summary and bp.plan_summary()
    if not ax or not plan or plan.levels.farming_mode ~= 'irrigate' or plan.step < 5 then return 0 end
    local have = 0
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == df.building_type.FarmPlot and b.z == z then have = have + 1 end
    end
    local T, S = df.tiletype_material, df.tiletype_shape
    local fertile = {[T.SOIL] = true, [T.GRASS_LIGHT] = true, [T.GRASS_DARK] = true,
                     [T.GRASS_DRY] = true}
    local function plot_fits(x0, y0)
        if in_surface_plan(x0, y0, PLOT_SIZE, PLOT_SIZE) or not clear_3x3(x0, y0, z) then return false end
        for x = x0, x0 + PLOT_SIZE - 1 do
            for y = y0, y0 + PLOT_SIZE - 1 do
                local tt = df.tiletype.attrs[dfhack.maps.getTileBlock(x, y, z).tiletype[x % 16][y % 16]]
                if not fertile[tt.material] or tt.shape ~= S.FLOOR then return false end
            end
        end
        return true
    end
    local placed = 0
    for r = PLAN_REACH + 1, SEARCH_REACH do
        for dx = -r, r do
            for dy = -r, r do
                if have + placed >= OUTDOOR_PLOTS then return placed end
                if math.max(math.abs(dx), math.abs(dy)) == r and plot_fits(ax + dx, ay + dy) then
                    local ok, b = pcall(dfhack.buildings.constructBuilding, {
                        type = df.building_type.FarmPlot, abstract = false,
                        pos = xyz2pos(ax + dx, ay + dy, z),
                        width = PLOT_SIZE, height = PLOT_SIZE,
                    })
                    if ok and b then placed = placed + 1 end
                end
            end
        end
    end
    return placed
end

-- ---------------------------------------------------------------- --
-- labour                                                           --
-- ---------------------------------------------------------------- --

-- autolabor assigned four dwarves to MINE on an embark carrying two picks; the
-- surplus two stood still for an in-game season. Cap each tool labour at the
-- number of tools that exist, and let the freed dwarves do anything else.
--
-- The MINIMUM must be the tool count too, not 1. Past its minimum, autolabor
-- only adds a dwarf who is already skilled or when two or more stand idle
-- (plugins/autolabor/autolabor.cpp, 0.47.05-r8). A minimum of 1 -- below
-- DFHack's own MINE default of 2 -- left a live fort with 110 dig jobs, one
-- miner and its second pick lying on the floor.
-- A successful pcall only means the Lua call did not throw. DFHack commands
-- can still reject a request with a non-CR_OK return code; don't report the
-- labor target as configured unless the command itself was accepted.
local function set_autolabor(labor, minimum, maximum)
    local ok, result
    if maximum ~= nil then
        ok, result = pcall(dfhack.run_command, 'autolabor', labor,
                           tostring(minimum), tostring(maximum))
    else
        ok, result = pcall(dfhack.run_command, 'autolabor', labor,
                           tostring(minimum))
    end
    if ok and result == CR_OK then return true end
    if ok then return false, 'command returned ' .. tostring(result) end
    return false, tostring(result)
end

-- Walls and floors need the construction labour, and autolabor hands that to one or two
-- dwarves however many are waiting: 200 walls with their stone beside them stood for a
-- year while thirty dwarves had nothing to do. One builder for every ten, up to a
-- quarter of the fort.
local WALLS_PER_BUILDER = 10

local function builders_wanted(pop)
    local waiting = 0
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == df.building_type.Construction and #b.jobs > 0
                and not b.jobs[0].flags.suspend then
            waiting = waiting + 1
        end
    end
    return math.max(1, math.min(math.ceil(waiting / WALLS_PER_BUILDER), math.floor(pop / 4)))
end

-- autolabor keeps one dwarf per trade and adds more only while hands are idle. In a busy
-- fort of 64 the one weaver was putting up the roof while 19 wounded waited for cloth, and
-- both masons lay in the hospital. A workshop with work waiting gets a dwarf of its own,
-- up to an eighth of the fort: 500 tables, doors and coffins had one mason for four shops.
local TRADES = {{'MASON', 'Masons'}, {'CARPENTER', 'Carpenters'}, {'WEAVER', 'Loom'},
                {'BREWER', 'Still'}, {'COOK', 'Kitchen'}}
local HEADS_PER_TRADESMAN = 20

local function busy_shops()
    local n = {}
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == df.building_type.Workshop and #b.jobs > 0 then
            n[b.type] = (n[b.type] or 0) + 1
        end
    end
    return n
end

function tune_labour()
    local notes = {}
    local pop = #citizens()
    local tradesmen = math.max(1, math.ceil(pop / HEADS_PER_TRADESMAN))
    local shops = busy_shops()
    for _, t in ipairs(TRADES) do
        local trade, busy = t[1], shops[df.workshop_type[t[2]]] or 0
        local n = math.max(tradesmen, math.min(busy, pop // 8))
        local ok, reason = set_autolabor(trade, n)
        table.insert(notes, ok and ('%s minimum %d'):format(trade, n)
                     or ('%s autolabor failed: %s'):format(trade, reason))
    end
    local builders = builders_wanted(pop)
    local builders_ok, builders_error = set_autolabor('BUILD_CONSTRUCTION', builders)
    if builders_ok then
        table.insert(notes, ('BUILD_CONSTRUCTION minimum %d'):format(builders))
    else
        table.insert(notes, 'BUILD_CONSTRUCTION autolabor failed: ' .. builders_error)
    end
    for _, t in ipairs(TOOL_LABOURS) do
        local n = count_tool(t.tool)
        local cap = math.max(t.floor, n)
        if pop > 0 then cap = math.max(t.floor, math.min(cap, math.floor(pop * t.share + 0.5))) end
        local ok, reason = set_autolabor(t.labor, cap, cap)
        if ok then
            table.insert(notes, ('%s capped at %d (%d tool%s on hand)')
                :format(t.labor, cap, n, n == 1 and '' or 's'))
        else
            table.insert(notes, ('%s autolabor failed: %s'):format(t.labor, reason))
        end
    end
    -- Gathering and planting are how a young fort eats; guarantee staff for both.
    local herbalist_ok, herbalist_error = set_autolabor('HERBALIST', MIN_HERBALISTS)
    if herbalist_ok then
        table.insert(notes, ('HERBALIST minimum %d'):format(MIN_HERBALISTS))
    else
        table.insert(notes, 'HERBALIST autolabor failed: ' .. herbalist_error)
    end
    local plant_ok, plant_error = set_autolabor('PLANT', MIN_PLANTERS)
    if plant_ok then
        table.insert(notes, ('PLANT minimum %d'):format(MIN_PLANTERS))
    else
        table.insert(notes, 'PLANT autolabor failed: ' .. plant_error)
    end
    return notes
end

-- ---------------------------------------------------------------- --
-- tick / report                                                    --
-- ---------------------------------------------------------------- --

antfarm_sustenance_state = antfarm_sustenance_state or {last_run = 0, notes = {}}
local RUN_INTERVAL_SEC = 300

local function note(text)
    table.insert(antfarm_sustenance_state.notes, 1, text)
    while #antfarm_sustenance_state.notes > 10 do
        table.remove(antfarm_sustenance_state.notes)
    end
end

-- After Dreamfort has cleared its building site nobody marks another tree. Two forts ran out
-- of logs in their first summer with a forest at the door: no beds, no barrels, no buckets.
-- DFHack's autochop reads its switch only when a map is loaded, so it cannot help a new fort.
-- Trees over the fort stay: felling one above the farms leaves a hole in the ceiling.
local FORT_REACH, TREE_REACH = 22, 70
local LOGS_PER_TREE, TREES_AT_ONCE = 6, 12
local LOGS_BASE = 40        -- and one more per head

function fell_trees()
    if opening_in_progress() or common.threats().any or count_tool('ITEM_WEAPON_AXE_BATTLE') == 0 then return 0 end
    local ax, ay = anchor()
    local people = citizens()
    if not ax or #people == 0 then return 0 end
    local home = {}
    for _, u in ipairs(people) do
        local g = common.walk_group(u.pos.x, u.pos.y, u.pos.z)
        if g ~= 0 then home[g] = true end
    end
    -- Only logs somebody can fetch: forty lay on the bottom of a pond and counted as stock.
    local logs, wood = 0, df.global.world.items.other.WOOD
    for i = 0, (wood and #wood or 0) - 1 do
        if common.usable(wood[i], true) then
            local x, y, z = dfhack.items.getPosition(wood[i])
            if x and home[common.walk_group(x, y, z)] then logs = logs + 1 end
        end
    end
    local want = LOGS_BASE + #people
    if logs >= want then return 0 end
    local marked, trees = 0, {}
    for _, plant in ipairs(df.global.world.plants.all) do
        local far = math.max(math.abs(plant.pos.x - ax), math.abs(plant.pos.y - ay))
        if plant.tree_info and far <= TREE_REACH then
            if dfhack.designations.canUnmarkPlant(plant) then marked = marked + 1
            elseif far > FORT_REACH and dfhack.designations.canMarkPlant(plant) then
                table.insert(trees, {far = far, plant = plant})
            end
        end
    end
    table.sort(trees, function(a, b) return a.far < b.far end)
    local n, need = 0, math.min(TREES_AT_ONCE, math.ceil((want - logs) / LOGS_PER_TREE)) - marked
    for _, t in ipairs(trees) do
        if n >= need then break end
        local p, reachable = t.plant.pos, false
        for dx = -1, 1 do
            for dy = -1, 1 do
                if home[common.walk_group(p.x + dx, p.y + dy, p.z)] then reachable = true end
            end
        end
        if reachable and dfhack.designations.markPlant(t.plant) then n = n + 1 end
    end
    return n
end

-- Dreamfort orders a few hundred doors, tables, coffins and statues, and has two to four
-- mason's workshops for them; a pond where one belongs leaves two. While stone work piles
-- up and hands are idle, another one goes up on free ground.
local STONEWORK = {'ConstructDoor', 'ConstructTable', 'ConstructThrone', 'ConstructChest',
                   'ConstructCabinet', 'ConstructStatue', 'ConstructWeaponRack',
                   'ConstructArmorStand', 'ConstructCoffin', 'ConstructBlocks'}
local PIECES_PER_SHOP, IDLE_ENOUGH, HEADS_PER_SHOP = 40, 0.2, 10

function another_mason()
    if opening_in_progress() or not building_material_on_hand() then return false end
    local stonework, pieces, shops = {}, 0, 0
    for _, name in ipairs(STONEWORK) do stonework[df.job_type[name] or name] = true end
    for _, o in ipairs(df.global.world.manager_orders) do
        if stonework[o.job_type] and not o.material_category.wood
                and o.frequency == df.manager_order.T_frequency.OneTime then
            pieces = pieces + o.amount_left
        end
    end
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == df.building_type.Workshop and b.type == df.workshop_type.Masons then
            shops = shops + 1
        end
    end
    if pieces <= shops * PIECES_PER_SHOP or shops >= #citizens() // HEADS_PER_SHOP
            or common.idle_share() < IDLE_ENOUGH then
        return false
    end
    return place_building(df.building_type.Workshop, df.workshop_type.Masons) == true
end

function tick()
    if not dfhack.isMapLoaded() then return end
    local now = (dfhack.getTickCount() or 0) / 1000
    if now - antfarm_sustenance_state.last_run < RUN_INTERVAL_SEC then return end
    antfarm_sustenance_state.last_run = now

    -- One protected call. This used to run ensure_workshops() twice -- once to
    -- place, once to report -- so the second call saw nothing missing and no
    -- placement was ever noted.
    local ok_shops, placed = pcall(ensure_workshops)
    if not ok_shops then
        note('workshop placement failed: ' .. tostring(placed))
    else
        for _, p in ipairs(placed) do note('placed a ' .. p) end
    end

    local ok_trees, trees = pcall(fell_trees)
    if not ok_trees then note('woodcutting failed: ' .. tostring(trees))
    elseif trees > 0 then note(('short of logs: marked %d tree(s)'):format(trees)) end

    local ok_mason, mason = pcall(another_mason)
    if not ok_mason then note('mason\'s workshop failed: ' .. tostring(mason))
    elseif mason then note('placed a mason\'s workshop: stone work piles up and hands are idle') end

    local had_brew = antfarm_sustenance_state.brew_ok
    local ok_brew, brewing, why = pcall(ensure_brew_orders)
    if not ok_brew then
        note('brew orders failed: ' .. tostring(brewing))
    elseif brewing == false then
        note('brew orders not imported: ' .. tostring(why))
    elseif brewing and not had_brew then
        note('brewing orders in place (' .. BREW_LIBRARY .. ')')
    end
    antfarm_sustenance_state.brew_ok = ok_brew and brewing == true

    local ok_now, batch = pcall(brew_now)
    if not ok_now then note('emergency brewing failed: ' .. tostring(batch))
    elseif batch > 0 then note(('low on drink: brewing %d stack(s) now'):format(batch)) end

    local ok_cloth, woven = pcall(bandages_now)
    if not ok_cloth then note('bandages failed: ' .. tostring(woven))
    elseif woven > 0 then note(('wounded waiting for bandages: %d job(s) for cloth'):format(woven)) end

    local ok_farm, plots = pcall(ensure_outdoor_farms)
    if not ok_farm then note('outdoor farms failed: ' .. tostring(plots))
    elseif plots > 0 then note(('no soil below: placed %d farm plot(s) outside'):format(plots)) end

    local ok, msg = pcall(ensure_gather_zone, false)
    if ok and msg == true then note('sited a gathering zone') end

    local ok_labour, labour_notes = pcall(tune_labour)
    if not ok_labour then
        note('labour tuning failed: ' .. tostring(labour_notes))
    elseif type(labour_notes) == 'table' then
        -- Successful tuning is routine; only retain failures in the dashboard
        -- notes so repeated five-minute passes don't crowd out useful events.
        for _, message in ipairs(labour_notes) do
            if message:find('autolabor failed:', 1, true) then note(message) end
        end
    end
end

function report()
    local pop = #citizens()
    local drink = count_items(df.item_type.DRINK)
    local zone = gather_zone()
    local shrubs = 0
    if zone then
        shrubs = shrubs_in(zone.x1, zone.y1, zone.x2 - zone.x1 + 1, zone.z) or 0
    end
    local shops = {}
    for _, w in ipairs(WANTED_SHOPS) do
        if have_shop(w.subtype) then table.insert(shops, w.name) end
    end
    return {
        undressed = undressed(), cloth = count_items(df.item_type.CLOTH),
        citizens = pop,
        drink = drink,
        plants = count_items(df.item_type.PLANT),
        seeds = count_items(df.item_type.SEEDS),
        -- The number that actually matters: thin stock with no still is a
        -- countdown, not a statistic.
        drink_short = pop > 0 and drink < pop * DRINK_PER_CITIZEN or false,
        workshops = shops,
        gather_zone = zone ~= nil,
        gather_shrubs = shrubs,
        brew_orders = antfarm_sustenance_state.brew_ok == true,
        notes = antfarm_sustenance_state.notes,
    }
end

if dfhack_flags and dfhack_flags.module then
    return
end

local args = {...}
local verb = (args[1] or 'status'):lower()

if verb == 'gather' then
    local _, msg = ensure_gather_zone(true)
    print('antfarm_sustenance: ' .. tostring(msg))
elseif verb == 'workshops' then
    local placed = ensure_workshops()
    if #placed == 0 then print('antfarm_sustenance: still, kitchen and farmer\'s workshop all present')
    else print('antfarm_sustenance: placed ' .. table.concat(placed, ', ')) end
elseif verb == 'brew' then
    local ok, why = ensure_brew_orders()
    local batch = brew_now()
    if batch > 0 then print(('antfarm_sustenance: low on drink, brewing %d stack(s) now'):format(batch)) end
    if ok then print('antfarm_sustenance: brewing orders in place (' .. BREW_LIBRARY .. ')')
    else print('antfarm_sustenance: brewing orders not imported -- ' .. tostring(why)) end
elseif verb == 'cloth' then
    print(('antfarm_sustenance: %d dwarf(s) wait for a bandage, %d cloth; ordered %d job(s)')
        :format(undressed(), count_items(df.item_type.CLOTH), bandages_now()))
elseif verb == 'labour' or verb == 'labor' then
    for _, n in ipairs(tune_labour()) do print('antfarm_sustenance: ' .. n) end
elseif verb == 'all' then
    local placed = ensure_workshops()
    if #placed > 0 then print('antfarm_sustenance: placed ' .. table.concat(placed, ', ')) end
    local _, msg = ensure_gather_zone(false)
    print('antfarm_sustenance: ' .. tostring(msg))
    local brewing, why = ensure_brew_orders()
    print('antfarm_sustenance: brewing orders ' ..
        (brewing and 'in place' or ('not imported -- ' .. tostring(why))))
    local batch = brew_now()
    if batch > 0 then print(('antfarm_sustenance: low on drink, brewing %d stack(s) now'):format(batch)) end
    local woven = bandages_now()
    if woven > 0 then print(('antfarm_sustenance: %d job(s) for bandages'):format(woven)) end
    local plots = ensure_outdoor_farms()
    if plots > 0 then print(('antfarm_sustenance: placed %d farm plot(s) outside'):format(plots)) end
    for _, n in ipairs(tune_labour()) do print('antfarm_sustenance: ' .. n) end
else
    local r = report()
    print(('antfarm_sustenance: %d citizens, %d drink%s, %d plants, %d seeds')
        :format(r.citizens, r.drink, r.drink_short and ' (SHORT)' or '', r.plants, r.seeds))
    print('antfarm_sustenance: workshops = ' ..
        (#r.workshops > 0 and table.concat(r.workshops, ', ') or 'NONE'))
    print(('antfarm_sustenance: gathering zone = %s (%d shrubs)')
        :format(r.gather_zone and 'yes' or 'NONE', r.gather_shrubs))
end
