-- vitals.lua, for tools/headless.sh only: how a fort is doing, in one line of key=value.

local common = reqscript('antfarm_common')
local out = {}
local function add(k, v) table.insert(out, k .. '=' .. tostring(v):gsub('%s+', '_')) end

local t = df.global.cur_year_tick
add('date', ('%d-%02d-%02d'):format(df.global.cur_year, t // 33600 + 1, t % 33600 // 1200 + 1))

local n = {pop = 0, idle = 0, thirst = 0, hunger = 0, sleepy = 0, stress = 0, unhappy = 0, hurt = 0}
for _, u in ipairs(common.citizens()) do
    n.pop = n.pop + 1
    if not u.job.current_job and not dfhack.units.isBaby(u) and not dfhack.units.isChild(u) then n.idle = n.idle + 1 end
    n.thirst = math.max(n.thirst, u.counters2.thirst_timer)
    n.hunger = math.max(n.hunger, u.counters2.hunger_timer)
    n.sleepy = math.max(n.sleepy, u.counters2.sleepiness_timer)
    local stress = u.status.current_soul and u.status.current_soul.personality.stress_level or 0
    n.stress = math.max(n.stress, stress)
    if stress > 25000 then n.unhappy = n.unhappy + 1 end
    if u.health and u.health.flags.rq_diagnosis then n.hurt = n.hurt + 1 end
end
local dead = 0
for _, u in ipairs(df.global.world.units.all) do
    if u.civ_id == df.global.ui.civ_id and u.race == df.global.ui.race_id and dfhack.units.isDead(u) then dead = dead + 1 end
end
for _, k in ipairs({'pop', 'idle'}) do add(k, n[k]) end
add('dead', dead)
for _, k in ipairs({'thirst', 'hunger', 'sleepy', 'stress', 'unhappy', 'hurt'}) do add(k, n[k]) end

local items = {}
for _, it in ipairs(df.global.world.items.all) do
    if not it.flags.trader and not it.flags.garbage_collect then
        local key = df.item_type[it:getType()]
        items[key] = (items[key] or 0) + it:getStackSize()
    end
end
local food = 0
for _, k in ipairs({'FOOD', 'MEAT', 'FISH', 'CHEESE', 'PLANT'}) do food = food + (items[k] or 0) end
add('drink', items.DRINK or 0)
add('food', food)
for _, k in ipairs({'BED', 'WOOD', 'BOULDER', 'BLOCKS', 'BARREL', 'CLOTH', 'CORPSE'}) do add(k:lower(), items[k] or 0) end

local ok, bp = pcall(reqscript, 'antfarm_blueprint')
local okp, plan = pcall(function() return ok and bp.progress() end)
if okp and plan then
    add('step', plan.step)
    add('label', plan.label)
    add('gate', plan.status)
    add('stalled', plan.stalled and plan.stall_reason or 'no')
end
add('paused', df.global.pause_state)
add('screen', dfhack.gui.getCurFocus(true))
add('orders', #df.global.world.manager_orders)
add('fps', df.global.enabler.calculated_fps)
print(table.concat(out, ' '))
