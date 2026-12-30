-- antfarm_nobles.lua
-- Fill the fort's vacant positions, and give the holders the rooms they demand.
--
-- DF and Dreamfort's own setup fill the civilian seats (manager, bookkeeper,
-- broker, chief medical dwarf), so this is not "nobody is appointed". What is
-- never filled is everything the game expects a *player* to appoint: every
-- military and justice position. On the fort this was written against, sheriff,
-- captain of the guard, militia commander, militia captain, hammerer and
-- dungeon master were all vacant, and nothing would ever have filled them.
--
-- There is no assignNoblePosition in this DFHack build, so appointment writes
-- the same structures the game writes: the assignment's histfig, plus a
-- position entity-link on the historical figure. Both halves were read off a
-- position DF had filled itself rather than guessed -- an appointment that sets
-- only one of them leaves a noble the game half-believes in.
--
-- Usage:
--   antfarm_nobles            report every position and its holder
--   antfarm_nobles appoint    fill vacant positions
--   antfarm_nobles rooms      assign rooms to position holders

--@module = true

-- Which skills make a good candidate for each position. First match wins, so
-- order matters. Positions absent from this table are left alone: mayor is
-- elected, and fighting the election only confuses the game.
local POSITION_SKILLS = {
    MANAGER              = {'ORGANIZATION', 'CONSOLE', 'RECORD_KEEPING'},
    BOOKKEEPER           = {'RECORD_KEEPING', 'ORGANIZATION'},
    BROKER               = {'APPRAISAL', 'NEGOTIATION', 'CONSOLE'},
    CHIEF_MEDICAL_DWARF  = {'DIAGNOSE', 'SURGERY', 'SUTURE', 'SET_BONE'},
    SHERIFF              = {'AXE', 'SWORD', 'HAMMER', 'MACE', 'SPEAR', 'WRESTLING'},
    CAPTAIN_OF_THE_GUARD = {'AXE', 'SWORD', 'HAMMER', 'MACE', 'SPEAR', 'WRESTLING'},
    MILITIA_COMMANDER    = {'LEADERSHIP', 'AXE', 'SWORD', 'HAMMER', 'SPEAR'},
    MILITIA_CAPTAIN      = {'LEADERSHIP', 'AXE', 'SWORD', 'HAMMER', 'SPEAR'},
    HAMMERER             = {'HAMMER', 'MACE', 'AXE', 'WRESTLING'},
    DUNGEON_MASTER       = {'ANIMALTRAIN', 'ANIMALCARE'},
}

-- Positions we must never touch. MAYOR and EXPEDITION_LEADER are decided by the
-- game; writing them by hand desynchronises the election.
local NEVER_APPOINT = {MAYOR = true, EXPEDITION_LEADER = true}

-- Dwarves whose civilian job is too important to also carry a military post.
-- Conscripting the only broker on an embark whose sole iron supply is trade is
-- exactly the kind of own goal automation should not commit.
local CRITICAL_CIVILIAN = {MANAGER = true, BOOKKEEPER = true, BROKER = true,
                           CHIEF_MEDICAL_DWARF = true}
local MILITARY_POSITION = {SHERIFF = true, CAPTAIN_OF_THE_GUARD = true,
                           MILITIA_COMMANDER = true, MILITIA_CAPTAIN = true,
                           HAMMERER = true}

antfarm_nobles_state = antfarm_nobles_state or {last_run = 0, notes = {}}

local function fort_entity()
    local ok, ent = pcall(function()
        return df.historical_entity.find(df.global.ui.group_id)
    end)
    return ok and ent or nil
end

-- {code -> {position=, assignment=, histfig=}}
function positions()
    local ent = fort_entity()
    if not ent then return {} end
    local byid = {}
    for _, p in ipairs(ent.positions.own) do byid[p.id] = p end
    local out = {}
    for _, a in ipairs(ent.positions.assignments) do
        local p = byid[a.position_id]
        if p then
            out[p.code] = {position = p, assignment = a, histfig = a.histfig}
        end
    end
    return out
end

local function skill_rating(unit, skill_name)
    local ok, rating = pcall(function()
        local id = df.job_skill[skill_name]
        if not id then return 0 end
        local soul = unit.status.current_soul
        if not soul then return 0 end
        for i = 0, #soul.skills - 1 do
            local sk = soul.skills[i]
            if sk.id == id then return sk.rating end
        end
        return 0
    end)
    return (ok and rating) or 0
end

local common = reqscript('antfarm_common')

-- Adults only: a child holds no office.
local function citizens()
    local out = {}
    for _, u in ipairs(common.citizens()) do
        local ok, adult = pcall(dfhack.units.isAdult, u)
        if not ok or adult then table.insert(out, u) end
    end
    return out
end

-- Which positions a dwarf already holds, so one dwarf is not made sheriff,
-- hammerer and militia commander at once.
local function held_by(hf_id, pos)
    local held = {}
    for code, entry in pairs(pos) do
        if entry.histfig == hf_id then held[code] = true end
    end
    return held
end

-- Keeping the books of a grown fort is a full-time job, and a manager who does it never
-- gets to the work orders. Two dwarves, once there are enough of them.
SAME_DESK = {}
local TWO_DESKS_FROM = 10

local function choose_desks()
    local split = #citizens() >= TWO_DESKS_FROM
    SAME_DESK.MANAGER = split and 'BOOKKEEPER' or nil
    SAME_DESK.BOOKKEEPER = split and 'MANAGER' or nil
end

local function holder(entry)
    local hf = entry and entry.histfig ~= -1 and df.historical_figure.find(entry.histfig)
    return hf and df.unit.find(hf.unit_id) or nil
end

-- The fort finds whoever does a duty (work orders, book-keeping, trade, health care) in
-- assignments_by_type, not in the list of posts. DF fills it when a save is loaded, so
-- an officer appointed without it held the title and did none of the work until then:
-- no order was validated, and a fort with 80 stacks to brew ran dry.
-- With `gone`, takes the post out again.
local function register(entry, gone)
    local ent = fort_entity()
    local R = df.entity_position_responsibility
    if not ent then return 0 end
    local changed = 0
    for r = 0, R._last_item do
        if entry.position.responsibilities[r] then
            local list, at = ent.assignments_by_type[r], nil
            for i = 0, #list - 1 do
                if list[i].id == entry.assignment.id then at = i end
            end
            if gone and at then list:erase(at); changed = changed + 1 end
            if not gone and not at then list:insert('#', entry.assignment); changed = changed + 1 end
        end
    end
    return changed
end

-- Officers appointed before this was understood, by us or by another script.
function register_all(pos)
    local n = 0
    for _, entry in pairs(pos or positions()) do
        if entry.histfig ~= -1 and register(entry) > 0 then n = n + 1 end
    end
    return n
end

-- Take a dwarf out of an appointed post, every part of it.
local function vacate(entry)
    register(entry, true)
    local hf = df.historical_figure.find(entry.histfig)
    entry.assignment.histfig = -1
    entry.histfig = -1
    if not hf then return end
    for i = #hf.entity_links - 1, 0, -1 do
        local link = hf.entity_links[i]
        if link:getType() == df.histfig_entity_link_type.POSITION
                and link.assignment_id == entry.assignment.id then
            hf.entity_links:erase(i)
            link:delete()
        end
    end
end

local function laid_up(unit)
    local job = unit.job.current_job
    return job ~= nil and job.job_type == df.job_type.Rest
end

-- The two posts nothing runs without. A manager in a hospital bed validates nothing, so
-- one who is still laid up at the next look is relieved. Returns what was done.
function relieve_desks(pos)
    antfarm_nobles_state.laid_up = antfarm_nobles_state.laid_up or {}
    local waiting, done = antfarm_nobles_state.laid_up, {}
    choose_desks()
    local both = SAME_DESK.BOOKKEEPER and pos.MANAGER and pos.BOOKKEEPER
        and pos.MANAGER.histfig ~= -1 and pos.MANAGER.histfig == pos.BOOKKEEPER.histfig
    for _, code in ipairs({'MANAGER', 'BOOKKEEPER'}) do
        local unit = holder(pos[code])
        local down = unit and laid_up(unit)
        if (down and waiting[code] == unit.id) or (both and code == 'BOOKKEEPER') then
            if best_candidate(code, pos) then
                vacate(pos[code])
                table.insert(done, ('%s relieved: %s'):format(code,
                    down and 'laid up' or 'one dwarf held both desks'))
            end
        end
        waiting[code] = down and unit.id or nil
    end
    return done
end

function best_candidate(code, pos)
    local skills = POSITION_SKILLS[code]
    if not skills then return nil end
    local best, best_score
    for _, u in ipairs(citizens()) do
        local hf = u.hist_figure_id
        if hf and hf ~= -1 then
            local held = held_by(hf, pos)
            -- Never stack a military post on a critical civilian officer.
            local conflict = SAME_DESK[code] ~= nil and held[SAME_DESK[code]] or false
            if MILITARY_POSITION[code] then
                for c in pairs(held) do
                    if CRITICAL_CIVILIAN[c] then conflict = true end
                end
            end
            if not conflict and not held[code] and not laid_up(u) then
                local score = 0
                if code == 'HAMMERER' then
                    -- A lethal Hammerer kills dwarves who violate minor production mandates.
                    -- Appoint a candidate with zero hammer skill and low strength for survivable beatings.
                    local hammer_skill = skill_rating(u, 'HAMMER')
                    local str = 1000
                    pcall(function()
                        if u.body and u.body.physical_attrs and u.body.physical_attrs.STRENGTH then
                            str = u.body.physical_attrs.STRENGTH.value
                        end
                    end)
                    score = (20 - hammer_skill) * 10 - math.floor(str / 100)
                else
                    for i, skill in ipairs(skills) do
                        -- Earlier skills in the list count for more.
                        score = score + skill_rating(u, skill) * (#skills - i + 1)
                    end
                end
                -- Prefer a dwarf who is not already carrying a post.
                local n = 0
                for _ in pairs(held) do n = n + 1 end
                score = score - n * 3
                if not best_score or score > best_score then
                    best_score, best = score, u
                end
            end
        end
    end
    return best, best_score
end

-- An appointment has three parts, and all of them are the game's: the assignment points
-- at the histfig, the histfig carries a position link back, and the fort lists the
-- assignment under each responsibility that comes with the post (see register).
local function link_histfig(hf, ent, assignment)
    local ok = pcall(function()
        for _, l in ipairs(hf.entity_links) do
            local okt, t = pcall(function() return l:getType() end)
            local oka, aid = pcall(function() return l.assignment_id end)
            if okt and oka and t == df.histfig_entity_link_type.POSITION
                    and aid == assignment.id then
                return  -- already linked
            end
        end
        local link = df.histfig_entity_link_positionst:new()
        link.entity_id = ent.id
        link.assignment_id = assignment.id
        link.link_strength = 100
        hf.entity_links:insert('#', link)
    end)
    return ok
end

function appoint(code, pos)
    pos = pos or positions()
    local entry = pos[code]
    if not entry then return false, 'no such position in this fort' end
    if NEVER_APPOINT[code] then return false, 'decided by the game, not appointed' end
    if entry.histfig ~= -1 then return false, 'already filled' end

    local unit = best_candidate(code, pos)
    if not unit then return false, 'no suitable candidate' end
    local ent = fort_entity()
    if not ent then return false, 'no fort entity' end

    local hf = df.historical_figure.find(unit.hist_figure_id)
    if not hf then return false, 'candidate has no historical figure' end

    local ok = pcall(function() entry.assignment.histfig = hf.id end)
    if not ok then return false, 'could not write the assignment' end
    link_histfig(hf, ent, entry.assignment)
    entry.histfig = hf.id
    register(entry)

    local name = 'a dwarf'
    local okn, vis = pcall(dfhack.units.getVisibleName, unit)
    if okn and vis then
        local okt, t = pcall(dfhack.TranslateName, vis)
        if okt then name = t end
    end
    return true, ('appointed %s as %s'):format(name, code)
end

function ensure_bookkeeper_precision()
    local ok = pcall(function()
        if df.global.ui and df.global.ui.nobles then
            -- "All accurate". bookkeeper_precision is not a setting but the count so
            -- far: writing it threw the bookkeeper's work away and kept them at it
            -- for good, which in a fort where they are also the manager stopped
            -- every new work order.
            df.global.ui.nobles.bookkeeper_settings = 4
        end
    end)
    return ok
end

function appoint_all()
    ensure_bookkeeper_precision()
    local pos = positions()
    local ok, done = pcall(relieve_desks, pos)
    if not ok then done = {'could not relieve a desk: ' .. tostring(done)} end
    local idle = register_all(pos)
    if idle > 0 then
        table.insert(done, ('%d officer(s) held a post without its duties; registered'):format(idle))
    end
    -- Deterministic order so the most important seats are filled first and the
    -- best candidates are not spent on the hammerer.
    local order = {'MANAGER', 'BOOKKEEPER', 'BROKER', 'CHIEF_MEDICAL_DWARF',
                   'MILITIA_COMMANDER', 'SHERIFF', 'CAPTAIN_OF_THE_GUARD',
                   'MILITIA_CAPTAIN', 'DUNGEON_MASTER', 'HAMMERER'}
    for _, code in ipairs(order) do
        if pos[code] and pos[code].histfig == -1 then
            local ok, msg = appoint(code, pos)
            if ok then table.insert(done, msg) end
        end
    end
    return done
end

-- ---------------------------------------------------------------- --
-- rooms                                                            --
-- ---------------------------------------------------------------- --

-- Nobles demand rooms, and unmet demands are a standing unhappiness source (and
-- for a mayor, a mandate risk). Dreamfort builds them; nothing binds them to a dwarf.
local function rooms(kind)
    local out = {}
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == kind and b.is_room then table.insert(out, b) end
    end
    return out
end

local function owner_of(b)
    local u = b.owner
    if u and dfhack.units.isActive(u) and dfhack.units.isCitizen(u) then return u end
    return nil
end

local function owns_one(list, unit)
    for _, b in ipairs(list) do
        local u = owner_of(b)
        if u and u.id == unit.id then return true end
    end
    return false
end

-- From twenty citizens on, a manager without an office of their own validates no work
-- order at all. Dreamfort's blueprint hands both small offices to whichever dwarf tops
-- the list, who may never have been the manager, or is dead by now. Manager first, then
-- the bookkeeper; an office held by anyone else is theirs.
function assign_offices(pos)
    pos = pos or positions()
    local offices, done = rooms(df.building_type.Chair), {}
    local keep = {}
    for _, code in ipairs({'MANAGER', 'BOOKKEEPER'}) do
        local unit = holder(pos[code])
        if unit then
            keep[unit.id] = true
            if not owns_one(offices, unit) then
                local pick, second
                for _, b in ipairs(offices) do
                    local u = owner_of(b)
                    if not u then pick = pick or b
                    elseif not keep[u.id] then second = second or b
                    else
                        -- One dwarf with both offices can spare one.
                        local n = 0
                        for _, c in ipairs(offices) do
                            local v = owner_of(c)
                            if v and v.id == u.id then n = n + 1 end
                        end
                        if n > 1 then second = second or b end
                    end
                end
                local office = pick or second
                if office and dfhack.buildings.setOwner(office, unit) then
                    table.insert(done, ('gave the %s an office'):format(code))
                end
            end
        end
    end
    return done
end

-- Every order a fort places waits for the manager's approval, the one for the manager's
-- first chair included. A fort that reaches twenty citizens before it has an office is
-- therefore stuck for good, however long it waits: 35 dwarves stood idle around it. So
-- the chair is ordered at the workshop itself, as a player would, and the office is
-- made around whichever chair is finished first.
local OFFICE_FROM = 15      -- before it is needed: the chair takes a while

local function finished(b)
    return b:getBuildStage() >= b:getMaxBuildStage()
end

local function free_item(kind)
    local items = df.global.world.items.other[kind]
    for i = 0, #items - 1 do
        if common.usable(items[i], true) then return items[i] end
    end
    return nil
end

-- One throne at a finished mason's (stone) or carpenter's (wood) workshop.
local CHAIR_MAKERS = {{shop = 'Masons', item = 'BOULDER'}, {shop = 'Carpenters', item = 'WOOD'}}

local function order_chair()
    local maker
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == df.building_type.Workshop then
            for i = 0, #b.jobs - 1 do
                if b.jobs[i].job_type == df.job_type.ConstructThrone then return false end
            end
            for _, m in ipairs(CHAIR_MAKERS) do
                if not maker and b.type == df.workshop_type[m.shop] and finished(b)
                        and #b.jobs < 10 and free_item(m.item) then
                    maker = {shop = b, item = m.item}
                end
            end
        end
    end
    if not maker then return false end
    local job = df.job:new()
    job.job_type = df.job_type.ConstructThrone
    job.pos.x, job.pos.y, job.pos.z = maker.shop.centerx, maker.shop.centery, maker.shop.z
    local want = df.job_item:new()
    want.item_type = df.item_type[maker.item]
    want.vector_id = df.job_item_vector_id[maker.item]
    want.quantity = 1
    if maker.item == 'BOULDER' then
        job.mat_type, want.mat_type = 0, 0
        want.flags2.non_economic = true
        want.flags3.hard = true
    else
        job.material_category.wood = true
    end
    job.job_items:insert('#', want)
    job.general_refs:insert('#', {new = df.general_ref_building_holderst, building_id = maker.shop.id})
    maker.shop.jobs:insert('#', job)
    dfhack.job.linkIntoWorld(job, true)
    return true
end

-- The floor around a chair, as far as one step each way, marked as DF marks a room.
local function make_room(b)
    local S, E = df.tiletype_shape, df.building_extents_type
    local r = b.room
    r.x, r.y, r.width, r.height = b.x1 - 1, b.y1 - 1, 3, 3
    r.extents = df.reinterpret_cast(E, df.new('uint8_t', 9))
    for i = 0, 8 do
        local x, y = r.x + i % 3, r.y + math.floor(i / 3)
        local block = dfhack.maps.getTileBlock(x, y, b.z)
        local shape = block and df.tiletype.attrs[block.tiletype[x % 16][y % 16]].shape
        local floor = shape == S.FLOOR or shape == S.PEBBLES or shape == S.BOULDER
        r.extents[i] = floor and E.Interior or E.Wall
    end
    b.is_room = true
end

function ensure_office(pos)
    pos = pos or positions()
    local manager = holder(pos.MANAGER)
    if not manager or #citizens() < OFFICE_FROM then return nil end
    if owns_one(rooms(df.building_type.Chair), manager) then return nil end
    local plain, planned, tables = nil, nil, {}
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == df.building_type.Table then tables[b.x1 .. ',' .. b.y1 .. ',' .. b.z] = true end
    end
    for _, b in ipairs(df.global.world.buildings.all) do
        if b:getType() == df.building_type.Chair then
            if finished(b) then
                -- Not one from the dining room, unless there is no other.
                local at_table = false
                for _, o in ipairs({{-1, 0}, {1, 0}, {0, -1}, {0, 1}}) do
                    if tables[(b.x1 + o[1]) .. ',' .. (b.y1 + o[2]) .. ',' .. b.z] then at_table = true end
                end
                if not b.is_room and (not plain or not at_table) then plain = b end
            else
                planned = planned or b
            end
        end
    end
    if plain then
        make_room(plain)
        dfhack.buildings.setOwner(plain, manager)
        return 'made an office for the MANAGER'
    end
    if planned and free_item('CHAIR') then
        for i = 0, #planned.jobs - 1 do planned.jobs[i].flags.suspend = false end
        return nil
    end
    if not free_item('CHAIR') and order_chair() then
        return 'no office and no chair for one: ordered a chair at the workshop'
    end
    return nil
end

function assign_rooms()
    local pos = positions()
    local done = assign_offices(pos)
    local office = ensure_office(pos)
    if office then table.insert(done, office) end
    for code, entry in pairs(pos) do
        local unit = holder(entry)
        if unit then
            for _, kind in ipairs({'Bed', 'Table'}) do
                local list = rooms(df.building_type[kind])
                if not owns_one(list, unit) then
                    for _, b in ipairs(list) do
                        if not owner_of(b) and dfhack.buildings.setOwner(b, unit) then
                            table.insert(done, ('gave %s a %s room'):format(code, kind:lower()))
                            break
                        end
                    end
                end
            end
        end
    end
    return done
end

-- ---------------------------------------------------------------- --
-- tick / report                                                    --
-- ---------------------------------------------------------------- --

local RUN_INTERVAL_SEC = 300

function tick()
    if not dfhack.isMapLoaded() then return end
    local now = (dfhack.getTickCount() or 0) / 1000
    if now - antfarm_nobles_state.last_run < RUN_INTERVAL_SEC then return end
    antfarm_nobles_state.last_run = now
    local ok, done = pcall(appoint_all)
    if ok then
        for _, msg in ipairs(done) do
            table.insert(antfarm_nobles_state.notes, 1, msg)
        end
    end
    local okr, given = pcall(assign_rooms)
    if not okr then given = {'room assignment failed: ' .. tostring(given)} end
    for _, msg in ipairs(given) do table.insert(antfarm_nobles_state.notes, 1, msg) end
    while #antfarm_nobles_state.notes > 10 do table.remove(antfarm_nobles_state.notes) end
end

function report()
    local pos = positions()
    local filled, vacant = {}, {}
    for code, entry in pairs(pos) do
        if entry.histfig ~= -1 then table.insert(filled, code)
        elseif not NEVER_APPOINT[code] then table.insert(vacant, code) end
    end
    table.sort(filled); table.sort(vacant)
    return {filled = filled, vacant = vacant, notes = antfarm_nobles_state.notes}
end

if dfhack_flags and dfhack_flags.module then
    return
end

local args = {...}
local verb = (args[1] or 'status'):lower()

if verb == 'appoint' then
    local done = appoint_all()
    if #done == 0 then print('antfarm_nobles: nothing to appoint') end
    for _, msg in ipairs(done) do print('antfarm_nobles: ' .. msg) end
elseif verb == 'rooms' then
    local done = assign_rooms()
    if #done == 0 then print('antfarm_nobles: every officer has the rooms there are') end
    for _, msg in ipairs(done) do print('antfarm_nobles: ' .. msg) end
else
    local pos = positions()
    local codes = {}
    for code in pairs(pos) do table.insert(codes, code) end
    table.sort(codes)
    for _, code in ipairs(codes) do
        local e = pos[code]
        local who = 'VACANT'
        if e.histfig ~= -1 then
            local hf = df.historical_figure.find(e.histfig)
            who = hf and dfhack.TranslateName(hf.name) or ('hf#' .. e.histfig)
        end
        print(('  %-22s %s'):format(code, who))
    end
end
