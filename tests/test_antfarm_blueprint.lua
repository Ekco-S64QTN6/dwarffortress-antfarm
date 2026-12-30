-- Tests for antfarm_blueprint.lua: the guided Dreamfort build.
--
-- Run: lua tests/test_antfarm_blueprint.lua   (from the repository root)

local stub = dofile('tests/df_stub.lua')
local BP = 'game/hack/scripts/antfarm_blueprint.lua'

local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then pass = pass + 1; print('  ok    ' .. name); return end
    fail = fail + 1
    print(('  FAIL  %s%s'):format(name, detail and ('  -- ' .. tostring(detail)) or ''))
end

local function fresh()
    local w = stub.new()
    w.center_x, w.center_y = 96, 96
    local env = stub.load(w, BP)
    return w, env
end

-- Build a column the survey should accept: air above, walkable ground, soil,
-- then deep clean rock. Mirrors the layout in AGENTS.md 6.4.
local function good_column(w, cx, cy)
    local M, S = w.df.tiletype_material, w.df.tiletype_shape
    local half = 10
    local function fill(z, mat, shape, opts)
        for x = cx - half, cx + half do
            for y = cy - half, cy + half do
                w.set_tile(x, y, z, mat, shape, opts)
            end
        end
    end
    for z = 42, 50 do fill(z, M.AIR, S.EMPTY) end
    fill(41, M.SOIL, S.FLOOR)                 -- the surface: where dwarves stand
    fill(40, M.SOIL, S.WALL)                  -- farming: soil
    for z = 39, 20, -1 do fill(z, M.STONE, S.WALL) end  -- deep clean rock
    return 41, 40, 39
end

print('antfarm_blueprint')

-- ---------------------------------------------------------------- --
-- geology survey                                                    --
-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    good_column(w, 96, 96)
    local levels, report = env.survey(96, 96)
    check('survey finds a site in a clean column', levels ~= nil, report)
    if levels then
        check('the surface is the walkable level, not the first solid one',
              levels.surface == 41, tostring(levels.surface))
        check('farming lands on the soil layer', levels.farming == 40,
              tostring(levels.farming))
        check('industry lands on rock', levels.industry == 39, tostring(levels.industry))
        -- Report finding D-04: fort_zlevels reads levels.stairs_top, which
        -- nothing used to write, so a stairs-gated step saw zero pending work.
        check('stairs_top is stored, not just computed on the fly',
              levels.stairs_top == 40, tostring(levels.stairs_top))
        check('the derived levels follow Dreamfort offsets',
              levels.services == 38 and levels.guildhall == 34
              and levels.suites == 33 and levels.apartments == 32,
              ('services=%s guildhall=%s suites=%s apartments=%s'):format(
                  levels.services, levels.guildhall, levels.suites, levels.apartments))
    end
end

do
    local w, env = fresh()
    local M, S = w.df.tiletype_material, w.df.tiletype_shape
    for z = 42, 50 do w.fill_level(z, M.AIR, S.EMPTY, 10) end
    w.fill_level(41, M.SOIL, S.FLOOR, 10)
    w.fill_level(40, M.SOIL, S.WALL, 10, {water_table = true})
    for z = 39, 20, -1 do w.fill_level(z, M.STONE, S.WALL, 10, {water_table = true}) end
    local levels, report = env.survey(96, 96)
    check('an aquifer column is refused rather than anchored', levels == nil, report)
end

-- ---------------------------------------------------------------- --
-- counting outstanding work                                         --
-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    local levels = {surface = 41, farming = 40, industry = 39}
    -- Put the only designation in the very first map block. ipairs() on a DF
    -- vector starts at index 1, so this tile used to be invisible to the gate
    -- and the gate stayed open with work outstanding (AGENTS.md 6.1.4).
    w.designate(0, 0, 40)
    local n = env.count_pending_digs(levels)
    check('a designation in the first map block is counted', n == 1, tostring(n))
end

do
    local w, env = fresh()
    local levels = {surface = 41, farming = 40, industry = 39}
    w.designate(50, 50, 41)
    w.designate(60, 60, 40)
    check('scoping to one level ignores the others',
          env.count_pending_digs(levels, {'surface'}) == 1,
          tostring(env.count_pending_digs(levels, {'surface'})))
    check('the unscoped count sees both', env.count_pending_digs(levels) == 2,
          tostring(env.count_pending_digs(levels)))
end

do
    local w, env = fresh()
    w.job_list = {
        {job_type = w.df.job_type.ConstructBuilding, pos = {x = 1, y = 1, z = 41}},
        {job_type = w.df.job_type.ConstructBuilding, pos = {x = 1, y = 1, z = 39}},
        {job_type = w.df.job_type.Dig, pos = {x = 1, y = 1, z = 39}},
    }
    check('construction jobs are counted', env.count_pending_builds() == 2,
          tostring(env.count_pending_builds()))
    check('and can be scoped to a level, so a mason on the surface does not '
          .. 'hold up the industry level',
          env.count_pending_builds({[39] = true}) == 1,
          tostring(env.count_pending_builds({[39] = true})))
end

-- ---------------------------------------------------------------- --
-- picking a site with no human                                      --
-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    good_column(w, 96, 96)
    w.add_citizen(1, 94, 96, 41)
    w.add_citizen(2, 98, 96, 41)
    local best, rejected = env.best_anchor(96, 96, 0)
    check('a site is found near the dwarves', best ~= nil,
          rejected and table.concat(rejected, '; '))
    if best then
        check('it anchors on the surveyed column', best.x == 96 and best.y == 96,
              ('%d,%d'):format(best.x, best.y))
    end
end

do
    local w, env = fresh()
    -- No geology at all: every candidate must be refused, and it must say so
    -- rather than anchoring somewhere unbuildable.
    w.add_citizen(1, 96, 96, 41)
    local ok = env.autostart()
    check('autostart refuses when there is nowhere to build', ok == false)
    check('and explains why', #w.errors > 0, tostring(#w.errors))
end

do
    local w, env = fresh()
    good_column(w, 96, 96)
    w.add_citizen(1, 96, 96, 41)
    local ok = env.autostart(0)
    check('autostart anchors and starts the build', ok == true)
    local prog = env.progress()
    check('the plan reports itself anchored', prog.anchored == true)
    check('auto mode is on', prog.auto == true)
    check('it starts at step 1', prog.step == 1, tostring(prog.step))
end

do
    local w, env = fresh()
    good_column(w, 96, 96)
    w.add_citizen(1, 96, 96, 41)
    env.autostart(0)
    local before = env.progress().anchor
    env.autostart(0)   -- second call must not re-site the fort
    check('autostart is idempotent', env.progress().anchor == before,
          tostring(env.progress().anchor))
end

-- ---------------------------------------------------------------- --
-- a step that reports success but does nothing (report F-05)        --
-- ---------------------------------------------------------------- --
-- Anchor a fort and hand the tests a clean slate.
--
-- autostart turns auto mode on, and auto mode applies the first step straight
-- away -- which is the point of it. Give that first step a successful quickfort
-- so it does not leave a warning behind, then take auto off so each test drives
-- apply_step itself.
local QF_OK = 'run of dreamfort.csv successfully completed\n'
           .. '  Tiles designated for digging: 431\n'

local function anchored(w, env)
    good_column(w, 96, 96)
    w.add_citizen(1, 96, 96, 41)
    w.command_output = setmetatable({}, {__index = function() return QF_OK end})
    env.autostart(0)
    env.set_auto(false)
    w.commands = {}
end

-- Dreamfort's vents assume farming sits one level under the surface; ours is deeper.
do
    local w, env = fresh()
    anchored(w, env)
    local plan = {anchor = {x = 100, y = 101}, levels = {surface = 72, farming = 70}}
    w.commands = {}
    local tiles = env.extend_vents(plan)
    local joined = table.concat(w.commands, '|')
    check('vents repeat on the level between the surface and farming',
          joined:find('/surface_channel --cursor 100,101,71', 1, true) ~= nil, joined)
    check('they do not touch the farming level itself',
          joined:find('100,101,70', 1, true) == nil, joined)
    check('the tiles are counted', tiles > 0, tiles)
    w.commands = {}
    env.extend_vents(plan)
    check('and it only happens once', #w.commands == 0, #w.commands)

    local shallow = {anchor = {x = 1, y = 1}, levels = {surface = 72, farming = 71}}
    w.commands = {}
    env.extend_vents(shallow)
    check('a farming level right under the surface needs nothing', #w.commands == 0, #w.commands)
end

-- Sealed designations: drop them only when nothing could ever reach them.
do
    local function sealed_world()
        local w, env = fresh()
        local z = 40
        w.set_tile(50, 50, z, w.df.tiletype_material.SOIL, w.df.tiletype_shape.WALL)
        w.designate(50, 50, z, w.df.tile_dig_designation.Default)
        local plan = {levels = {surface = 42, farming = z}}
        return w, env, plan, w.block_at(50, 50, z), z
    end

    local w, env, plan, block = sealed_world()
    check('a level nobody has reached is left alone',
          env.clear_sealed(plan, {'farming'}) == 0 and block.designation[2][2].dig ~= 0)

    block.walkable[15][15] = 7
    check('sealed tiles on a reached level are dropped',
          env.clear_sealed(plan, {'farming'}) == 1 and block.designation[2][2].dig == 0)

    w, env, plan, block = sealed_world()
    block.walkable[15][15] = 7
    block.walkable[3][3] = 7
    check('a tile with a way in is kept: miners can still get to it',
          env.clear_sealed(plan, {'farming'}) == 0 and block.designation[2][2].dig ~= 0)
end

-- Stockpile links cross one z-level in Dreamfort; ours cross the real depth.
do
    local w, env = fresh()
    local csv = table.concat({
        '#query label(other) start(1; 1)', 'keep,<&',
        '#query label(farming_link) start(16; 18) hidden() set links', '',
        ',,t{Down 6}{Left 10}<&,`,t{Up 2}{Right 11}<&',
        '#query label(after) start(1; 1)', 'keep,<&', ''}, '\n')
    local text = env.link_blueprint_text(csv, 'farming_link', 2)
    check('the label line is kept, so quickfort can find it',
          text:find('label(farming_link)', 1, true) ~= nil)
    check('every link climbs the real depth',
          text:find('t{Down 6}{Left 10}<<&', 1, true) and text:find('t{Up 2}{Right 11}<<&', 1, true), text)
    check('other blueprints stay out of it', not text:find('keep', 1, true), text)
    check('a missing label is not an empty file', env.link_blueprint_text(csv, 'nope', 2) == nil)
end

do
    -- At depth 2 /farming2 runs section by section, without Dreamfort's own link.
    local w, env = fresh()
    anchored(w, env)
    local plan = env.progress()
    local levels = env.antfarm_plan.levels
    levels.farming = levels.surface - 2
    env.antfarm_plan.step = 7
    w.commands = {}
    check('the farming step advances', env.apply_step(7, true) == true)
    local joined = table.concat(w.commands, '|')
    check('its sections run one by one', joined:find('-n /farming_build', 1, true) ~= nil
          and joined:find('-n /farming_query_stockpiles', 1, true) ~= nil, joined)
    check('the meta blueprint with the one-level links does not',
          joined:find('run library/dreamfort.csv -n /farming2', 1, true) == nil, joined)
    check('orders still come from the meta blueprint',
          joined:find('orders library/dreamfort.csv -n /farming2', 1, true) ~= nil, joined)
end

-- A step that keeps failing: bounded retries, and its orders imported only once.
do
    local w, env = fresh()
    anchored(w, env)
    local step_before = env.progress().step
    env.antfarm_plan.step = 5
    w.command_status = 1
    w.commands = {}
    check('first failure holds the step', env.apply_step(5, false) == false and env.progress().step == 5)
    check('second failure holds it too', env.apply_step(5, false) == false and env.progress().step == 5)
    check('the third moves on instead of blocking the fort for good',
          env.apply_step(5, false) == true and env.progress().step == 6, env.progress().step)
    local warned = table.concat(env.progress().warnings, ' | ')
    check('and says so', warned:find('moving on', 1, true) ~= nil, warned)
end

do
    local w, env = fresh()
    anchored(w, env)
    env.antfarm_plan.step = 5
    w.commands = {}
    local real = w.dfhack.run_command_silent
    w.dfhack.run_command_silent = function(cmd)
        table.insert(w.commands, cmd)
        if cmd:find('quickfort run', 1, true) then return 'boom', 1 end
        return QF_OK, 0
    end
    env.apply_step(5, false)
    env.apply_step(5, false)
    local orders = 0
    for _, c in ipairs(w.commands) do if c:find('quickfort orders', 1, true) then orders = orders + 1 end end
    check('a retry does not import the orders again', orders == 1, orders)
    w.dfhack.run_command_silent = real
end

-- The fort's front door: surface stairs that went missing are put back.
do
    local function door_world()
        local w, env = fresh()
        local M, S = w.df.tiletype_material, w.df.tiletype_shape
        w.set_tile(99, 50, 42, M.SOIL, S.FLOOR)
        w.set_tile(101, 50, 42, M.SOIL, S.FLOOR)
        local plan = {step = 7, anchor = {x = 100, y = 50}, levels = {surface = 42, farming = 40}}
        return w, env, plan, w.block_at(99, 50, 42), w.block_at(101, 50, 42)
    end
    local D = 'DownStair'

    local w, env, plan, a, b = door_world()
    check('missing surface stairs are designated again', env.ensure_entrance(plan) == 2, plan.entrance_tries)
    check('as down-stairs', a.designation[99 % 16][50 % 16].dig == w.df.tile_dig_designation[D]
          and b.designation[101 % 16][50 % 16].dig == w.df.tile_dig_designation[D])
    check('not twice while they are still designated', env.ensure_entrance(plan) == 0)

    w, env, plan, a = door_world()
    local M, S = w.df.tiletype_material, w.df.tiletype_shape
    w.set_tile(99, 50, 42, M.SOIL, S.STAIR_DOWN)
    check('one finished stair is a working door', env.ensure_entrance(plan) == 0)

    w, env, plan = door_world()
    plan.step = 2
    check('too early: /surface1 has not run yet', env.ensure_entrance(plan) == 0)

    w, env, plan, a = door_world()
    plan.entrance_tries = 5
    check('gives up rather than fight DF forever', env.ensure_entrance(plan) == 0)
end

-- A few tiles that will never finish must not hold a step forever.
do
    local w, env = fresh()
    anchored(w, env)
    local levels = env.antfarm_plan.levels
    env.antfarm_plan.step = 5
    env.antfarm_plan.attempts = {}
    w.designate(96, 96, levels.surface, w.df.tile_dig_designation.Default)
    local pending
    w.dfhack.timeout = function(_, _, fn) pending = fn; return 1 end
    local real_time, clock = os.time, 1000000
    os.time = function() return clock end
    env.set_auto(true)
    local function poll(n)
        for _ = 1, n do
            w.advance(10000)
            clock = clock + 10
            local fn = pending
            pending = nil
            if fn then fn() end
        end
    end
    poll(10)
    check('a short wait holds the step', env.progress().step == 5, env.progress().step)
    poll(70)
    os.time = real_time
    check('a stubborn leftover is stepped past', env.progress().step > 5, env.progress().step)
    local warned = table.concat(env.progress().warnings, ' | ')
    check('and it is recorded', warned:find('moved on', 1, true) ~= nil, warned)
end

-- 60 doors waiting for two masons. The clean-up freed the list node it stood on (the game
-- crashed), and without that it would have thrown away every door in the fort.
do
    local w, env = fresh()
    anchored(w, env)
    local levels = env.antfarm_plan.levels
    env.antfarm_plan.step, env.antfarm_plan.attempts, env.antfarm_plan.last_run = 11, {}, 0
    local job_type = w.df.job_type.ConstructBuilding
    env.ensure_entrance = function() return 0 end
    w.job_list = {}
    for i = 1, 60 do
        for _, z in pairs(levels) do
            table.insert(w.job_list, {id = i, job_type = job_type, flags = {suspend = true}, pos = {x = 60 + i, y = 60, z = z}})
        end
    end
    local all, removed = #w.job_list, 0
    w.dfhack.job = w.dfhack.job or {}
    w.dfhack.job.getHolder = function(job) job.site = job.site or {flags = {exists = false}, job = job}; return job.site end
    w.dfhack.job.removeJob = function() removed = removed + 1 end
    w.dfhack.buildings.deconstruct = function(site)
        removed = removed + 1
        for i, job in ipairs(w.job_list) do if job == site.job then table.remove(w.job_list, i) break end end
    end
    local pending
    w.dfhack.timeout = function(_, _, fn) pending = fn; return 1 end
    local real_time, clock = os.time, 1000000
    os.time = function() return clock end
    env.set_auto(true)
    local function poll(n)
        for _ = 1, n do
            w.advance(10000)
            clock = clock + 10
            local fn = pending
            pending = nil
            if fn then fn() end
        end
    end
    poll(100)
    check('a wait for furniture first gets its full time', env.progress().step == 11, env.progress().step)
    poll(100)
    os.time = real_time
    check('then the plan goes on', env.progress().step > 11, env.progress().step)
    check('and every site stays for the masons', removed == 0 and #w.job_list == all, removed)
    env.cancel_suspended_builds()
    check('the operator can still clear them, all in one go', #w.job_list == 0 and removed == all, #w.job_list)
end

-- The opening must not be paced. A live embark spent four real minutes getting to
-- /surface2 with five of seven dwarves idle, because every step waited 60 seconds
-- behind the last whether or not it had anything to wait for.
local function drive_auto(w, env, seconds)
    local pending
    w.dfhack.timeout = function(_, _, fn) pending = fn; return 1 end
    env.set_auto(true)
    for _ = 1, seconds * 2 do
        w.advance(500)
        local fn = pending
        pending = nil
        if fn then fn() end
    end
end

do
    local w, env = fresh()
    anchored(w, env)
    drive_auto(w, env, 5)
    check('ungated opening steps run back to back, no waiting between them',
          env.progress().step >= 5, env.progress().step)
end

do
    -- ...but a step that did nothing keeps its pace, or three retries burn off in
    -- a second and it is written off before the level it needs is dug.
    local w, env = fresh()
    anchored(w, env)
    w.command_output = setmetatable({}, {__index = function()
        return 'run of dreamfort.csv successfully completed\n'
            .. '  Tiles designated for digging: 0\n'
    end})
    local step_before = env.progress().step
    drive_auto(w, env, 30)
    check('a step that did nothing is not retried at full speed',
          env.progress().step == step_before, env.progress().step)
    check('and is not written off', #env.progress().warnings == 0)
end

do
    local w, env = fresh()
    anchored(w, env)
    w.command_output = setmetatable({}, {__index = function()
        return 'run of dreamfort.csv -n /setup successfully completed\n'
            .. '  Tiles designated for digging: 0\n'
            .. '  Tiles outside map boundary: 120\n'
    end})
    local step_before = env.progress().step
    local applied = env.apply_step(step_before, false)
    check('a blueprint that affects 0 tiles does not advance the checklist',
          applied == false and env.progress().step == step_before,
          ('applied=%s step=%d'):format(tostring(applied), env.progress().step))
    check('the attempt is counted', env.progress().attempts == 1,
          tostring(env.progress().attempts))

    env.apply_step(step_before, false)
    env.apply_step(step_before, false)
    check('after the retry budget it moves on rather than wedging the build',
          env.progress().step == step_before + 1, tostring(env.progress().step))
    check('and records a warning saying what is missing',
          #env.progress().warnings > 0,
          table.concat(env.progress().warnings, ' | '))
end

do
    local w, env = fresh()
    anchored(w, env)
    w.command_output = setmetatable({}, {__index = function()
        return 'run of dreamfort.csv -n /setup successfully completed\n'
            .. '  Tiles designated for digging: 431\n'
    end})
    local step_before = env.progress().step
    check('a blueprint that did real work advances the checklist',
          env.apply_step(step_before, false) == true
          and env.progress().step == step_before + 1,
          tostring(env.progress().step))
    check('and leaves no warning', #env.progress().warnings == 0)
end

do
    local w, env = fresh()
    anchored(w, env)
    -- quickfort erroring out (bad cursor, missing blueprint) must never look
    -- like a completed step.
    w.command_output = setmetatable({}, {__index = function()
        return 'ERROR: could not find blueprint\n'
    end})
    local step_before = env.progress().step
    check('a quickfort error never advances the checklist',
          env.apply_step(step_before, false) == false
          and env.progress().step == step_before)
    check('the failure is recorded', #env.progress().warnings > 0,
          table.concat(env.progress().warnings, ' | '))
end

do
    local w, env = fresh()
    anchored(w, env)
    w.command_output = setmetatable({}, {__index = function() return '' end})
    -- df-ai's precondition: never drive the UI when the game is not on the map.
    w.push{vtype = 'viewscreen_topicmeetingst'}
    w.scripts = {antfarm_ui = {is_dwarfmode = function() return false end}}
    local step_before = env.progress().step
    check('no blueprint is applied while a menu is open',
          env.apply_step(step_before, false) == false
          and env.progress().step == step_before)
    check('and quickfort was never invoked', #w.commands == 0,
          table.concat(w.commands, ' | '))
end

-- ---------------------------------------------------------------- --
-- getting unstuck from damp stone                                   --
-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    local levels = {surface = 41, farming = 40, industry = 39}
    -- A designated tile next to water: the miner cancels this forever.
    w.designate(50, 50, 40)
    w.set_tile(51, 50, 40, w.df.tiletype_material.POOL, w.df.tiletype_shape.WALL)
    -- ...and one nowhere near water, which must be left alone.
    w.designate(70, 70, 40)
    local cleared = env.unstick(levels)
    check('a designation touching water is cleared', cleared == 1, tostring(cleared))
    check('the dry designation is left alone', w.count_designated() == 1,
          tostring(w.count_designated()))
end

do
    local w, env = fresh()
    local levels = {surface = 41, farming = 40, industry = 39}
    w.designate(50, 50, 40)
    w.set_tile(50, 50, 39, w.df.tiletype_material.STONE, w.df.tiletype_shape.WALL,
               {water_table = true})
    check('an aquifer tile directly below also counts', env.unstick(levels) == 1)
end

-- ---------------------------------------------------------------- --
-- auto on|off is strict (report D-05)                               --
-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    anchored(w, env)
    env.set_auto(false)
    check('set_auto(false) turns auto off', env.progress().auto == false)
    env.set_auto(true)
    check('set_auto(true) turns auto on', env.progress().auto == true)
end

-- A rejected orders-library import must remain pending for a later retry.
-- run_command can return a failure code without throwing, so pcall alone is
-- not evidence that the library was imported.
do
    local w, env = fresh()
    anchored(w, env)
    local attempts = 0
    w.dfhack.run_command = function(command)
        if command == 'orders import library/basic' then
            attempts = attempts + 1
            if attempts == 1 then return 5 end -- simulated non-CR_OK result
        end
        return 0
    end

    check('forced step 5 advances to the basic-order import milestone',
          env.apply_step(5, true) == true)
    check('a failed library import is attempted once and reported',
          attempts == 1 and #w.errors > 0,
          ('attempts=%d errors=%d'):format(attempts, #w.errors))

    env.apply_step(5, true)
    check('the failed basic-order import is retried on a later completed step',
          attempts == 2, tostring(attempts))

    env.apply_step(5, true)
    check('a successful basic-order import is not repeated',
          attempts == 2, tostring(attempts))
end

-- /surface2's stockpiles, laid before the stairs were dug: DF then cancels the digging
-- every time ("Inappropriate dig square"), and the fort stays in two halves.
do
    local function pile(x0, y0, w, h)
        local ext = {}
        for i = 0, w * h - 1 do ext[i] = 1 end
        return {getType = function() return 1 end,
                room = {x = x0, y = y0, width = w, height = h, extents = ext}}
    end
    local function covered_world(building)
        local w, env = fresh()
        local M, S = w.df.tiletype_material, w.df.tiletype_shape
        w.df.building_type = {Stockpile = 1, Civzone = 2, Workshop = 3}
        for x = 96, 104 do
            w.set_tile(x, 50, 42, M.SOIL, S.FLOOR)
            w.set_tile(x, 50, 41, M.SOIL, S.WALL)
            w.block_at(x, 50, 42).occupancy[x % 16][50 % 16].building = 2
        end
        w.dfhack.buildings.findAtTile = function() return building end
        w.removed = 0
        w.dfhack.buildings.deconstruct = function() w.removed = w.removed + 1 end
        return w, env, {step = 7, anchor = {x = 100, y = 50}, levels = {surface = 42, farming = 40, industry = 39}}
    end

    local stock = pile(96, 48, 9, 4)
    local w, env, plan = covered_world(stock)
    check('stairs under a stockpile are designated again', env.ensure_entrance(plan) == 2)
    check('the stockpile gives up those two tiles',
          stock.room.extents[(99 - 96) + 2 * 9] == 0 and stock.room.extents[(101 - 96) + 2 * 9] == 0
          and w.block_at(99, 50, 42).occupancy[99 % 16][50 % 16].building == 0)
    check('and no others', stock.room.extents[(100 - 96) + 2 * 9] == 1
          and w.block_at(98, 50, 42).occupancy[98 % 16][50 % 16].building == 2)
    check('nothing is torn down for it', w.removed == 0)

    w, env, plan = covered_world({getType = function() return 3 end})
    check('a workshop over both tiles is taken down, not dug under', env.ensure_entrance(plan) == 0 and w.removed == 1)

    -- Every pick below, nobody above who could dig.
    w, env, plan = covered_world(nil)
    check('no way out without a stair to dig from', env.dig_out(plan) == 0)
    local M, S = w.df.tiletype_material, w.df.tiletype_shape
    w.set_tile(99, 50, 41, M.SOIL, S.STAIR_UP)
    check('a ramp is cut next to the topmost stair', env.dig_out(plan) == 1
          and w.block_at(98, 50, 41).designation[98 % 16][50 % 16].dig == w.df.tile_dig_designation.Ramp)
    check('once', env.dig_out(plan) == 0)
end

do
    local w, env = fresh()
    local plan = {step = 7, anchor = {x = 100, y = 50}, levels = {surface = 42, farming = 41, industry = 39}}
    local function walk(z, group) w.block_at(99, 50, z).walkable[99 % 16][50 % 16] = group end
    walk(42, 7)
    check('a shaft not dug yet is not severed', #env.severed_levels(plan) == 0)
    walk(41, 7); walk(40, 9); walk(39, 9)
    local cut = env.severed_levels(plan)
    check('levels out of reach of the surface are named', #cut == 2 and cut[1] == 40, #cut)
end

-- The plan has to go back in time together with the map: after a crash DF reloads the
-- last autosave, and a plan file from the moment of the crash counts steps as done that
-- this map has never seen.
do
    local w, env = fresh()
    local function founded(world, folder, site)
        world.df.global.world.cur_savegame = {save_dir = folder}
        world.df.global.world.world_data = {active_site = {[0] =
            {id = site, global_min_x = 5, global_min_y = 6, name = 'Site'}}}
    end
    founded(w, 'region1', 40)
    env.antfarm_plan = nil
    anchored(w, env)
    env.antfarm_plan.step = 4
    env.skip_step()
    check('the plan is stored in the save', w.persistent['antfarm/plan'] ~= nil)
    local saved = stub.copy(w.persistent)
    env.skip_step()
    check('the file is ahead now', w.files[env.PLAN_FILE or 'antfarm_plan.json'].step == 6)

    w.persistent = saved
    local again = stub.load(w, BP)
    check('after a reload the save\'s own plan counts', again.plan_summary().step == 5,
          again.plan_summary() and again.plan_summary().step)

    founded(w, 'region1-copy', 40)
    again = stub.load(w, BP)
    check('a copied or renamed save keeps its plan', again.plan_summary() and again.plan_summary().step == 5)

    founded(w, 'region1', 41)
    again = stub.load(w, BP)
    check('a second fort in the same world does not inherit it', again.plan_summary() == nil)

    -- The dashboard asks while the save is still loading. That took the fort's name off
    -- the plan, and the map that came up threw it out as a stranger's, in the save too.
    founded(w, 'region1', 40)
    w.persistent = stub.copy(saved)
    env.antfarm_plan.step = 5
    w.files['antfarm_plan.json'] = stub.copy(env.antfarm_plan)
    again = stub.load(w, BP)
    again.antfarm_plan = nil
    local loaded, site = w.dfhack.isMapLoaded, w.df.global.world.world_data
    w.dfhack.isMapLoaded = function() return false end
    w.df.global.world.world_data = nil
    again.plan_summary(); again.progress()
    w.dfhack.isMapLoaded, w.df.global.world.world_data = loaded, site
    check('a question on the loading screen does no harm', again.plan_summary() and again.plan_summary().step == 5)
    check('nor in the save', w.persistent['antfarm/plan'].value ~= nil and again.antfarm_plan.anchor ~= nil)

    -- Another fort is loaded in the same session: its own plan is in its own save.
    again.antfarm_plan = {step = 9, anchor = {x = 1, y = 1}, fort = 'region7/3/1,1/Elsewhere', attempts = {}, warnings = {}}
    check('changing forts brings up that fort\'s own plan', again.plan_summary() and again.plan_summary().step == 5)
end

-- ---------------------------------------------------------------- --
-- What a finished step has lost since.                              --
-- ---------------------------------------------------------------- --
local CSV = [[
"#meta label(surface3) start(central stairs) message(Two lines
of it.) Cover vents"
cover_vents/surface_cover_vents
cover_stairs/surface_cover_stairs
""
#meta label(surface7) start(central stairs) build roof
#<
roof/surface_roof
#>2
cellar/surface_cellar
place/surface_place
""
#build label(surface_cover_vents) start(19; 19)
,Cw
#build label(surface_cover_stairs) start(19; 19)
#<
,Cw
#build label(surface_roof) hidden()
,Cf
#build label(surface_cellar) hidden()
,Cf
#place label(surface_place) hidden()
,f
]]
do
    local w, env = fresh()
    local s = env.build_sections(CSV)
    check('a meta blueprint leads to its building sections', #s['/surface3'] == 2
          and s['/surface3'][1].label == 'surface_cover_vents' and s['/surface3'][1].dz == 0)
    check('one that starts a level up is applied a level up',
          s['/surface7'][1].label == 'surface_roof' and s['/surface7'][1].dz == 1)
    check('and back down', s['/surface7'][2].dz == -1)
    check('stockpiles are never laid again', #s['/surface7'] == 2)
    check('a section on its own counts too', s['/surface_roof'][1].label == 'surface_roof')
end

do
    local w, env = fresh()
    local real_open = io.open
    env.io = setmetatable({open = function(name, mode)
        if name:find('dreamfort', 1, true) then
            return {read = function() return CSV end, close = function() end}
        end
        return real_open(name, mode)
    end}, {__index = io})
    w.df.building_type = {Stockpile = 1, Civzone = 2, Workshop = 3}
    local ext = {}
    for i = 0, 8 do ext[i] = 1 end
    local pile = {getType = function() return 1 end,
                  room = {x = 100, y = 50, width = 3, height = 3, extents = ext}}
    w.dfhack.buildings.findAtTile = function(p) if p.x == 101 or p.x == 102 then return pile end end
    w.set_tile(101, 50, 42, w.df.tiletype_material.SOIL, w.df.tiletype_shape.FLOOR)
    local missing, notes, ran = 0, '', {}
    w.dfhack.run_command_silent = function(cmd)
        local dry = cmd:find(' -d -v', 1, true)
        if not dry then ran[#ran + 1] = cmd end
        local here = cmd:find('surface_cover_stairs', 1, true)
        return (dry and here and notes or '') .. 'run successfully completed\n  Unsuitable tiles for building: 40\n  Buildings designated: '
            .. (here and missing or 0) .. '\n', 0
    end
    local plan = {step = 9, anchor = {x = 100, y = 50}, levels = {surface = 42}, attempts = {}, warnings = {}}
    check('a fort with nothing missing is left alone', env.touch_up(plan) == 0 and #ran == 0, #ran)
    missing = 2
    check('a wall that is gone is laid again', env.touch_up(plan) == 2 and #ran == 1
          and ran[1]:find('/surface_cover_stairs', 1, true) ~= nil, ran[1])
    check('steps still to come are not', not table.concat(ran):find('surface_roof', 1, true))
    env.touch_up(plan); env.touch_up(plan); env.touch_up(plan)
    check('what never stays up is given up', #ran == 3, #ran)
    missing = 0
    env.touch_up(plan)
    missing = 1
    env.touch_up(plan)
    check('a later loss starts afresh', #ran == 4, #ran)

    plan.touched, missing = nil, 0
    notes = 'tile not usable: (101, 50, 42)\nno room for Wall at (101, 50, 42)\n'
        .. 'tile not usable: (102, 50, 42)\nno room for Floor at (102, 50, 42)\n'
    env.touch_up(plan)
    check('a stockpile makes room for a wall', ext[1] == 0 and #ran == 5)
    check('but stays on a floor', ext[2] == 1)
end

-- Quickfort's count of tiles it could NOT use was taken for work done, so a step that
-- built nothing passed as built.
do
    local w, env = fresh()
    anchored(w, env)
    env.antfarm_plan.step, env.antfarm_plan.attempts = 1, {}
    w.command_output = setmetatable({}, {__index = function()
        return 'run successfully completed\n  Buildings designated: 0\n  Unsuitable tiles for building: 91\n' end})
    env.apply_step(1, false)
    check('a step with only unusable tiles is not done', env.antfarm_plan.step == 1, env.antfarm_plan.step)
end

-- Anchoring again elsewhere kept the old spot's bookkeeping: orders counted as placed.
do
    local w, env = fresh()
    anchored(w, env)
    env.antfarm_plan.orders_applied = {['5'] = true}
    env.antfarm_plan.touched = {surface_walls = 3}
    env.antfarm_plan.anchor = nil
    env.autostart(0)
    check('a new anchor starts the plan afresh', env.antfarm_plan.anchor ~= nil
          and not (env.antfarm_plan.orders_applied or {})['5'] and env.antfarm_plan.touched == nil)
end

-- A boulder in a sealed pocket, promised to a floor by DF: never suspended, never built.
do
    local w, env = fresh()
    w.df.job_type.ConstructBuilding = 5
    for x = 1, 9 do w.block_at(x, 1, 10).walkable[x][1] = (x < 8) and 4 or 6 end
    w.add_citizen(1, 1, 1, 10)
    local gone = {}
    w.dfhack.buildings = {deconstruct = function(b) gone[#gone + 1] = b.name end}
    local function planned(name, x, on_ground, kind)
        return {name = name, jobs = stub.vector{{job_type = kind or 5, items = stub.vector{
            {item = {pos = {x = x, y = 1, z = 10}, flags = {on_ground = on_ground}}}}}}}
    end
    local far = planned('floor', 9, true)
    w.df.global.world.buildings = {all = {planned('wall', 3, true), far, planned('door', 9, false),
        planned('workshop', 9, true, 6), {name = 'done', jobs = stub.vector{}}}}
    check('a building whose stone nobody can fetch is dropped', env.drop_unreachable() == 1 and gone[1] == 'floor', gone[1])
    check('and that stone is not chosen again', far.jobs[0].items[0].item.flags.forbid == true)
    check('one being carried, or a workshop at work, is left alone', #gone == 1, #gone)
end

-- 53 of 72 dwarves idle and 38 without a bed, behind one unfinished wall.
do
    local w, env = fresh()
    anchored(w, env)
    local plan = env.antfarm_plan
    for _, z in pairs(plan.levels) do
        if type(z) == 'number' then for x = 90, 104 do w.block_at(x, 96, z) end end
    end
    local pending = {surface = true}
    env.count_pending_builds = function(zs)
        for _, z in ipairs(zs) do if z == plan.levels.surface and pending.surface then return 1 end end
        return 0
    end
    env.count_pending_digs = function(_, scope) return pending[scope[1] .. '.dig'] and 3 or 0 end
    plan.step = 13                      -- /surface5, held by a wall on the surface
    check('another level is furnished meanwhile', env.step_ahead(plan) == 16, env.step_ahead(plan))
    pending['suites.dig'] = true
    check('one that is dug', env.step_ahead(plan) == 17, env.step_ahead(plan))
    w.command_output = setmetatable({}, {__index = function()
        return 'run successfully completed\n  Buildings designated: 80\n' end})
    check('it is applied without moving the plan', env.apply_step(17, false, true) and plan.step == 13, plan.step)
    check('and not twice; the services were next', env.step_ahead(plan) == 18, env.step_ahead(plan))
    check('naming a temple needs no idle hands, but its rooms first', env.step_ahead(plan, true) == nil)
    plan.ahead['19'] = true
    check('and then goes first', env.step_ahead(plan, true) == 23, env.step_ahead(plan, true))
    plan.ahead['19'] = nil
    plan.step = 16
    pending['suites.dig'] = nil
    env.apply_step(16, false)
    check('the plan later steps over what is done', plan.step == 18, plan.step)
    pending.surface = true
    plan.step, plan.ahead = 13, {}
    env.count_pending_digs = function() return 3 end
    check('with nothing else ready it waits', env.step_ahead(plan) == nil or env.step_ahead(plan) > 17, env.step_ahead(plan))
end

-- Under a brook DF dropped the tiles that joined two halves of the farming level.
do
    local w, env = fresh()
    local M, S, D = w.df.tiletype_material, w.df.tiletype_shape, w.df.tile_dig_designation
    for x = 55, 145 do for y = 45, 60 do for z = 39, 42 do
        w.set_tile(x, y, z, M.SOIL, z == 42 and S.FLOOR or S.WALL)
    end end end
    local function dig(x, y) return w.block_at(x, y, 40).designation[x % 16][y % 16] end
    local ran = 0
    w.dfhack.run_command_silent = function(cmd)
        ran = ran + 1
        for x = 98, 102 do dig(x, 50).dig = D.Default end
        return 'run successfully completed\n  Tiles designated for digging: 5\n', 0
    end
    local plan = {anchor = {x = 100, y = 50}, levels = {surface = 42, farming = 40}, step = 7, attempts = {}, warnings = {}}
    dig(98, 50).dig = D.Default
    w.set_tile(99, 50, 41, M.RIVER, S.FLOOR, {flow = 7})         -- overhead: damp, not wet
    w.set_tile(103, 50, 40, M.POOL, S.FLOOR, {flow = 7})         -- beside the last tile
    check('tiles DF dropped are to be dug again', env.redesignate(plan, {'farming'}) == 3, env.redesignate(plan, {'farming'}))
    check('also under a river bed', dig(99, 50).dig == D.Default)
    check('but not where water would come in', dig(102, 50).dig == D.No)
    check('with nothing missing nothing changes', env.redesignate(plan, {'farming'}) == 0)
    plan.redug.farming = 1000
    dig(100, 50).dig = D.No
    check('a level given up stays given up', env.redesignate(plan, {'farming'}) == 0)
end

-- Eight hauling routes, ten minecarts, and nobody to put one on the other.
do
    local w, env = fresh()
    local function route(stops, carts) return {stops = stub.vector(stops), vehicle_ids = stub.vector(carts)} end
    local routes = {route({{}}, {}), route({{}}, {}), route({}, {})}
    w.df.global.ui.hauling = {routes = routes}
    w.df.global.world.vehicles = {all = {{route_id = 4}}}
    local ran = 0
    w.dfhack.run_command_silent = function(cmd)
        if cmd:find('^assign%-minecarts all') then
            ran = ran + 1
            for _, r in ipairs(routes) do if #r.stops > 0 and #r.vehicle_ids == 0 then r.vehicle_ids:push(1); break end end
        end
        return '', 0
    end
    check('without a free minecart nothing is tried', env.assign_minecarts() == 0 and ran == 0)
    w.df.global.world.vehicles.all[2] = {route_id = -1}
    check('a free minecart goes to a route that has none', env.assign_minecarts() == 1 and ran == 1)
    env.assign_minecarts()
    check('and when all have one, or no stop yet, nothing happens', env.assign_minecarts() == 0 and ran == 2)
end

print(('\n%d passed, %d failed'):format(pass, fail))
os.exit(fail == 0 and 0 or 1)
