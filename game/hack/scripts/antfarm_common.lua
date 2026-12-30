-- antfarm_common.lua
-- What more than one Antfarm module has to get right in the same way: who counts as
-- a citizen, which items the fort can really use, and whether enemies are about.
--
-- Module only; running it prints the current answers.

--@module = true

-- Living citizens. A dead dwarf stays on the active list for a while and is still a
-- "citizen" to DFHack, and counting the dead overstates every need per head.
function citizens()
    local out = {}
    local active = df.global.world.units.active
    for _, u in ipairs(active) do
        local ok, is = pcall(dfhack.units.isCitizen, u)
        if ok and is then
            local oka, alive = pcall(dfhack.units.isActive, u)
            if not oka or alive then table.insert(out, u) end
        end
    end
    return out
end

-- The fort can use it: not a merchant's, not forbidden, not rotten, not gone.
-- `free` also asks that nothing is holding it (a job, a building, a pair of hands).
-- How much of the adult population stands about with nothing to do, 0 to 1.
function idle_share()
    local idle, adults = 0, 0
    for _, u in ipairs(citizens()) do
        if dfhack.units.isAdult(u) then
            adults = adults + 1
            if not u.job.current_job then idle = idle + 1 end
        end
    end
    return adults > 0 and idle / adults or 0
end

function usable(it, free)
    local f = it.flags
    if f.trader or f.forbid or f.removed or f.garbage_collect or f.rotten or f.hostile then
        return false
    end
    if free and (f.in_job or f.in_building or f.construction or f.in_inventory) then return false end
    return true
end

-- Units, not items: drink and food come in stacks.
function count_units(item_type)
    local n = 0
    for _, it in ipairs(df.global.world.items.all) do
        if it:getType() == item_type and usable(it) then
            n = n + (it.getStackSize and it:getStackSize() or 1)
        end
    end
    return n
end

-- Which connected piece of the map a tile belongs to, DF's own answer; 0 is a tile
-- nobody can stand on. Two tiles with the same number can be walked between.
function walk_group(x, y, z)
    local block = dfhack.maps.getTileBlock(x, y, z)
    if not block then return 0 end
    return block.walkable[x % 16][y % 16]
end

-- Ask the manager for `amount` of something right away, beyond the standing orders. Those
-- wait for a comfortable stock of material, so they do not count as asked for (which is
-- what workorder's own __reduce_amount does): only one-time orders already open do.
-- `reaction` and `category` (plant, silk, yarn) narrow the job down. Furniture needs
-- `material`: DF accepts an order for a coffin of nothing in particular and then never
-- hands it to a mason. Returns how many are now on order, 0 if the order was refused.
function order_once(job, amount, reaction, category, material)
    local open = 0
    for _, o in ipairs(df.global.world.manager_orders) do
        if o.frequency == df.manager_order.T_frequency.OneTime
                and o.job_type == df.job_type[job]
                and (not reaction or o.reaction_name == reaction)
                and (not category or o.material_category[category])
                and (not material or o.mat_type ~= -1) then
            open = open + o.amount_left
        end
    end
    if amount <= open then return open end
    local order = ('{"job":"%s","amount_total":%d'):format(job, amount - open)
    if reaction then order = order .. (',"reaction":"%s"'):format(reaction) end
    if category then order = order .. (',"material_category":["%s"]'):format(category) end
    if material then order = order .. (',"material":"%s"'):format(material) end
    local ok, res = pcall(dfhack.run_command, 'workorder', order .. '}')
    return ok and res == CR_OK and amount or open
end

-- Enemies in sight, and whether they are worth shutting the gates for: an army, or
-- one beast that can take a fort apart. A lone thief is not.
local ARMY = 4

local function enemy_kind(u)
    local U = dfhack.units
    if not U.isActive(u) or U.isHidden(u) or U.isTame(u) or U.isOwnCiv(u) then return nil end
    if u.flags1.caged or u.flags1.chained then return nil end
    if U.isGreatDanger(u) then return 'beast' end
    -- The dead that walk belong to no army, but kill like one: a giant hornbill's corpse
    -- took four dwarves in a fort that saw nothing to worry about.
    if U.isInvader(u) or U.isUndead(u) then return 'invader' end
    return nil
end

function threats()
    local invaders, beasts = 0, 0
    if dfhack.isMapLoaded() then
        for _, u in ipairs(df.global.world.units.active) do
            local ok, kind = pcall(enemy_kind, u)
            if ok and kind == 'beast' then beasts = beasts + 1 end
            if ok and kind == 'invader' then invaders = invaders + 1 end
        end
    end
    return {invaders = invaders, beasts = beasts,
            any = invaders + beasts > 0,
            serious = beasts > 0 or invaders >= ARMY}
end

if dfhack_flags and dfhack_flags.module then
    return
end

local t = threats()
print(('antfarm_common: %d citizens; %d invader(s), %d great beast(s) in sight%s')
    :format(#citizens(), t.invaders, t.beasts, t.serious and ' -- SERIOUS' or ''))
