-- Tests for antfarm_ui.lua, the modal/popup watchdog.
--
-- Run: lua tests/test_antfarm_ui.lua   (from the repository root)

local stub = dofile('tests/df_stub.lua')
local UI = 'game/hack/scripts/antfarm_ui.lua'

local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then
        pass = pass + 1
    else
        fail = fail + 1
        print(('  FAIL  %s%s'):format(name, detail and ('  -- ' .. tostring(detail)) or ''))
        return
    end
    print('  ok    ' .. name)
end
local function has(list, want)
    for _, v in ipairs(list) do if v == want then return true end end
    return false
end
local function count(list, want)
    local n = 0
    for _, v in ipairs(list) do if v == want then n = n + 1 end end
    return n
end

-- Fresh world + freshly loaded module for each test: the script keeps state in
-- a global that persists across reloads inside DF, which is exactly what we do
-- NOT want leaking between cases.
local function fresh()
    local w = stub.new()
    local env = stub.load(w, UI)
    return w, env
end

-- Drive `tick()` for a simulated duration, advancing the clock in poll-sized
-- steps so the grace periods and RETRY_MS backoff behave as they do in game.
local function run(env, w, ms, step)
    step = step or 200
    local results = {}
    for _ = 1, math.max(1, math.floor(ms / step)) do
        w.advance(step)
        table.insert(results, env.tick())
    end
    return results
end

print('antfarm_ui')

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    w.add_popup('You have discovered an expansive cavern!')
    local results = run(env, w, 3000)

    local reported
    for _, r in ipairs(results) do
        for _, t in ipairs(r.popups or {}) do reported = t end
    end
    check('cavern popup is dismissed', env.popup_count() == 0,
          ('%d popup(s) left'):format(env.popup_count()))
    check('dismissal uses CLOSE_MEGA_ANNOUNCEMENT',
          has(w.keys_pressed(), 'CLOSE_MEGA_ANNOUNCEMENT'),
          table.concat(w.keys_pressed(), ','))
    check('popup text is reported before it is cleared',
          reported == 'You have discovered an expansive cavern!', tostring(reported))
end

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    w.add_popup('one')
    w.add_popup('two')
    w.add_popup('three')
    run(env, w, 6000)
    check('a queue of popups is drained completely', env.popup_count() == 0,
          ('%d left'):format(env.popup_count()))
end

-- ---------------------------------------------------------------- --
do
    -- The failure df-ai would hang on: the key does nothing.
    local w, env = fresh()
    w.on_key = function() end          -- swallow every keystroke
    w.add_popup('unkillable')
    run(env, w, 8000)
    check('a popup the key cannot clear is force-cleared, not looped on',
          env.popup_count() == 0, ('%d left'):format(env.popup_count()))
    check('the force-clear is recorded as a failure',
          env.report().failures >= 1, tostring(env.report().failures))
end

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    env.set_screens_enabled(true)
    w.push{vtype = 'viewscreen_topicmeetingst'}
    run(env, w, 6000)
    check('the liaison meeting screen is closed', w.top().vtype == 'viewscreen_dwarfmodest',
          w.top().vtype)
    check('it is closed with OPTION1, as df-ai does', has(w.keys_pressed(), 'OPTION1'),
          table.concat(w.keys_pressed(), ','))
end

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    env.set_screens_enabled(true)
    w.push{vtype = 'viewscreen_requestagreementst'}
    run(env, w, 6000)
    check('a caravan agreement screen is closed',
          w.top().vtype == 'viewscreen_dwarfmodest', w.top().vtype)
end

-- ---------------------------------------------------------------- --
do
    -- Where df-ai stops: an unrecognised screen. It logs and leaves the fort
    -- frozen; we close it after a longer grace.
    local w, env = fresh()
    env.set_screens_enabled(true)
    w.push{vtype = 'viewscreen_unitst'}
    run(env, w, 5000)
    check('an unknown screen is left alone during its grace period',
          w.top().vtype == 'viewscreen_unitst', w.top().vtype)
    run(env, w, 20000)
    check('an unknown screen is eventually dismissed anyway',
          w.top().vtype == 'viewscreen_dwarfmodest', w.top().vtype)
end

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    env.set_screens_enabled(true)
    w.push{vtype = 'viewscreen_titlest'}
    run(env, w, 60000)
    check('the title screen is never touched', w.top().vtype == 'viewscreen_titlest',
          w.top().vtype)
    check('no keys were sent to it', #w.keys == 0, table.concat(w.keys_pressed(), ','))
end

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    env.set_screens_enabled(true)
    w.push{vtype = 'viewscreen_setupdwarfgamest'}
    run(env, w, 60000)
    check('the embark screen is never touched',
          w.top().vtype == 'viewscreen_setupdwarfgamest', w.top().vtype)
end

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    -- Dismissal disabled: this is the bridge idle / human playing case.
    w.push{vtype = 'viewscreen_topicmeetingst'}
    run(env, w, 30000)
    check('screens are left alone while no client is driving',
          w.top().vtype == 'viewscreen_topicmeetingst', w.top().vtype)
end

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    env.set_screens_enabled(true)
    w.on_key = function() end          -- keys do nothing...
    w.dfhack.screen.dismiss = function() end   -- ...and neither does dismiss
    w.push{vtype = 'viewscreen_textviewerst'}
    local before = #w.keys
    run(env, w, 30000)
    local after_giveup = #w.keys
    run(env, w, 30000)
    check('a screen that will not close is given up on, not hammered forever',
          #w.keys == after_giveup, ('%d -> %d keys'):format(after_giveup, #w.keys))
    check('giving up is recorded', env.report().failures >= 1)
    check('it tried a bounded number of times', after_giveup - before <= 7,
          tostring(after_giveup - before))
end

-- ---------------------------------------------------------------- --
do
    -- Pause classification by announcement TYPE, replacing text keywords.
    local w, env = fresh()
    w.add_announcement('MEGABEAST_ARRIVAL', 'A dragon has come!', {pauses = true})
    w.df.global.pause_state = true
    local cause = env.pause_cause()
    check('the pausing announcement is identified by type',
          cause and cause.type == 'MEGABEAST_ARRIVAL', cause and cause.type or 'nil')
    local kind = env.classify_pause(cause)
    check('a megabeast is classified as danger', kind == 'danger', kind)
end

do
    local w, env = fresh()
    w.add_announcement('MIGRANT_ARRIVAL', 'Some migrants have arrived.', {pauses = true})
    w.df.global.pause_state = true
    local kind = env.classify_pause(env.pause_cause())
    check('migrants are classified as notable, not danger', kind == 'notable', kind)
end

do
    local w, env = fresh()
    w.add_announcement('AMBUSH_SNATCHER', 'A snatcher!', {pauses = true})
    w.df.global.pause_state = true
    local kind = env.classify_pause(env.pause_cause())
    check('any AMBUSH_* type is danger', kind == 'danger', kind)
end

-- ---------------------------------------------------------------- --
do
    -- B-05: the old keyword check kept the fort paused forever once a siege
    -- announcement became the newest one and stopped changing.
    local w, env = fresh()
    w.add_announcement('MEGABEAST_ARRIVAL', 'A dragon has come!', {pauses = true})
    w.df.global.pause_state = true
    run(env, w, 20000)
    check('the game is unpaused again after a danger hold',
          w.df.global.pause_state == false, 'still paused')
end

do
    local w, env = fresh()
    w.add_announcement('SEASON_SPRING', 'Spring has arrived.', {pauses = true})
    w.df.global.pause_state = true
    run(env, w, 4000)
    check('a routine pause is cleared quickly', w.df.global.pause_state == false,
          'still paused')
end

-- ---------------------------------------------------------------- --
do
    -- Paused with a popup up: the popup must go first, then the pause.
    local w, env = fresh()
    w.df.global.pause_state = true
    w.add_popup('You have struck adamantine!')
    run(env, w, 20000)
    check('a popup blocking a pause is cleared', env.popup_count() == 0)
    check('and the game then unpauses', w.df.global.pause_state == false)
end

-- ---------------------------------------------------------------- --
do
    -- The df-ai backstop: stuck with no identifiable cause at all.
    local w, env = fresh()
    w.df.global.pause_state = true
    w.on_key = function() end          -- D_PAUSE does nothing
    run(env, w, 25000)
    check('a pause with no cause is force-cleared by the watchdog',
          w.df.global.pause_state == false, 'still paused')
end

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    w.units[42] = {id = 42, pos = {x = 1, y = 2, z = 3}}
    env.set_camera_unit(42)
    w.df.global.ui.follow_unit = -1     -- an announcement dropped the lock
    w.df.global.pause_state = true
    run(env, w, 6000)
    check('the camera lock is restored after an unpause',
          w.df.global.ui.follow_unit == 42, tostring(w.df.global.ui.follow_unit))
end

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    check('is_dwarfmode is true on a clean map', env.is_dwarfmode() == true)
    w.add_popup('blocked')
    check('is_dwarfmode is false while a popup is queued', env.is_dwarfmode() == false)
    w.df.global.world.status.popups:resize(0)
    w.df.global.ui.main.mode = w.df.ui_sidebar_mode.Build
    check('is_dwarfmode is false in a sidebar mode', env.is_dwarfmode() == false)
    w.df.global.ui.main.mode = 0
    w.push{vtype = 'viewscreen_unitst'}
    check('is_dwarfmode is false under another viewscreen', env.is_dwarfmode() == false)
end

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    w.df.global.world.status.flags.combat = true
    w.df.global.world.status.flags.hunting = true
    run(env, w, 400)
    check('the combat/hunting report indicators are cleared',
          w.df.global.world.status.flags.combat == false
          and w.df.global.world.status.flags.hunting == false)
end

-- ---------------------------------------------------------------- --
do
    -- Petitions: accept residency, reject what we cannot build.
    local w, env = fresh()
    env.set_screens_enabled(true)
    w.df.global.ui.petitions:push(1)
    local petitions = {
        vtype = 'viewscreen_petitionsst',
        can_manage = 1,
        cursor = 0,
        list = stub.vector{
            {details = stub.vector{{type = w.df.agreement_details_type.Residency}}},
        },
    }
    w.on_key = function(scr, key)
        if key == 'D_PETITIONS' then w.push(petitions) end
        if key == 'OPTION1' or key == 'OPTION2' then
            petitions.list:resize(0)
            w.df.global.ui.petitions:resize(0)
        end
        if key == 'LEAVESCREEN' and w.top().vtype == 'viewscreen_petitionsst' then w.pop() end
    end
    run(env, w, 6000)
    check('a residency petition is accepted', has(w.keys_pressed(), 'OPTION1'),
          table.concat(w.keys_pressed(), ','))
    check('the petitions screen is closed again',
          w.top().vtype == 'viewscreen_dwarfmodest', w.top().vtype)
    check('the answer is counted', env.report().petitions_answered >= 1)
end

do
    local w, env = fresh()
    env.set_screens_enabled(true)
    w.df.global.ui.petitions:push(1)
    local petitions = {
        vtype = 'viewscreen_petitionsst',
        can_manage = 1, cursor = 0,
        list = stub.vector{
            {details = stub.vector{{type = w.df.agreement_details_type.Parley}}},
        },
    }
    w.on_key = function(scr, key)
        if key == 'D_PETITIONS' then w.push(petitions) end
        if key == 'OPTION1' or key == 'OPTION2' then
            petitions.list:resize(0); w.df.global.ui.petitions:resize(0)
        end
        if key == 'LEAVESCREEN' and w.top().vtype == 'viewscreen_petitionsst' then w.pop() end
    end
    run(env, w, 6000)
    check('a petition we cannot honour is rejected rather than left to lapse',
          has(w.keys_pressed(), 'OPTION2'), table.concat(w.keys_pressed(), ','))
end

do
    -- A driver that goes wrong must not wedge the watchdog.
    local w, env = fresh()
    env.set_screens_enabled(true)
    w.df.global.ui.petitions:push(1)
    w.on_key = function() end   -- D_PETITIONS never opens the screen
    run(env, w, 30000)
    check('a driver that never gets its screen gives up',
          env.report().driver == '', env.report().driver)
    check('and the failure is recorded', env.report().failures >= 1)
    -- The watchdog must still work afterwards.
    w.on_key = nil
    w.add_popup('later popup')
    run(env, w, 4000)
    check('the watchdog still works after a driver failure', env.popup_count() == 0)
end

-- ---------------------------------------------------------------- --
do
    local w, env = fresh()
    w.map_loaded = false
    local ok = pcall(function() run(env, w, 2000) end)
    check('tick survives with no map loaded', ok)
end

-- ---------------------------------------------------------------- --
-- keys are asynchronous in the real game                            --
-- ---------------------------------------------------------------- --
-- DF feeds a simulated key on a later frame, so "did that work?" cannot be
-- answered in the same call. Live testing caught the watchdog dismissing a
-- screen correctly but recording it as a failure to dismiss; these pin it.

local function run_async(env, w, ms, step)
    step = step or 200
    for _ = 1, math.max(1, math.floor(ms / step)) do
        w.advance(step)
        env.tick()
        w.flush_keys()      -- DF processes the queued key after our tick
    end
end

do
    local w, env = fresh()
    w.async_keys = true
    env.set_screens_enabled(true)
    w.push{vtype = 'viewscreen_topicmeetingst'}
    run_async(env, w, 8000)
    check('a known screen still closes when keys land a frame late',
          w.top().vtype == 'viewscreen_dwarfmodest', w.top().vtype)
    check('and the dismissal is counted, not lost',
          env.report().screens_dismissed == 1,
          tostring(env.report().screens_dismissed))
end

do
    local w, env = fresh()
    w.async_keys = true
    w.add_popup('You have discovered an expansive cavern!')
    run_async(env, w, 4000)
    check('a popup still clears with late keys', env.popup_count() == 0)
    check('the popup is counted as dismissed, not force-cleared',
          env.report().popups_dismissed == 1 and env.report().failures == 0,
          ('dismissed=%s failures=%s'):format(env.report().popups_dismissed,
                                              env.report().failures))
end



-- ---------------------------------------------------------------- --
-- The depot: request the broker, bring goods, trade. Key order as mapped on a
-- live fort, against the real antfarm_trade module.
local function trade_world(opts)
    opts = opts or {}
    local w, env = fresh()
    local df = w.df
    df.global.ui.main.mode = df.ui_sidebar_mode.Default
    df.global.cursor = {x = 0, y = 0, z = 0}
    df.global.world.selected_building = nil
    df.item_type = {BAR = 0, SMALLGEM = 1, FIGURINE = 35, AMULET = 36, SCEPTER = 37, CROWN = 39,
                    RING = 40, EARRING = 41, BRACELET = 42, GEM = 43, GOBLET = 12, TOTEM = 58,
                    INSTRUMENT = 13, TOY = 14, ROUGH = 3, WEAPON = 80, ANVIL = 81}
    for k, v in pairs(df.item_type) do if type(k) == 'string' then df.item_type[v] = k end end
    df.building_type = {TradeDepot = 2, Civzone = 3, Workshop = 4}
    df.tiletype_shape = df.tiletype_shape
    df.job_type.TradeAtDepot = 60
    df.caravan_state = {T_trade_state = {[1] = 'Approaching', [2] = 'AtDepot'}}
    df.global.cur_year, df.global.cur_season = 25, 2

    local depot = {id = 30, centerx = 10, centery = 11, z = 5, jobs = stub.vector{}}
    function depot:getType() return df.building_type.TradeDepot end
    df.global.world.buildings = {all = {depot}}
    df.global.ui.caravans = stub.vector{{entity = 7, trade_state = opts.approaching and 1 or 2}}
    df.global.world.raws = {inorganics = stub.vector{}}
    df.global.world.items = {all = stub.vector{}, other = {WEAPON = stub.vector{}, ANVIL = stub.vector{},
                                                           ROUGH = stub.vector{}, BAR = stub.vector{}}}
    w.dfhack.items = {getValue = function(it) return it.value or 10 end}
    w.dfhack.matinfo = {decode = function() return {material = {flags = {}}} end}
    w.scripts = {antfarm_ui = env, antfarm_metals = {report = function() return {missing = {}} end}}
    local trade = stub.load(w, 'game/hack/scripts/antfarm_trade.lua')
    w.scripts.antfarm_trade = trade

    local function it(type_name, value, sub)
        local x = {flags = {trader = sub == 'trader-pick'}, value = value,
                   subtype = sub and {id = 'ITEM_WEAPON_PICK'} or nil}
        function x:getType() return df.item_type[type_name] end
        function x:getMaterial() return 0 end
        function x:getMaterialIndex() return 0 end
        return x
    end
    local pick = it('WEAPON', 100, 'trader-pick')
    local figurine = it('FIGURINE', 1000)
    local sellable = opts.no_goods and {} or {{item = figurine, status = 0, value = 1000}}
    local assign = {vtype = 'viewscreen_layer_assigntradest', info = stub.vector(sellable)}
    local goods = {vtype = 'viewscreen_tradegoodsst', trader_items = stub.vector{pick},
                   broker_items = stub.vector(opts.no_goods and {} or {figurine}),
                   trader_selected = {}, broker_selected = {}}
    local state = {assign = assign, goods = goods, pick = pick, figurine = figurine}

    w.on_key = function(_, key)
        local top = w.top()
        local mode = df.global.ui.main
        if top == assign or top == goods then
            if key == 'LEAVESCREEN' then w.pop() end
            if key == 'TRADE_TRADE' and top == goods and not opts.refuse then
                state.traded_selection = goods.trader_selected[0]
                pick.flags.trader = false
            end
            return
        end
        if top.vtype ~= 'viewscreen_dwarfmodest' then return end
        if mode.mode == df.ui_sidebar_mode.Default then
            if key == 'D_BUILDJOB' then mode.mode = df.ui_sidebar_mode.QueryBuilding end
            if key == 'LEAVESCREEN' then state.abandon_menu = true end
            return
        end
        if key == 'CURSOR_DOWN' and df.global.cursor.x == 10 then
            df.global.world.selected_building = depot
        end
        if key == 'BUILDJOB_DEPOT_REQUEST_TRADER' then
            depot.jobs:push({job_type = df.job_type.TradeAtDepot})
        end
        if key == 'BUILDJOB_DEPOT_BRING' then w.push(assign) end
        if key == 'BUILDJOB_DEPOT_TRADE' and not opts.broker_away then w.push(goods) end
        if key == 'LEAVESCREEN' then mode.mode = df.ui_sidebar_mode.Default end
    end
    return w, env, trade, state, depot
end

do
    local w, env, trade, state, depot = trade_world()
    env.set_screens_enabled(true)
    local ok = env.request_trade()
    run(env, w, 30000)
    local keys = table.concat(w.keys_pressed(), ',')
    check('trade: the driver starts while a client drives the fort', ok)
    check('trade: the keys are exactly the mapped sequence',
          keys == 'D_BUILDJOB,CURSOR_UP,CURSOR_DOWN,BUILDJOB_DEPOT_REQUEST_TRADER,'
               .. 'BUILDJOB_DEPOT_BRING,LEAVESCREEN,BUILDJOB_DEPOT_TRADE,TRADE_TRADE,'
               .. 'LEAVESCREEN,LEAVESCREEN', keys)
    check('trade: the broker has a job', #depot.jobs == 1)
    check('trade: exports marked as pending', state.assign.info[0].status == 1)
    check('trade: the pick is selected', state.traded_selection == 1)
    check('trade: the figurine pays for it', state.goods.broker_selected[0] == 1)
    check('trade: the pick is now the fort\'s', state.pick.flags.trader == false)
    check('trade: back on the map, not the query menu',
          w.df.global.ui.main.mode == w.df.ui_sidebar_mode.Default and w.top().vtype == 'viewscreen_dwarfmodest')
    check('trade: never opened the abandon menu', not state.abandon_menu)
    check('trade: counted', env.report().trades == 1)
    local v = trade.visit(trade.caravan_at_depot())
    check('trade: the visit is done', v.traded and v.brought)
end

do
    local w, env, trade, state = trade_world({refuse = true})
    env.set_screens_enabled(true)
    env.request_trade()
    run(env, w, 30000)
    check('trade: a refused offer is not recorded as a trade',
          not trade.visit(trade.caravan_at_depot()).traded and env.report().trades == 0)
    check('trade: and still leaves the screen', w.top().vtype == 'viewscreen_dwarfmodest')
    check('trade: and still leaves the query menu', w.df.global.ui.main.mode == w.df.ui_sidebar_mode.Default)
    check('trade: it says so', trade.report().notes[1]:find('did not accept', 1, true), trade.report().notes[1])
end

do
    -- Broker still walking over: the trade screen will not open. Leave cleanly.
    local w, env, trade = trade_world({broker_away = true})
    env.set_screens_enabled(true)
    env.request_trade()
    run(env, w, 30000)
    local keys = w.keys_pressed()
    check('trade: broker away, nothing is traded', not has(keys, 'TRADE_TRADE'))
    check('trade: broker away, back on the map',
          w.df.global.ui.main.mode == w.df.ui_sidebar_mode.Default)
    check('trade: broker away, tried again next time', not trade.visit(trade.caravan_at_depot()).traded)
end

do
    -- A first pass with nothing to send must not close the door on goods finished
    -- during the visit. Live, this left 20 figurines at home for a whole caravan.
    local w, env, trade, state = trade_world({no_goods = true})
    env.set_screens_enabled(true)
    env.request_trade()
    run(env, w, 30000)
    check('trade: nothing to send is not "brought"', not trade.visit(trade.caravan_at_depot()).brought)
    local line = {item = state.figurine, status = 0, value = 1000}
    state.assign.info:push(line)
    w.advance(120000)
    env.request_trade()
    run(env, w, 30000)
    check('trade: goods finished later still go', line.status == 1, line.status)
end

do
    local w, env = trade_world()
    local ok, why = env.request_trade()
    check('trade: nobody driving the fort, so the UI is left alone', not ok and why:find('no client', 1, true), why)
    run(env, w, 2000)
    check('trade: no keys sent', #w.keys_pressed() == 0)
    local ok2 = env.request_trade(true)
    check('trade: a typed command is permission', ok2)
end

-- ---------------------------------------------------------------- --
-- A sidebar menu left open stops the game clock.
local function stray_world()
    local w, env = fresh()
    w.df.global.ui.main.mode = w.df.ui_sidebar_mode.QueryBuilding
    w.on_key = function(_, key)
        if key == 'LEAVESCREEN' then w.df.global.ui.main.mode = w.df.ui_sidebar_mode.Default end
    end
    return w, env
end

do
    local w, env = stray_world()
    run(env, w, 20000)
    check('stray menu: a human\'s open menu is left alone', #w.keys_pressed() == 0)
end

do
    local w, env = stray_world()
    env.set_screens_enabled(true)
    run(env, w, 2000)
    check('stray menu: a moment in a menu is not stray', #w.keys_pressed() == 0)
    run(env, w, 6000)
    check('stray menu: closed while a client drives the fort', count(w.keys_pressed(), 'LEAVESCREEN') == 1)
    run(env, w, 6000)
    check('stray menu: never a second key on the map itself', count(w.keys_pressed(), 'LEAVESCREEN') == 1)
end

do
    local w, env = stray_world()
    env.arm_stray_cleanup()
    run(env, w, 800)
    check('stray menu: our own blueprint\'s leftover closes at once, client or not',
          count(w.keys_pressed(), 'LEAVESCREEN') == 1)
    check('stray menu: back on the map', w.df.global.ui.main.mode == w.df.ui_sidebar_mode.Default)
end

do
    -- Queued keys: one per pass, so nothing lands after the mode is already Default.
    local w, env = stray_world()
    w.async_keys = true
    env.arm_stray_cleanup()
    w.advance(200); env.tick()
    w.advance(100); env.tick()
    check('stray menu: never stacks keys in the queue', count(w.keys_pressed(), 'LEAVESCREEN') == 1,
          count(w.keys_pressed(), 'LEAVESCREEN'))
end

-- ---------------------------------------------------------------- --
-- warn-starving's dialog stops the clock until someone answers it.
do
    local w, env = fresh()
    env.set_screens_enabled(true)
    local dlg = {vtype = 'dfhack_lua', focus = 'dfhack/lua/warn-starving'}
    w.push(dlg)
    w.on_key = function(_, key) if key == 'LEAVESCREEN' then w.pop() end end
    run(env, w, 2000)
    check('warn-starving: answered while a client drives the fort', w.top() ~= dlg)
    check('warn-starving: once', count(w.keys_pressed(), 'LEAVESCREEN') == 1, count(w.keys_pressed(), 'LEAVESCREEN'))
end

do
    local w, env = fresh()
    local dlg = {vtype = 'dfhack_lua', focus = 'dfhack/lua/warn-starving'}
    w.push(dlg)
    run(env, w, 2000)
    check('warn-starving: a human playing still gets to read it', w.top() == dlg and #w.keys_pressed() == 0)
end

-- ---------------------------------------------------------------- --
-- The liaison meeting: spoken lines, topic steps, then the requests screen.
do
    local w, env = fresh()
    env.set_screens_enabled(true)
    local meeting = {vtype = 'viewscreen_meetingst', parent = w.top()}
    w.push(meeting)
    local spoken = {vtype = 'viewscreen_textviewerst'}
    w.push(spoken)
    w.on_key = function(_, key) if key == 'SELECT' then w.pop() end end
    run(env, w, 8000)
    check('liaison: spoken lines close with Enter', has(w.keys_pressed(), 'SELECT'))
    check('liaison: not Escape, which can end the meeting',
          not has(w.keys_pressed(), 'LEAVESCREEN'))
end

do
    -- The topic screen never changes type; its text does. Six steps must not trip
    -- a ladder that ends in LEAVESCREEN.
    local w, env = fresh()
    env.set_screens_enabled(true)
    local n = 0
    local topic = {vtype = 'viewscreen_topicmeetingst', text = stub.vector{{value = 'one'}}}
    w.push(topic)
    w.on_key = function(_, key)
        if key == 'OPTION1' then
            n = n + 1
            topic.text = stub.vector{{value = 'step ' .. n}}
            if n >= 6 then w.pop() end
        end
    end
    run(env, w, 40000)
    check('liaison: every topic step advances with "a"', n >= 6, n)
    check('liaison: never escaped out of a topic',
          not has(w.keys_pressed(), 'LEAVESCREEN'))
    check('liaison: the topics are finished', w.top().vtype == 'viewscreen_dwarfmodest', w.top().vtype)
end

do
    -- What the fort asks for next year goes in before the screen closes.
    local w, env = fresh()
    env.set_screens_enabled(true)
    local filled
    w.scripts = {antfarm_trade = {fill_import_requests = function(m)
        filled = m
        return {'IRON'}
    end}}
    local meeting = {id = 'the meeting'}
    w.push({vtype = 'viewscreen_topicmeeting_takerequestsst', meeting = meeting})
    run(env, w, 8000)
    check('liaison: import requests are filled', filled == meeting)
    check('liaison: and the screen closed afterwards', w.top().vtype == 'viewscreen_dwarfmodest', w.top().vtype)
end

-- ---------------------------------------------------------------- --
-- Military screen: create a squad, as mapped on a live fort.
-- squads.list holds nil for a leader position with no squad yet, so it is a
-- fixed-length table with holes rather than a stub vector.
local function military_world(slots, opts)
    opts = opts or {}
    local w, env = fresh()
    local entity = {squads = stub.vector{}}
    w.df.global.ui.group_id = 1
    w.df.historical_entity = {find = function(id) return id == 1 and entity or nil end}
    local list_items = {}
    local assignments = {}
    for i, s in ipairs(slots) do
        list_items[i - 1] = s.squad
        assignments[i - 1] = {histfig = s.leader and 42 or -1}
    end
    local n = #slots
    local function fixed(t) return setmetatable({}, {__len = function() return n end,
                                                     __index = function(_, i) return t[i] end}) end
    local list_obj = {cursor = 0}
    local view = {vtype = 'viewscreen_layer_militaryst', page = 0, in_create_squad = false,
                  squads = {list = fixed(list_items), leader_assignments = fixed(assignments)},
                  layer_objects = stub.vector{list_obj}}
    w.on_key = function(scr, key)
        if key == 'D_MILITARY' and w.top().vtype == 'viewscreen_dwarfmodest' then w.push(view) end
        if w.top() ~= view then return end
        if key == 'STANDARDSCROLL_DOWN' then list_obj.cursor = math.min(n - 1, list_obj.cursor + 1) end
        if key == 'STANDARDSCROLL_UP' then list_obj.cursor = math.max(0, list_obj.cursor - 1) end
        if key == 'D_MILITARY_CREATE_SQUAD' and list_items[list_obj.cursor] == nil then
            view.in_create_squad = true
        end
        if key == 'SELECT' and view.in_create_squad then
            view.in_create_squad = false
            if not opts.select_fails then
                local sq = {id = 35}
                list_items[list_obj.cursor] = sq
                entity.squads:push(35)
            end
        end
        if key == 'LEAVESCREEN' then
            if view.in_create_squad then view.in_create_squad = false else w.pop() end
        end
    end
    return w, env, entity, list_obj
end

do
    -- Slot 0 already has a squad; slot 1's leader has none. Move down, create, leave.
    local w, env, entity = military_world({{leader = true, squad = {id = 1}}, {leader = true}})
    env.set_screens_enabled(true)
    local ok = env.request_squad()
    run(env, w, 4000)
    local keys = table.concat(w.keys_pressed(), ',')
    check('military: the driver starts while a client drives the fort', ok)
    check('military: it moves to the empty slot, creates and confirms',
          keys == 'D_MILITARY,STANDARDSCROLL_DOWN,D_MILITARY_CREATE_SQUAD,SELECT,LEAVESCREEN', keys)
    check('military: a squad now exists', #entity.squads == 1)
    check('military: back on the fort map', w.top().vtype == 'viewscreen_dwarfmodest', w.top().vtype)
    check('military: counted in the report', env.report().squads_created == 1)
end

do
    -- DF queues keys and applies them a frame later; the driver must wait for
    -- state, not assume it.
    local w, env, entity = military_world({{leader = true}})
    w.async_keys = true
    env.set_screens_enabled(true)
    env.request_squad()
    for _ = 1, 40 do w.advance(200); env.tick(); w.flush_keys() end
    check('military: works with keys applied on a later frame', #entity.squads == 1)
    check('military (async): back on the fort map', w.top().vtype == 'viewscreen_dwarfmodest', w.top().vtype)
end

do
    local w, env = military_world({{leader = true}})
    local ok, why = env.request_squad()
    run(env, w, 2000)
    check('military: never drives the UI without a client', not ok and #w.keys_pressed() == 0, why)
    local ok2 = env.request_squad(true)
    run(env, w, 4000)
    check('military: an operator command is permission for one run', ok2 and has(w.keys_pressed(), 'SELECT'))
    check('military: and it does not leave screen dismissal switched on', env.report().screens_enabled == false)
end

do
    -- No leader without a squad: open, look, leave -- never press create.
    local w, env, entity = military_world({{leader = true, squad = {id = 1}}, {leader = false}})
    env.set_screens_enabled(true)
    env.request_squad()
    run(env, w, 4000)
    check('military: no creatable slot means no create key', not has(w.keys_pressed(), 'D_MILITARY_CREATE_SQUAD'),
          table.concat(w.keys_pressed(), ','))
    check('military: and the screen is closed again', w.top().vtype == 'viewscreen_dwarfmodest')
end

do
    -- SELECT that creates nothing: report it, back out, do not loop.
    local w, env, entity = military_world({{leader = true}}, {select_fails = true})
    env.set_screens_enabled(true)
    env.request_squad()
    run(env, w, 8000)  -- the driver waits ~20 polls for a squad before giving up
    check('military: a failed confirm creates nothing and returns to the map',
          #entity.squads == 0 and w.top().vtype == 'viewscreen_dwarfmodest', w.top().vtype)
    check('military: and it pressed SELECT only once', count(w.keys_pressed(), 'SELECT') == 1)
end

-- The liaison's words were logged as "<char: 0x7fff...>".
do
    local w = stub.new()
    local env = stub.load(w, 'game/hack/scripts/antfarm_ui.lua')
    local function ref(text, i)
        return {value = text:byte(i + 1) or 0, _displace = function(_, n) return ref(text, i + n) end}
    end
    check('a char pointer is read as text', env.c_string(ref('We need more iron.', 0)) == 'We need more iron.')
    check('a plain string stays one', env.c_string('hello') == 'hello')
end

print(('\n%d passed, %d failed'):format(pass, fail))
os.exit(fail == 0 and 0 or 1)
