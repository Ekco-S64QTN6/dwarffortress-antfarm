-- antfarm_lever.lua
-- The gates: connect each named lever to the gate of the same name, close them when
-- an army or a great beast is in sight, and open them again when it is gone.
--
-- A lever is a toggle. Pulling "on danger" without looking at the gate reopened it on
-- the second alarm of the same siege, and nothing ever opened it afterwards, so every
-- decision here is made from what the linked gate is doing.
--
-- Whoever is outside when the gates close stays outside. Dreamfort brings a burrow
-- "Inside" and an alert "Siege" for that and leaves the area to the player; here it is
-- everything below ground and the levers, and the alert is on while the danger is.
--
-- Runs by itself (tick), is called by the Antfarm client when the fort pauses on a
-- danger, and works by hand from the DFHack console.
--
-- Usage:
--   antfarm_lever            close the gates if there is something to close them for
--   antfarm_lever pull       close them regardless
--   antfarm_lever open       open the gates this script closed
--   antfarm_lever link       connect unlinked levers to the gates they are named for
--   antfarm_lever list       show every defence lever and its gate, change nothing
--   antfarm_lever <word>...  close, using a custom set of name keywords

--@module = true

-- Pulling is delegated to the shipped `lever` script.
--
-- Keywords are deliberately specific. The list used to include 'door', 'lock'
-- and 'raise', which match ordinary furniture: a lever named "Pantry Door" or
-- "Cold Storage Door" got a high-priority pull the moment a siege was
-- announced, sealing the fortress off from its own food. A lockdown that
-- starves the fort is worse than no lockdown.
--
-- To enrol a lever explicitly, name it with one of these words in-game
-- (q -> the lever -> N), e.g. "Main Gate" or "[defence] cistern floodgate".
local DEFAULT_KEYWORDS = {
    'gate', 'drawbridge', 'lockdown', 'portcullis',
    'defence', 'defense', 'floodgate', 'sealgate',
}

-- Never closed in a lockdown: this one stands between the soldiers and the enemy.
local KEEP_OPEN = {'barracks'}

-- Words that used to be matched and no longer are. Reported by `list` so an
-- operator who relied on the old behaviour can see which levers dropped out.
local RETIRED_KEYWORDS = {'bridge', 'lock', 'seal', 'raise', 'door'}

local RECHECK_SEC = 30  -- don't re-queue the same lever more often than this

antfarm_lever_state = antfarm_lever_state or {last_pull = {}}
antfarm_lever_state.notes = antfarm_lever_state.notes or {}
antfarm_lever_state.last_run = antfarm_lever_state.last_run or 0

local function note(text)
    table.insert(antfarm_lever_state.notes, 1, text)
    while #antfarm_lever_state.notes > 8 do table.remove(antfarm_lever_state.notes) end
    print('antfarm_lever: ' .. text)
end

local function is_lever(bld)
    return bld:getType() == df.building_type.Trap
        and bld.trap_type == df.trap_type.Lever
end

local function building_name(bld)
    local name = bld.name
    if not name or name == '' then return nil end
    local ok, conv = pcall(dfhack.df2utf, name)
    return (ok and conv) or name
end

local function matches(name, keywords)
    if not name then return false end
    local lowered = name:lower()
    for _, kw in ipairs(keywords) do
        if lowered:find(kw, 1, true) then return true end
    end
    return false
end

local function has_job(bld, job_type)
    -- AGENTS.md 6.1.4: building job vectors are 0-indexed DF vectors.
    for i = 0, #bld.jobs - 1 do
        local j = bld.jobs[i]
        if j and j.job_type == job_type then return true end
    end
    return false
end

local function finished(bld)
    local ok, done = pcall(function() return bld:getBuildStage() >= bld:getMaxBuildStage() end)
    return ok and done
end

function find_defence_levers(keywords)
    keywords = keywords or DEFAULT_KEYWORDS
    local found = {}
    if not dfhack.isMapLoaded() then return found end
    local all = df.global.world.buildings.all
    for i = 0, #all - 1 do
        local bld = all[i]
        local ok, matched = pcall(function()
            return is_lever(bld) and matches(building_name(bld), keywords)
        end)
        if ok and matched then
            table.insert(found, bld)
        end
    end
    return found
end

-- What a lever is connected to.
local function targets(lever)
    local out = {}
    pcall(function()
        for i = 0, #lever.linked_mechanisms - 1 do
            local ref = dfhack.items.getGeneralRef(lever.linked_mechanisms[i],
                                                   df.general_ref_type.BUILDING_HOLDER)
            local bld = ref and df.building.find(ref.building_id)
            if bld then table.insert(out, bld) end
        end
    end)
    return out
end

-- 'open', 'closed', 'unlinked', or 'unknown' for something that is not a gate.
function gate_state(lever)
    local list = targets(lever)
    if #list == 0 then return 'unlinked' end
    local state = 'unknown'
    for _, bld in ipairs(list) do
        local ok, shut = pcall(function() return bld.gate_flags.closed or bld.gate_flags.closing end)
        if ok then
            if not shut then return 'open' end
            state = 'closed'
        end
    end
    return state
end

-- ---------------------------------------------------------------- --
-- connecting levers to gates                                       --
-- ---------------------------------------------------------------- --

local function free_mechanisms()
    local out = {}
    local ok, common = pcall(reqscript, 'antfarm_common')
    if not ok or not common then return out end
    local parts = df.global.world.items.other.TRAPPARTS
    for i = 0, #parts - 1 do
        if common.usable(parts[i], true) then table.insert(out, parts[i]) end
    end
    return out
end

-- The job DF makes for q, a: one mechanism goes to each end. Port of df-ai's
-- link_lever (tools/df-ai/plan.rb).
local function queue_link(lever, target, mechanisms)
    local job = df.job:new()
    job.job_type = df.job_type.LinkBuildingToTrigger
    job.pos.x, job.pos.y, job.pos.z = lever.centerx, lever.centery, lever.z
    job.general_refs:insert('#', {new = df.general_ref_building_triggertargetst,
                                  building_id = target.id})
    job.general_refs:insert('#', {new = df.general_ref_building_holderst,
                                  building_id = lever.id})
    lever.jobs:insert('#', job)
    dfhack.job.linkIntoWorld(job, true)
    for i, role in ipairs({'LinkToTarget', 'LinkToTrigger'}) do
        local item = mechanisms[i]
        item.flags.in_job = true
        item.specific_refs:insert('#', {new = df.specific_ref, type = df.specific_ref_type.JOB})
        item.specific_refs[#item.specific_refs - 1].data.job = job
        job.items:insert('#', {new = true, item = item, job_item_idx = -1,
                               role = df.job_item_ref.T_role[role]})
    end
end

-- Dreamfort names its levers after its bridges and leaves connecting them to the
-- player. Returns how many links were queued.
function link_levers()
    if not dfhack.isMapLoaded() then return 0 end
    local bridges = {}
    local all = df.global.world.buildings.all
    for i = 0, #all - 1 do
        local bld = all[i]
        if bld:getType() == df.building_type.Bridge and finished(bld) then
            local name = building_name(bld)
            if name then bridges[name:lower()] = bld end
        end
    end
    local mechanisms, queued = free_mechanisms(), 0
    for _, lever in ipairs(find_defence_levers()) do
        local target = bridges[(building_name(lever) or ''):lower()]
        if #mechanisms >= 2 and target and finished(lever)
                and gate_state(lever) == 'unlinked'
                and not has_job(lever, df.job_type.LinkBuildingToTrigger) then
            queue_link(lever, target, {table.remove(mechanisms), table.remove(mechanisms)})
            queued = queued + 1
            note(('connecting the lever and the bridge named "%s"'):format(building_name(lever)))
        end
    end
    return queued
end

-- ---------------------------------------------------------------- --
-- closing and opening                                              --
-- ---------------------------------------------------------------- --

-- Which gates this script closed, kept in the save: after a crash or a reload the
-- fort must still be let out once the siege is over, and a gate somebody closed by
-- hand must stay as they left it.
local CLOSED_KEY = 'antfarm/gates_closed'

local function closed_by_us()
    local out = {}
    pcall(function()
        local entry = dfhack.persistent.get(CLOSED_KEY)
        for id in ((entry and entry.value) or ''):gmatch('%d+') do out[tonumber(id)] = true end
    end)
    return out
end

local function remember_closed(set)
    local ids = {}
    for id in pairs(set) do table.insert(ids, id) end
    table.sort(ids)
    pcall(function()
        dfhack.persistent.save{key = CLOSED_KEY, value = table.concat(ids, ',')}
    end)
end

local function pull(lever)
    local now = os.time()
    if now - (antfarm_lever_state.last_pull[lever.id] or 0) < RECHECK_SEC then return false end
    local ok, res = pcall(dfhack.run_command, 'lever pull ' .. lever.id .. ' --high')
    if not ok or (res ~= nil and res ~= CR_OK) then
        dfhack.printerr('antfarm_lever: failed to pull #' .. lever.id .. ': ' .. tostring(res))
        return false
    end
    antfarm_lever_state.last_pull[lever.id] = now
    return true
end

function lockdown(keywords, dry_run)
    if not dfhack.isMapLoaded() then
        dfhack.printerr('antfarm_lever: no map loaded')
        return 0
    end
    local levers = find_defence_levers(keywords)
    if #levers == 0 then
        print('antfarm_lever: no levers matched ' .. table.concat(keywords or DEFAULT_KEYWORDS, '/'))
        print('  Name a lever in-game (q -> the lever -> N) to enrol it.')
        return 0
    end

    local mine = closed_by_us()
    local pulled = 0
    for _, bld in ipairs(levers) do
        local name = building_name(bld) or ('lever #' .. bld.id)
        local state, busy = gate_state(bld), has_job(bld, df.job_type.PullLever)
        if dry_run then
            print(string.format('  #%d %-28s @ %d,%d,%d  (%s%s)', bld.id, name,
                bld.centerx, bld.centery, bld.z, state, busy and ', pull already queued' or ''))
        elseif busy or state == 'closed' or state == 'unlinked' or matches(name, KEEP_OPEN) then
            -- Nothing to do: on its way, shut, connected to nothing, or left open on purpose.
        elseif state == 'unknown' and mine[bld.id] then
            -- Not a gate that can be read; one pull per lockdown is all it gets.
        elseif pull(bld) then
            mine[bld.id] = true
            pulled = pulled + 1
            note(('LOCKDOWN: closing "%s"'):format(name))
        end
    end
    if pulled > 0 then remember_closed(mine) end
    return pulled
end

-- Open what lockdown() closed.
function release()
    local mine = closed_by_us()
    if next(mine) == nil then return 0 end
    local pulled = 0
    for id in pairs(mine) do
        local lever = df.building.find(id)
        local state = lever and gate_state(lever)
        if not lever or state == 'open' or state == 'unlinked' then
            if not lever or not has_job(lever, df.job_type.PullLever) then mine[id] = nil end
        elseif not has_job(lever, df.job_type.PullLever) and pull(lever) then
            pulled = pulled + 1
            if state == 'unknown' then mine[id] = nil end
            note(('all clear: opening "%s"'):format(building_name(lever) or ('lever #' .. id)))
        end
    end
    remember_closed(mine)
    return pulled
end

-- ---------------------------------------------------------------- --
-- tick / report                                                    --
-- ---------------------------------------------------------------- --

local WATCH_SEC = 5         -- a gate that closes late is a gate left open
local LINK_EVERY_SEC = 120
local CALM_SEC = 60         -- the last goblin out of sight is not yet the last goblin
local ALERT, BURROW = 'Siege', 'Inside'
local REACH = 40            -- no level of Dreamfort is wider

local function siege_alert()
    local list = df.global.ui.alerts.list
    for i = 0, #list - 1 do
        for _, id in ipairs(list[i].burrows) do
            local burrow = df.burrow.find(id)
            if list[i].name == ALERT and burrow and burrow.name == BURROW then return i, burrow end
        end
    end
end

-- Whole blocks of 16 by 16. Tile by tile a hundred thousand calls stopped the game for
-- more than a minute with the goblins at the gate; one call makes the block's mask, and
-- its sixteen rows are filled in place.
local function cover_block(burrow, block)
    dfhack.burrows.setAssignedBlockTile(burrow, block, 0, 0, true)
    local link = block.block_burrows.next
    while link do
        if link.item.id == burrow.id then
            for row = 0, 15 do link.item.tile_bitmask.bits[row] = 0xFFFF end
            return 1
        end
        link = link.next
    end
    return 0
end

-- Only an area nobody has drawn: an operator's own stays as it is.
local function draw_inside(burrow)
    if #burrow.block_x > 0 then return true end
    local plan = reqscript('antfarm_blueprint').plan_summary()
    if not plan or not plan.levels or not plan.levels.surface then return false end
    local top, n = plan.levels.surface - 1, 0
    local bottom = (plan.levels.apartments or top) - 4
    for z = bottom, top do
        for x = plan.anchor.x - REACH, plan.anchor.x + REACH, 16 do
            for y = plan.anchor.y - REACH, plan.anchor.y + REACH, 16 do
                local block = dfhack.maps.getTileBlock(x, y, z)
                if block then n = n + cover_block(burrow, block) end
            end
        end
    end
    -- The levers stand above ground, and somebody has to pull them.
    for _, bld in ipairs(find_defence_levers()) do
        for dx = -1, 1 do
            for dy = -1, 1 do
                local x, y = bld.centerx + dx, bld.centery + dy
                local block = dfhack.maps.getTileBlock(x, y, bld.z)
                if block then dfhack.burrows.setAssignedBlockTile(burrow, block, x % 16, y % 16, true) end
            end
        end
    end
    return n > 0
end

function call_inside()
    local i, burrow = siege_alert()
    if not i or df.global.ui.alerts.civ_alert_idx ~= 0 or not draw_inside(burrow) then return false end
    df.global.ui.alerts.civ_alert_idx = i
    note('ALERT: everyone below ground')
    return true
end

-- Whoever set another alert keeps it.
function stand_down()
    local i = siege_alert()
    if not i or df.global.ui.alerts.civ_alert_idx ~= i then return false end
    df.global.ui.alerts.civ_alert_idx = 0
    note('all clear: the alert is off')
    return true
end

local STRAGGLER_SEC = 300   -- a few left behind, or one dead thing in a pond, for this long

function tick()
    if not dfhack.isMapLoaded() then return end
    local st = antfarm_lever_state
    local now = (dfhack.getTickCount() or 0) / 1000
    if now - st.last_run < WATCH_SEC then return end
    st.last_run = now
    local ok, common = pcall(reqscript, 'antfarm_common')
    if not ok or not common then return end
    local t = common.threats()
    if t.any then st.last_threat = now end
    if t.serious then st.last_serious = now end
    -- One straggler nobody can get at must not shut out caravans and migrants for good.
    local over = not t.any and now - (st.last_threat or -CALM_SEC) >= CALM_SEC
        or now - (st.last_serious or -STRAGGLER_SEC) >= STRAGGLER_SEC
    local function alert(change)
        local oka, err = pcall(change)
        if not oka then dfhack.printerr('antfarm_lever: the alert failed: ' .. tostring(err)) end
    end
    if t.serious then
        alert(call_inside)
        lockdown()
    elseif over then
        alert(stand_down)
        release()
        if now - (st.last_link or -LINK_EVERY_SEC) >= LINK_EVERY_SEC then
            st.last_link = now
            link_levers()
        end
    end
end

function report()
    local levers = find_defence_levers()
    local out = {levers = #levers, linked = 0, closed = 0, notes = antfarm_lever_state.notes}
    for _, bld in ipairs(levers) do
        local state = gate_state(bld)
        if state ~= 'unlinked' then out.linked = out.linked + 1 end
        if state == 'closed' then out.closed = out.closed + 1 end
    end
    return out
end

if dfhack_flags and dfhack_flags.module then
    return
end

local args = {...}
local verb = args[1]
if verb == 'list' then
    print('antfarm_lever: defence levers on this map:')
    lockdown(DEFAULT_KEYWORDS, true)
    -- Show what the old, looser keyword set would also have pulled, so the
    -- change from 'door'/'lock'/'raise' is visible rather than silent.
    local extra = find_defence_levers(RETIRED_KEYWORDS)
    local shown = {}
    for _, bld in ipairs(find_defence_levers(DEFAULT_KEYWORDS)) do shown[bld.id] = true end
    local first = true
    for _, bld in ipairs(extra) do
        if not shown[bld.id] then
            if first then
                print('  not enrolled (name matches a retired keyword only -- rename it')
                print('   with gate/drawbridge/portcullis/floodgate/defence to include it):')
                first = false
            end
            print(string.format('    #%d %s', bld.id, building_name(bld) or '?'))
        end
    end
elseif verb == 'link' then
    print(('antfarm_lever: %d link(s) queued'):format(link_levers()))
elseif verb == 'open' then
    print(('antfarm_lever: %d gate(s) opening'):format(release()))
elseif verb == 'pull' then
    print(('antfarm_lever: %d gate(s) closing'):format(lockdown()))
elseif verb then
    lockdown(args, false)
else
    local ok, common = pcall(reqscript, 'antfarm_common')
    if ok and common and not common.threats().serious then
        print('antfarm_lever: no army or great beast in sight; the gates stay as they are')
    else
        print(('antfarm_lever: %d gate(s) closing'):format(lockdown()))
    end
end
