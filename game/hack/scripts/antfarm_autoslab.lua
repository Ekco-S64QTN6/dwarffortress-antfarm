-- antfarm_autoslab.lua

-- dfhack.units.getReadableName is a v50 addition; on this 0.47 build it is nil
-- and raises. This path only runs when there is actually something to name, so
-- it stayed latent until a ghost (or a shuffled prayer target) appeared.
local function readable_name(unit)
    local ok, vis = pcall(dfhack.units.getVisibleName, unit)
    if ok and vis then
        local ok2, t = pcall(dfhack.TranslateName, vis)
        if ok2 and t and t ~= '' then return t end
    end
    return 'unit #' .. tostring(unit and unit.id or '?')
end

-- Automatically queue orders to carve memorial slabs for ghosts before tantrums occur.
--
-- DFHack 0.47 does not have an autoslab plugin. When dwarves die with unreachable
-- or destroyed remains (in caverns, deep water, magma, or on raids), they return
-- as ghosts, terrifying civilians, causing severe negative thoughts, and
-- inflicting physical harm. Memorializing them on an engraved slab lays their
-- spirit to rest immediately.
--
-- Ported from upstream DFHack autoslab.cpp logic directly to pure Lua.
--
-- Usage:
--   antfarm_autoslab             status report of ghosts, slabs, and orders
--   antfarm_autoslab check       queue slab orders for all active ghosts
--   antfarm_autoslab craft       ensure blank slabs are in stock for engraving

--@module = true

local function get_ghosts()
    local ghosts = {}
    if not df.global.world or not df.global.world.units then return ghosts end
    local units = df.global.world.units.all or df.global.world.units.active
    if not units then return ghosts end

    for i = 0, #units - 1 do
        local u = units[i]
        -- `flags3.bits.ghostly` is a v50 shape and raises here (AGENTS.md
        -- 6.1.11: prefer dfhack.units.* over raw flag access -- the API helpers
        -- are stable across versions, the bitfields are not). This errored on
        -- every scheduled run.
        local ok_ghost, is_ghost = pcall(dfhack.units.isGhost, u)
        is_ghost = ok_ghost and is_ghost or false

        if is_ghost and u.hist_figure_id and u.hist_figure_id ~= -1 then
            local name = "Unknown Ghost"
            pcall(function()
                name = readable_name(u)
            end)
            table.insert(ghosts, {
                unit = u,
                hist_figure_id = u.hist_figure_id,
                name = name
            })
        end
    end
    return ghosts
end

local function get_slab_data()
    local memorial_topics = {}
    local blank_count = 0
    if not df.global.world or not df.global.world.items or not df.global.world.items.other then
        return memorial_topics, blank_count
    end

    local slabs = df.global.world.items.other.SLAB
    if not slabs then return memorial_topics, blank_count end

    for i = 0, #slabs - 1 do
        local slab = slabs[i]
        local is_memorial = false
        pcall(function()
            if slab.engraving_type == df.slab_engraving_type.Memorial then
                is_memorial = true
                if slab.topic and slab.topic ~= -1 then
                    memorial_topics[slab.topic] = true
                end
            end
        end)
        if not is_memorial and not slab.flags.forbid and not slab.flags.in_job then
            blank_count = blank_count + 1
        end
    end
    return memorial_topics, blank_count
end

local function get_existing_orders()
    local engrave_orders = {}
    local craft_slab_orders = 0
    if not df.global.world or not df.global.world.manager_orders then
        return engrave_orders, craft_slab_orders
    end

    local orders = df.global.world.manager_orders
    for i = 0, #orders - 1 do
        local o = orders[i]
        if o.job_type == df.job_type.EngraveSlab then
            if o.hist_figure_id and o.hist_figure_id ~= -1 then
                engrave_orders[o.hist_figure_id] = o.id
            end
        elseif o.job_type == df.job_type.ConstructSlab then
            craft_slab_orders = craft_slab_orders + (o.amount_left or 1)
        end
    end
    return engrave_orders, craft_slab_orders
end

-- An order that names no material is accepted, approved, marked active, and never given
-- to anybody: slabs and coffins ordered that way were not made in three years.
local STONE = 0     -- INORGANIC

local function name_the_stone()
    for _, o in ipairs(df.global.world.manager_orders) do
        if o.mat_type == -1 and (o.job_type == df.job_type.ConstructSlab
                or o.job_type == df.job_type.ConstructCoffin) then
            o.mat_type = STONE
        end
    end
end

function ensure_blank_slabs(needed)
    name_the_stone()
    local _, blank_count = get_slab_data()
    local _, craft_orders = get_existing_orders()
    local deficit = (needed or 1) - (blank_count + craft_orders)
    if deficit <= 0 then return 0 end

    local order = df.manager_order:new()
    order.id = df.global.world.manager_order_next_id
    df.global.world.manager_order_next_id = df.global.world.manager_order_next_id + 1
    order.job_type = df.job_type.ConstructSlab
    order.item_type = df.item_type.SLAB
    order.item_subtype = -1
    order.mat_type = STONE
    order.mat_index = -1
    order.amount_left = deficit
    order.amount_total = deficit
    order.frequency = df.manager_order.T_frequency.OneTime
    df.global.world.manager_orders:insert('#', order)
    return deficit
end

function auto_engrave()
    local ghosts = get_ghosts()
    local memorial_topics, blank_count = get_slab_data()
    local engrave_orders, _ = get_existing_orders()

    local queued = {}
    for _, ghost in ipairs(ghosts) do
        local hf_id = ghost.hist_figure_id
        if not memorial_topics[hf_id] and not engrave_orders[hf_id] then
            local order = df.manager_order:new()
            order.id = df.global.world.manager_order_next_id
            df.global.world.manager_order_next_id = df.global.world.manager_order_next_id + 1
            order.job_type = df.job_type.EngraveSlab
            order.hist_figure_id = hf_id
            order.amount_left = 1
            order.amount_total = 1
            order.frequency = df.manager_order.T_frequency.OneTime

            df.global.world.manager_orders:insert('#', order)
            engrave_orders[hf_id] = order.id
            table.insert(queued, ghost.name)
        end
    end

    -- For every engraving still waiting, not only the new ones: a slab can be lost or
    -- used for another ghost, and an engraving order without one waits for good.
    local waiting = 0
    for _ in pairs(engrave_orders) do waiting = waiting + 1 end
    if waiting > 0 then ensure_blank_slabs(waiting) end

    return queued
end

function get_unplaced_slabs()
    local unplaced = {}
    if not df.global.world or not df.global.world.items or not df.global.world.items.other then
        return unplaced
    end
    local slabs = df.global.world.items.other.SLAB
    if not slabs then return unplaced end

    for i = 0, #slabs - 1 do
        local slab = slabs[i]
        local is_memorial = false
        pcall(function()
            if slab.engraving_type == df.slab_engraving_type.Memorial and slab.topic and slab.topic ~= -1 then
                is_memorial = true
            end
        end)
        local in_bld = slab.flags and slab.flags.in_building
        local in_job = slab.flags and slab.flags.in_job
        local forbid = slab.flags and slab.flags.forbid
        if is_memorial and not in_bld and not in_job and not forbid then
            table.insert(unplaced, slab)
        end
    end
    return unplaced
end

-- Where a memorial can stand: open floor inside the fort, off the stairs, nothing on
-- it and nothing planned for it. The deeper halls first, the surface last.
local function find_slab_tile(taken)
    local ok, bp = pcall(reqscript, 'antfarm_blueprint')
    local plan = ok and type(bp) == 'table' and bp.plan_summary and bp.plan_summary() or nil
    local cx, cy, levels
    if plan and plan.anchor and plan.levels then
        cx, cy = plan.anchor.x, plan.anchor.y
        levels = {plan.levels.suites, plan.levels.services, plan.levels.industry,
                  plan.levels.farming, plan.levels.surface}
    elseif df.global.cursor and df.global.cursor.x >= 0 then
        cx, cy, levels = df.global.cursor.x, df.global.cursor.y, {df.global.cursor.z}
    end
    if not cx then return nil end

    for _, z in pairs(levels) do
        for r = 3, 25 do
            for dx = -r, r do
                for dy = -r, r do
                    local x, y = cx + dx, cy + dy
                    local block = math.max(math.abs(dx), math.abs(dy)) == r
                        and dfhack.maps.getTileBlock(x, y, z)
                    if block and not taken[x .. ',' .. y .. ',' .. z] then
                        local shape = df.tiletype.attrs[block.tiletype[x % 16][y % 16]].shape
                        local des = block.designation[x % 16][y % 16]
                        -- walkable is DF's own path group: 0 is a tile nobody can reach.
                        if shape == df.tiletype_shape.FLOOR
                                and des.dig == df.tile_dig_designation.No
                                and des.flow_size == 0 and not des.hidden
                                and block.walkable[x % 16][y % 16] > 0
                                and not dfhack.buildings.findAtTile(xyz2pos(x, y, z)) then
                            taken[x .. ',' .. y .. ',' .. z] = true
                            return xyz2pos(x, y, z)
                        end
                    end
                end
            end
        end
    end
    return nil
end

function place_memorial_slabs()
    local unplaced = get_unplaced_slabs()
    if #unplaced == 0 then return 0 end

    local placed_count = 0
    local taken = {}
    for _, slab in ipairs(unplaced) do
        local pos = find_slab_tile(taken)
        if not pos then break end

        local ok, bld = pcall(dfhack.buildings.constructBuilding, {
            type = df.building_type.Slab,
            pos = pos,
            items = {slab}
        })
        -- constructBuilding claims the slab for its job; the flag is DF's to set.
        if ok and bld then placed_count = placed_count + 1 end
    end

    if placed_count > 0 then
        pcall(dfhack.run_command, 'prioritize', '-a', 'ConstructBuilding')
    end
    return placed_count
end

-- ---------------------------------------------------------------- --
-- coffins                                                          --
-- ---------------------------------------------------------------- --

-- Dreamfort's coffins are the last thing in its last hall, a year or more away. Whoever
-- dies before that lies where they fell, frightens the living and comes back as a ghost.
-- So: one coffin for each of the fort's own dead who has none.

local function own_dead()
    local seen, n = {}, 0
    local corpses = df.global.world.items.other.ANY_CORPSE
    for i = 0, (corpses and #corpses or 0) - 1 do
        local it = corpses[i]
        local ok, id = pcall(function() return it.unit_id end)
        local u = ok and not it.flags.in_building and not seen[id] and df.unit.find(id)
        if u and u.civ_id == df.global.ui.civ_id and dfhack.units.isDwarf(u) then
            seen[id] = true
            n = n + 1
        end
    end
    return n
end

-- Coffins standing or being built with nobody in them, and loose ones ready to place.
local function coffins()
    local empty, loose = 0, {}
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == df.building_type.Coffin then
            local taken = b.owner ~= nil
            for i = 0, #b.contained_items - 1 do
                if b.contained_items[i].use_mode == 0 then taken = true end
            end
            if not taken then
                empty = empty + 1
                b.burial_mode.allow_burial = true
                b.burial_mode.no_pets = true
            end
        end
    end
    local items = df.global.world.items.other.COFFIN
    local common = reqscript('antfarm_common')
    for i = 0, (items and #items or 0) - 1 do
        if common.usable(items[i], true) then table.insert(loose, items[i]) end
    end
    return empty, loose
end

-- Returns how many coffins were placed and how many are on order.
function ensure_burials()
    local dead = own_dead()
    if dead == 0 then return 0, 0 end
    local empty, loose = coffins()
    local short, placed, taken = dead - empty, 0, {}
    for _, item in ipairs(loose) do
        if short <= 0 then break end
        local pos = find_slab_tile(taken)
        if not pos then break end
        local ok, bld = pcall(dfhack.buildings.constructBuilding, {
            type = df.building_type.Coffin, pos = pos, items = {item}})
        if ok and bld then placed, short = placed + 1, short - 1 end
    end
    if short <= 0 then return placed, 0 end
    return placed, reqscript('antfarm_common').order_once('ConstructCoffin', short, nil, nil, 'INORGANIC')
end

-- ---------------------------------------------------------------- --
-- tick                                                             --
-- ---------------------------------------------------------------- --

antfarm_autoslab_state = antfarm_autoslab_state or {last_run = 0}
local RUN_INTERVAL_SEC = 300

function tick()
    if not dfhack.isMapLoaded() then return end
    local now = (dfhack.getTickCount() or 0) / 1000
    if now - antfarm_autoslab_state.last_run < RUN_INTERVAL_SEC then return end
    antfarm_autoslab_state.last_run = now
    auto_engrave()
    place_memorial_slabs()
    ensure_burials()
end

function report()
    local ghosts = get_ghosts()
    local memorial_topics, blank_count = get_slab_data()
    local engrave_orders, craft_orders = get_existing_orders()
    local unplaced = get_unplaced_slabs()

    local memorialized = 0
    for _ in pairs(memorial_topics) do memorialized = memorialized + 1 end

    local pending = 0
    for _ in pairs(engrave_orders) do pending = pending + 1 end

    return {
        ghost_count = #ghosts,
        memorialized_slabs = memorialized,
        blank_slabs = blank_count,
        unplaced_memorials = #unplaced,
        pending_engrave_orders = pending,
        pending_craft_orders = craft_orders,
        unburied = own_dead()
    }
end

if dfhack_flags and dfhack_flags.module then
    return
end

local args = {...}
local verb = (args[1] or 'check'):lower()

if verb == 'status' or verb == 'report' then
    local r = report()
    print(string.format('antfarm_autoslab: %d active ghost(s), %d blank slab(s), %d unplaced memorial(s), %d pending engrave order(s)',
          r.ghost_count, r.blank_slabs, r.unplaced_memorials, r.pending_engrave_orders))
elseif verb == 'check' or verb == 'engrave' then
    local queued = auto_engrave()
    local placed = place_memorial_slabs()
    local coffins_placed, coffins_ordered = ensure_burials()
    if coffins_placed + coffins_ordered > 0 then
        print(('antfarm_autoslab: %d coffin(s) placed, %d on order')
            :format(coffins_placed, coffins_ordered))
    end
    if #queued == 0 and placed == 0 then
        print('antfarm_autoslab: no unhandled ghosts or unplaced slabs found')
    else
        for _, name in ipairs(queued) do
            print('antfarm_autoslab: queued memorial slab for ghost: ' .. name)
        end
        if placed > 0 then
            print(string.format('antfarm_autoslab: placed %d memorial slab building(s)', placed))
        end
    end
elseif verb == 'place' then
    local placed = place_memorial_slabs()
    print(string.format('antfarm_autoslab: placed %d memorial slab building(s)', placed))
elseif verb == 'craft' then
    local queued = ensure_blank_slabs(tonumber(args[2]) or 5)
    print(string.format('antfarm_autoslab: queued %d blank slab order(s)', queued))
else
    print('usage: antfarm_autoslab [status|check|place|craft]')
end

