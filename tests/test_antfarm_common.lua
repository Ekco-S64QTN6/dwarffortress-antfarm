-- Tests for antfarm_common.lua: citizens, usable goods, and what counts as a threat.
--
-- Run: lua tests/test_antfarm_common.lua   (from the repository root)

local stub = dofile('tests/df_stub.lua')
local SCRIPT = 'game/hack/scripts/antfarm_common.lua'

local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then pass = pass + 1; print('  ok    ' .. name); return end
    fail = fail + 1
    print(('  FAIL  %s%s'):format(name, detail ~= nil and ('  -- ' .. tostring(detail)) or ''))
end

print('antfarm_common')

local function item(kind, stack, flags)
    return {flags = flags or {}, getType = function() return kind end,
            getStackSize = function() return stack end}
end

local function unit(opts)
    opts.flags1 = opts.flags1 or {}
    if opts.citizen == nil then opts.citizen = false end
    return opts
end

do
    local w = stub.new()
    w.df.global.world.units.active = {{id = 1}, {id = 2, active = false}, {id = 3, citizen = false}}
    local env = stub.load(w, SCRIPT)
    check('the dead are not citizens', #env.citizens() == 1, #env.citizens())
end

-- A fort of 38 with an empty cellar read "125 drink": all of it a caravan's.
do
    local w = stub.new()
    w.df.item_type = {DRINK = 7, FOOD = 8}
    w.df.global.world.items = {all = {
        item(7, 25), item(7, 100, {trader = true}), item(7, 5, {forbid = true}),
        item(7, 5, {rotten = true}), item(8, 3)}}
    local env = stub.load(w, SCRIPT)
    check('counts units, and only what the fort may use', env.count_units(7) == 25, env.count_units(7))
end

do
    local w = stub.new()
    local env = stub.load(w, SCRIPT)
    local function seen(units) w.df.global.world.units.active = units; return env.threats() end
    local function goblins(n)
        local out = {}
        for i = 1, n do out[i] = unit{invader = true} end
        return out
    end
    check('nothing about', not seen({}).any)
    local t = seen(goblins(1))
    check('a lone thief is noticed but closes no gate', t.any and not t.serious)
    check('an army does', seen(goblins(4)).serious)
    check('so does one great beast', seen({unit{beast = true}}).serious)
    check('the walking dead count, whoever they were', seen({unit{undead = true}}).any)
    check('not one in a cage', not seen({unit{beast = true, flags1 = {caged = true}}}).any)
    check('nor one nobody has seen', not seen({unit{beast = true, hidden = true}}).any)
    check('nor a tame one', not seen({unit{beast = true, tame = true}}).any)
end

do
    local w = stub.new()
    local env = stub.load(w, 'game/hack/scripts/antfarm_common.lua')
    local F = w.df.manager_order.T_frequency
    w.df.job_type.WeaveCloth = 88
    local sent, answer = {}, 0
    w.dfhack.run_command = function(...) sent[#sent + 1] = table.concat({...}, ' '); return answer end
    local orders = w.df.global.world.manager_orders
    orders:push{job_type = 88, frequency = F.Daily, amount_left = 5, reaction_name = '', material_category = {silk = true}}
    check('a standing order still waiting for stock does not count', env.order_once('WeaveCloth', 3, nil, 'silk') == 3
          and sent[1] == 'workorder {"job":"WeaveCloth","amount_total":3,"material_category":["silk"]}', sent[1])
    orders:push{job_type = 88, frequency = F.OneTime, amount_left = 3, reaction_name = '', material_category = {silk = true}}
    check('one already asked for does', env.order_once('WeaveCloth', 3, nil, 'silk') == 3 and #sent == 1)
    env.order_once('WeaveCloth', 5, nil, 'silk')
    check('only the difference is added', sent[2] and sent[2]:find('"amount_total":2', 1, true) ~= nil, sent[2])
    env.order_once('WeaveCloth', 1, nil, 'yarn')
    check('another material is another order', #sent == 3)
    answer = 7
    check('a refused order is not reported as placed', env.order_once('WeaveCloth', 4, nil, 'plant') == 0)
end

do
    local w = stub.new()
    local env = stub.load(w, 'game/hack/scripts/antfarm_common.lua')
    w.dfhack.units.isAdult = function(u) return not u.child end
    local function dwarf(busy, child) return {citizen = true, child = child, job = {current_job = busy and {} or nil}, flags1 = {}} end
    check('nobody here, nobody idle', env.idle_share() == 0)
    w.df.global.world.units.active = {dwarf(true), dwarf(false), dwarf(false), dwarf(true), dwarf(false, true)}
    check('children at play are not idle hands', env.idle_share() == 0.5, env.idle_share())
end

print(('\n%d passed, %d failed'):format(pass, fail))
os.exit(fail == 0 and 0 or 1)
