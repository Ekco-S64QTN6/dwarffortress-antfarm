-- antfarm_rescue.lua
-- Three things a player notices at a glance and nothing here used to look at.
--
-- 1. A fort in two pieces. Dwarves who cannot walk to the food and drink die beside a
--    full stockpile, and every count the fort keeps still looks healthy. This compares
--    where the citizens can walk with where the supplies are, and reopens the way:
--    the surface stairs, then the whole central shaft, then a ramp dug up from below.
-- 2. Goods nobody claimed. What a wrecked merchant wagon or a beaten enemy leaves
--    behind is forbidden by DF until somebody claims it. In a fort whose picks were all
--    on the wrong side of a missing staircase, three more lay forbidden in the grass.
-- 3. A fight between citizens that never ends. DF keeps a brawl that turned lethal open
--    for as long as both sides live, and whoever is in it runs from the other side and
--    neither eats nor drinks. Nineteen dwarves ran for two months, and died of thirst.
--
-- Runs from antfarm_server. By hand:
--   antfarm_rescue           show the pieces the fort is in
--   antfarm_rescue rejoin    reconnect them now
--   antfarm_rescue claim     claim abandoned goods now
--   antfarm_rescue peace     end the fights between citizens now

--@module = true

local common = reqscript('antfarm_common')

antfarm_rescue_state = antfarm_rescue_state or {last_run = 0, notes = {}, claimed = {}}

local function note(text)
    table.insert(antfarm_rescue_state.notes, 1, text)
    while #antfarm_rescue_state.notes > 8 do table.remove(antfarm_rescue_state.notes) end
    print('antfarm_rescue: ' .. text)
end

local function blueprint()
    local ok, bp = pcall(reqscript, 'antfarm_blueprint')
    return ok and type(bp) == 'table' and bp or nil
end

-- ---------------------------------------------------------------- --
-- a fort in pieces                                                 --
-- ---------------------------------------------------------------- --

local SUPPLIES = {'DRINK', 'FOOD', 'PLANT', 'MEAT', 'FISH', 'CHEESE'}

local function supplies_by_group()
    local by = {}
    for _, key in ipairs(SUPPLIES) do
        local items = df.global.world.items.other[key]
        for i = 0, (items and #items or 0) - 1 do
            local it = items[i]
            if common.usable(it) then
                local x, y, z = dfhack.items.getPosition(it)
                local g = x and common.walk_group(x, y, z) or 0
                if g ~= 0 then by[g] = (by[g] or 0) + it:getStackSize() end
            end
        end
    end
    return by
end

-- The citizens who cannot reach a meal's worth each although the fort has it, and the
-- piece of the map that holds the most of it. Someone in a tree or on a building tile
-- stands on no walkable tile for a moment and is left out.
local ENOUGH_PER_HEAD = 5
function cut_off()
    local supplies = supplies_by_group()
    local best, most = nil, 0
    for g, n in pairs(supplies) do
        if n > most then best, most = g, n end
    end
    local lost = {}
    if not best then return lost, nil, 0 end
    local people = {}
    for _, u in ipairs(common.citizens()) do
        local g = common.walk_group(u.pos.x, u.pos.y, u.pos.z)
        if g ~= 0 and g ~= best then
            people[g] = people[g] or {}
            table.insert(people[g], u)
        end
    end
    for g, list in pairs(people) do
        if (supplies[g] or 0) < #list * ENOUGH_PER_HEAD then
            for _, u in ipairs(list) do table.insert(lost, u) end
        end
    end
    return lost, best, most
end

-- Levels below the surface nobody can walk down to. No one has to starve for this to be
-- ruinous: a fort with six idle miners left four hundred tiles undug for a year.
local function severed()
    local bp = blueprint()
    local plan = bp and bp.severed_levels and bp.plan_summary and bp.plan_summary()
    return plan and bp.severed_levels(plan) or {}
end

-- One at a time, gentlest first: each needs game time to be dug before it is known
-- whether it was enough.
local REMEDIES = {
    {name = 'the surface stairs', run = function(bp, plan) return bp.ensure_entrance(plan) end},
    {name = 'the central shaft',  run = function(bp, plan) return bp.repair_shaft(plan) end},
    {name = 'a ramp up from the shaft', run = function(bp, plan) return bp.dig_out(plan) end},
}

function rejoin()
    local bp = blueprint()
    local plan = bp and bp.plan_summary and bp.plan_summary()
    if not plan or not plan.anchor or not plan.levels then return false, 'no plan to repair' end
    local st = antfarm_rescue_state
    for _ = 1, #REMEDIES do
        st.remedy = ((st.remedy or 0) % #REMEDIES) + 1
        local r = REMEDIES[st.remedy]
        local ok, n = pcall(r.run, bp, plan)
        if ok and type(n) == 'number' and n > 0 then
            note(('the fort is in two pieces: digging %s (%d tiles)'):format(r.name, n))
            return true, r.name
        elseif not ok then
            note(r.name .. ' failed: ' .. tostring(n))
        end
    end
    return false, 'nothing left to dig'
end

-- ---------------------------------------------------------------- --
-- goods nobody claimed                                             --
-- ---------------------------------------------------------------- --

local LEAVE = {'CORPSE', 'CORPSEPIECE', 'REMAINS', 'EGG'}

-- `claimed` keeps this to once per item: what an operator forbids again stays forbidden.
function claim_abandoned()
    local reachable = {}
    for _, u in ipairs(common.citizens()) do
        local g = common.walk_group(u.pos.x, u.pos.y, u.pos.z)
        if g ~= 0 then reachable[g] = true end
    end
    local leave = {}
    for _, key in ipairs(LEAVE) do leave[df.item_type[key]] = true end
    local n, picks = 0, 0
    local seen = antfarm_rescue_state.claimed
    for _, it in ipairs(df.global.world.items.all) do
        local f = it.flags
        if f.forbid and f.on_ground and f.foreign and not f.trader and not f.in_job
                and not f.garbage_collect and not f.hostile
                and not seen[it.id] and not leave[it:getType()] then
            local x, y, z = dfhack.items.getPosition(it)
            local hidden = x and dfhack.maps.getTileFlags(x, y, z)
            hidden = hidden and hidden.hidden
            if x and not hidden and reachable[common.walk_group(x, y, z)] then
                f.forbid = false
                seen[it.id] = true
                n = n + 1
                local ok, id = pcall(function() return it.subtype.id end)
                if ok and id == 'ITEM_WEAPON_PICK' then picks = picks + 1 end
            end
        end
    end
    if n > 0 then
        note(('claimed %d abandoned item(s)%s'):format(n,
            picks > 0 and (', %d of them picks'):format(picks) or ''))
    end
    return n
end

-- ---------------------------------------------------------------- --
-- fights without an end                                            --
-- ---------------------------------------------------------------- --

local DAY = 1200
local FEUD_TICKS = 2 * DAY       -- a tavern brawl is over in hours
local DEADLY_TICKS = DAY // 2    -- but a captain in a tantrum kills five in a day
local FEUD_EVERY_SEC = 5

-- Somebody the others are right to fight or to run from.
local function dangerous(u)
    if u.mood == df.mood_type.Berserk then return true end
    for _, name in ipairs({'isCrazed', 'isOpposedToLife', 'isUndead', 'isInvader'}) do
        local test = dfhack.units[name]
        local ok, yes = pcall(function() return test and test(u) end)
        if ok and yes then return true end
    end
    return false
end

-- Between citizens: on both sides there is one. The fort's turkeys may join in.
local function between_citizens(event, citizen)
    local sides = 0
    for _, side in ipairs(event.sides) do
        local living = 0
        for _, id in ipairs(side.unit_ids) do
            local u = df.unit.find(id)
            if u and not dfhack.units.isDead(u) then
                if dangerous(u) then return false end
                if citizen[id] then living = living + 1
                elseif not (u.civ_id == df.global.ui.civ_id and dfhack.units.isTame(u)) then return false end
            end
        end
        if living > 0 then sides = sides + 1 end
    end
    return sides >= 2
end

-- `at_once` skips the waiting time, for an operator at the console.
function end_feuds(at_once)
    local citizen = {}
    for _, u in ipairs(common.citizens()) do citizen[u.id] = true end
    local today = df.global.cur_year * 403200 + df.global.cur_year_tick
    local before, seen, ended = antfarm_rescue_state.feuds or {}, {}, 0
    for _, act in ipairs(df.global.world.activities.all) do
        if act.type == df.activity_entry_type.Conflict then
            for _, e in ipairs(act.events) do
                local level = -1
                if e:getType() == df.activity_event_type.Conflict and not e.flags.dismissed then
                    for _, side in ipairs(e.sides) do
                        for _, foe in ipairs(side.enemies) do level = math.max(level, foe.conflict_level) end
                    end
                end
                if level >= df.conflict_level.Brawl and between_citizens(e, citizen) then
                    local key = act.id .. ':' .. e.event_id
                    seen[key] = before[key] or today
                    local limit = level >= df.conflict_level.Lethal and DEADLY_TICKS or FEUD_TICKS
                    if at_once or today - seen[key] >= limit then
                        e.flags.dismissed = true
                        seen[key] = nil
                        ended = ended + 1
                    end
                end
            end
        end
    end
    antfarm_rescue_state.feuds = seen
    if ended > 0 then note(('ended %d fight(s) between citizens that would not stop'):format(ended)) end
    return ended
end

-- ---------------------------------------------------------------- --
-- tick / report                                                    --
-- ---------------------------------------------------------------- --

local RUN_INTERVAL_SEC = 60
local REMEDY_EVERY_SEC = 180

function tick()
    if not dfhack.isMapLoaded() then return end
    local st = antfarm_rescue_state
    local now = (dfhack.getTickCount() or 0) / 1000
    if now - (st.last_feud or -FEUD_EVERY_SEC) >= FEUD_EVERY_SEC then
        st.last_feud = now
        local ok, err = pcall(end_feuds)
        if not ok then dfhack.printerr('antfarm_rescue: looking at the fights failed: ' .. tostring(err)) end
    end
    if now - st.last_run < RUN_INTERVAL_SEC then return end
    st.last_run = now

    -- Not while something is out there: claiming loot sends haulers to fetch it.
    if not common.threats().any then claim_abandoned() end

    -- Behind gates we shut ourselves, whoever is outside is cut off on purpose, and
    -- digging them a way in digs one for the enemy.
    local okl, lever = pcall(reqscript, 'antfarm_lever')
    if okl and lever and lever.report and (lever.report().closed or 0) > 0 then return end

    -- Twice in a row before digging anything: one look can catch a dwarf mid-dig.
    if #cut_off() == 0 and #severed() == 0 then st.seen, st.remedy = 0, 0; return end
    st.seen = (st.seen or 0) + 1
    if st.seen >= 2 and now - (st.last_remedy or -REMEDY_EVERY_SEC) >= REMEDY_EVERY_SEC then
        st.last_remedy = now
        rejoin()
    end
end

function report()
    local lost, _, supplies = cut_off()
    local names = {}
    for i = 1, math.min(#lost, 6) do
        table.insert(names, dfhack.df2utf(dfhack.TranslateName(lost[i].name)))
    end
    return {cut_off = #lost, names = names, supplies = supplies, severed = #severed(),
            notes = antfarm_rescue_state.notes}
end

if dfhack_flags and dfhack_flags.module then
    return
end

local args = {...}
if args[1] == 'rejoin' then
    local ok, what = rejoin()
    print('antfarm_rescue: ' .. (ok and 'digging ' or '') .. tostring(what))
elseif args[1] == 'peace' then
    print(('antfarm_rescue: ended %d fight(s)'):format(end_feuds(true)))
elseif args[1] == 'claim' then
    print(('antfarm_rescue: claimed %d item(s)'):format(claim_abandoned()))
else
    local r = report()
    if r.severed > 0 then
        print(('antfarm_rescue: %d level(s) of the shaft cannot be reached from the surface')
            :format(r.severed))
    end
    if r.cut_off == 0 then print('antfarm_rescue: every citizen can reach food and drink')
    else
        print(('antfarm_rescue: %d citizen(s) CUT OFF from %d units of food and drink: %s')
            :format(r.cut_off, r.supplies, table.concat(r.names, ', ')))
    end
end
