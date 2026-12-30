-- Tests for antfarm_lever.lua: connecting levers, closing gates once, and opening them again.
--
-- Run: lua tests/test_antfarm_lever.lua   (from the repository root)

local stub = dofile('tests/df_stub.lua')
local SCRIPT = 'game/hack/scripts/antfarm_lever.lua'

local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then pass = pass + 1; print('  ok    ' .. name); return end
    fail = fail + 1
    print(('  FAIL  %s%s'):format(name, detail ~= nil and ('  -- ' .. tostring(detail)) or ''))
end

print('antfarm_lever')

local BRIDGE, TRAP = 1, 2
local LEVER = 9

local function world()
    local w = stub.new()
    local df = w.df
    df.building_type = {Bridge = BRIDGE, Trap = TRAP}
    df.trap_type = {Lever = LEVER, CageTrap = 3}
    df.job_type.PullLever, df.job_type.LinkBuildingToTrigger = 60, 61
    df.general_ref_type = {BUILDING_HOLDER = 5}
    df.general_ref_building_triggertargetst = 'target'
    df.general_ref_building_holderst = 'holder'
    df.specific_ref, df.specific_ref_type = 'specific_ref', {JOB = 2}
    df.job_item_ref = {T_role = {LinkToTarget = 3, LinkToTrigger = 4}}
    df.job = {new = function()
        return {pos = {}, general_refs = stub.vector{}, items = stub.vector{}}
    end}
    w.linked = {}
    w.dfhack.job.linkIntoWorld = function(job) table.insert(w.linked, job) end
    w.dfhack.items = {getGeneralRef = function(mech) return {building_id = mech.target} end}
    w.dfhack.run_command = function(cmd) table.insert(w.commands, cmd); return 0 end
    local all, byid = stub.vector{}, {}
    df.global.world.buildings = {all = all}
    df.global.world.items.other.TRAPPARTS = stub.vector{}
    df.building = {find = function(id) return byid[id] end}
    local function add(b)
        b.centerx, b.centery, b.z = 1, 1, 1
        b.jobs = stub.vector{}
        b.getType = function() return b.kind end
        b.getBuildStage = function() return b.stage or 1 end
        b.getMaxBuildStage = function() return 1 end
        all:push(b); byid[b.id] = b
        return b
    end
    function w.bridge(id, name, shut)
        return add{id = id, name = name, kind = BRIDGE,
                   gate_flags = {closed = shut or false, closing = false}}
    end
    function w.lever(id, name, target)
        local mechs = target and {{target = target}} or {}
        return add{id = id, name = name, kind = TRAP, trap_type = LEVER,
                   linked_mechanisms = stub.vector(mechs)}
    end
    function w.mechanisms(n)
        for _ = 1, n do
            df.global.world.items.other.TRAPPARTS:push{flags = {}, specific_refs = setmetatable({}, {
                __index = function(t, k) return ({insert = function(_, _, v)
                    v.data = {}; t[0] = v end})[k] end, __len = function() return 1 end})}
        end
    end
    -- What a finished pull does to the gate.
    function w.pulled(bridge) bridge.gate_flags.closed = not bridge.gate_flags.closed end
    return w
end

local function load(w)
    return stub.load(w, SCRIPT)
end

-- The old lockdown pulled on every alarm, and a lever is a toggle: the second alarm of
-- the same siege let the goblins in.
do
    local w = world()
    local gate = w.bridge(1, 'outer main gate')
    w.lever(2, 'outer main gate', 1)
    local env = load(w)
    check('an open gate is closed', env.lockdown() == 1 and w.commands[1] == 'lever pull 2 --high', w.commands[1])
    w.pulled(gate)
    env.antfarm_lever_state.last_pull = {}
    check('a second alarm leaves the closed gate closed', env.lockdown() == 0 and #w.commands == 1, #w.commands)

    env = load(w)          -- a crash and a reload: only what is in the save survives
    env.antfarm_lever_state = {last_pull = {}, notes = {}, last_run = 0}
    check('after a reload it still knows which gate to open', env.release() == 1, #w.commands)
    w.pulled(gate)
    env.antfarm_lever_state.last_pull = {}
    check('and opens it only once', env.release() == 0 and env.release() == 0 and #w.commands == 2, #w.commands)
end

do
    local w = world()
    w.bridge(1, 'left outer gate', true)
    w.lever(2, 'left outer gate', 1)
    w.lever(3, 'outer main gate')
    w.bridge(4, 'barracks gate')
    w.lever(5, 'barracks gate', 4)
    w.lever(6, 'Pantry Door', 4)
    local env = load(w)
    check('shut, unconnected, barracks and pantry are all left alone', env.lockdown() == 0, w.commands[1])
    check('a gate somebody else closed is not opened', env.release() == 0 and #w.commands == 0)
end

do
    local w = world()
    w.bridge(1, 'outer main gate')
    w.bridge(2, 'left inner gate').stage = 0
    local main, inner = w.lever(3, 'Outer Main Gate'), w.lever(4, 'left inner gate')
    local env = load(w)
    w.mechanisms(1)
    check('one mechanism connects nothing', env.link_levers() == 0)
    w.mechanisms(3)
    check('a lever is connected to the finished bridge of its name', env.link_levers() == 1 and #main.jobs == 1)
    local job = main.jobs[0]
    check('with a mechanism for each end', #job.items == 2 and job.items[0].role == 3 and job.items[1].role == 4)
    check('and both buildings named', job.general_refs[0].building_id == 1 and job.general_refs[1].building_id == 3)
    check('an unfinished bridge waits', #inner.jobs == 0)
    check('not queued twice', env.link_levers() == 0)
end

do
    local w = world()
    local gate = w.bridge(1, 'outer main gate')
    w.lever(2, 'outer main gate', 1)
    w.now = 1000000
    local env = load(w)
    local function step(ms) w.advance(ms); env.antfarm_lever_state.last_pull = {}; env.tick() end
    step(10000)
    check('a quiet day pulls nothing', #w.commands == 0)
    local beast = {beast = true, citizen = false, flags1 = {}}
    w.df.global.world.units.active:push(beast)
    step(10000)
    check('a beast in sight closes the gate without being told', #w.commands == 1)
    w.pulled(gate)
    beast.active = false
    step(10000)
    check('it stays shut while the danger is fresh', #w.commands == 1)
    step(70000)
    check('and opens when it is over', #w.commands == 2)
end

-- One goblin left standing in a pond, and no caravan ever again.
do
    local w = world()
    local gate = w.bridge(1, 'outer main gate')
    w.lever(2, 'outer main gate', 1)
    w.now = 1000000
    local env = load(w)
    local function step(ms) w.advance(ms); env.antfarm_lever_state.last_pull = {}; env.tick() end
    local raid = {}
    for i = 1, 4 do raid[i] = {invader = true, citizen = false, flags1 = {}}; w.df.global.world.units.active:push(raid[i]) end
    step(10000)
    w.pulled(gate)
    for i = 1, 3 do raid[i].active = false end
    step(70000)
    check('a straggler keeps the gate shut for a while', #w.commands == 1)
    step(300000)
    check('but not for good', #w.commands == 2)
end

-- Dreamfort's "Inside" burrow has no area and its "Siege" alert was never sounded.
do
    local w = world()
    w.bridge(1, 'outer main gate'); w.lever(2, 'outer main gate', 1)
    local inside = {id = 7, name = 'Inside', block_x = stub.vector{}}
    w.df.burrow = {find = function(id) return id == 7 and inside or nil end}
    local alerts = {list = stub.vector{{name = 'Inactive', burrows = {}}, {name = 'Siege', burrows = {7}}}, civ_alert_idx = 0}
    w.df.global.ui.alerts = alerts
    local drawn, blocks, calls = {}, {}, 0
    w.dfhack.maps.getTileBlock = function(x, y, z)
        if z > 41 and z ~= 1 then return nil end
        local key = (x // 16) .. ',' .. (y // 16) .. ',' .. z
        blocks[key] = blocks[key] or {block_burrows = {}}
        return blocks[key]
    end
    w.dfhack.burrows = {setAssignedBlockTile = function(b, block, tx, ty, on)
        calls = calls + 1
        if not block.block_burrows.next then
            local mask = {id = b.id, tile_bitmask = {bits = {}}}
            block.block_burrows.next = {item = mask}
            b.block_x:push(1); drawn[#drawn + 1] = mask
        end
    end}
    w.scripts = {antfarm_blueprint = {plan_summary = function()
        return w.plan end}}
    w.now = 1000000
    local env = load(w)
    local function step(ms) w.advance(ms); env.antfarm_lever_state.last_pull = {}; env.tick() end
    local beast = {beast = true, citizen = false, flags1 = {}}
    w.df.global.world.units.active:push(beast)
    step(10000)
    check('without a plan there is no area, and no alert', alerts.civ_alert_idx == 0)
    w.plan = {anchor = {x = 50, y = 50}, levels = {surface = 42, apartments = 30}}
    step(10000)
    check('danger draws the area below ground and sounds the alert', alerts.civ_alert_idx == 1 and #drawn > 300, #drawn)
    check('whole blocks at a time, or the game stands still', calls < 1000 and drawn[1].tile_bitmask.bits[15] == 0xFFFF, calls)
    local n = #drawn
    beast.active = false
    step(70000)
    check('the alert ends with the danger', alerts.civ_alert_idx == 0)
    beast.active = true
    step(10000)
    check('an area that is there is not drawn again', alerts.civ_alert_idx == 1 and #drawn == n)
    alerts.civ_alert_idx = 5
    beast.active = false
    step(70000)
    check("the operator's own alert stays on", alerts.civ_alert_idx == 5)
end

print(('\n%d passed, %d failed'):format(pass, fail))
os.exit(fail == 0 and 0 or 1)
