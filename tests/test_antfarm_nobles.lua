-- Tests for antfarm_nobles.lua: the two desks nothing runs without, and their offices.
--
-- Run: lua tests/test_antfarm_nobles.lua   (from the repository root)

local stub = dofile('tests/df_stub.lua')
local SCRIPT = 'game/hack/scripts/antfarm_nobles.lua'

local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then pass = pass + 1; print('  ok    ' .. name); return end
    fail = fail + 1
    print(('  FAIL  %s%s'):format(name, detail ~= nil and ('  -- ' .. tostring(detail)) or ''))
end

print('antfarm_nobles')

local CHAIR, WORKSHOP = 1, 2

-- histfig n belongs to unit n.
local function world(people, posts)
    local w = stub.new()
    local df = w.df
    df.building_type = {Bed = 11, Table = 12, Chair = CHAIR, Coffin = 13, Workshop = WORKSHOP}
    df.workshop_type = {Masons = 21, Carpenters = 22}
    df.job_type.Rest, df.job_type.ConstructThrone = 70, 71
    df.job_skill = setmetatable({}, {__index = function(_, k) return k end})
    df.histfig_entity_link_type = {POSITION = 3}
    df.histfig_entity_link_positionst = {new = function()
        return {getType = function() return 3 end, delete = function() end}
    end}
    df.job_item_vector_id = {BOULDER = 1, WOOD = 2}
    df.item_type.BOULDER, df.item_type.WOOD, df.item_type.CHAIR = 31, 32, 33
    df.general_ref_building_holderst = 'holder'
    df.job = {new = function() return {pos = {}, material_category = {}, job_items = stub.vector{},
                                       general_refs = stub.vector{}} end}
    df.job_item = {new = function() return {flags2 = {}, flags3 = {}} end}
    df.new = function() return {} end
    df.building_extents_type = {None = 0, Stockpile = 1, Wall = 2, Interior = 3}
    df.reinterpret_cast = function(_, ref) return ref end
    w.dfhack.job.linkIntoWorld = function() end
    w.dfhack.units.isAdult = function() return true end
    w.dfhack.buildings.setOwner = function(b, u) b.owner = u; return true end
    df.global.world.items.other = {CHAIR = stub.vector{}, BOULDER = stub.vector{}, WOOD = stub.vector{}}
    df.global.world.buildings = {all = {}}
    local figures, active = {}, {}
    for i = 1, people do
        local u = {id = i, hist_figure_id = i, job = {}, flags1 = {}}
        w.units[i] = u
        active[i] = u
        figures[i] = {id = i, unit_id = i, entity_links = stub.vector{}}
    end
    df.global.world.units.active = active
    df.historical_figure = {find = function(id) return figures[id] end}
    df.global.ui.nobles = {bookkeeper_settings = 0, bookkeeper_precision = 5000}
    df.global.ui.group_id = 1
    local own, assignments = {}, {}
    for i, code in ipairs({'MANAGER', 'BOOKKEEPER'}) do
        own[i] = {id = i, code = code}
        assignments[i] = {id = 100 + i, position_id = i, histfig = posts[code] or -1}
    end
    df.entity_position_responsibility = {_last_item = 2, MANAGE_PRODUCTION = 1, ACCOUNTING = 2}
    own[1].responsibilities = {[0] = false, true, false}
    own[2].responsibilities = {[0] = false, false, true}
    w.duties = {[0] = stub.vector{}, stub.vector{}, stub.vector{}}
    df.historical_entity = {find = function()
        return {id = 1, positions = {own = own, assignments = assignments}, assignments_by_type = w.duties}
    end}
    function w.building(kind, opts)
        local b = opts or {}
        b.x1, b.y1, b.z = b.x1 or 5, b.y1 or 5, 9
        b.centerx, b.centery = b.x1, b.y1
        b.jobs, b.room = stub.vector{}, {}
        b.getType = function() return kind end
        b.getBuildStage = function() return b.unfinished and 0 or 1 end
        b.getMaxBuildStage = function() return 1 end
        table.insert(df.global.world.buildings.all, b)
        return b
    end
    local env = stub.load(w, SCRIPT)
    function w.post(code) return env.positions()[code].histfig end
    return w, env
end

do
    local w, env = world(12, {MANAGER = 1, BOOKKEEPER = 1})
    env.appoint_all()
    check('one dwarf does not keep both desks in a grown fort',
          w.post('MANAGER') == 1 and w.post('BOOKKEEPER') ~= 1 and w.post('BOOKKEEPER') ~= -1, w.post('BOOKKEEPER'))
    check('the count so far is the bookkeeper\'s, not a setting',
          w.df.global.ui.nobles.bookkeeper_precision == 5000)
    check('full accuracy is asked for', w.df.global.ui.nobles.bookkeeper_settings == 4)
end

do
    local w, env = world(7, {MANAGER = 1, BOOKKEEPER = 1})
    env.appoint_all()
    check('seven dwarves cannot spare a second one', w.post('BOOKKEEPER') == 1)
end

do
    local w, env = world(12, {MANAGER = 1, BOOKKEEPER = 2})
    w.units[1].job.current_job = {job_type = w.df.job_type.Rest}
    env.appoint_all()
    check('a manager who lies down for a moment keeps the post', w.post('MANAGER') == 1)
    env.appoint_all()
    check('one who stays in the hospital does not', w.post('MANAGER') > 2, w.post('MANAGER'))
end

-- Dreamfort's blueprint gives both offices to the first dwarf on its list.
do
    local w, env = world(22, {MANAGER = 1, BOOKKEEPER = 2})
    local a = w.building(CHAIR, {is_room = true, owner = w.units[9]})
    local b = w.building(CHAIR, {is_room = true, owner = w.units[9], x1 = 8})
    env.assign_rooms()
    check('manager and bookkeeper get the two offices', a.owner.id + b.owner.id == 3 and a.owner ~= b.owner,
          a.owner.id .. ',' .. b.owner.id)
end

do
    local w, env = world(22, {MANAGER = 1, BOOKKEEPER = 2})
    local only = w.building(CHAIR, {is_room = true, owner = {id = 77, active = false}})
    env.assign_rooms()
    check('a dead owner gives the office up, and the manager comes first', only.owner.id == 1, only.owner.id)
    env.assign_rooms()
    check('the bookkeeper does not take it away again', only.owner.id == 1)
end

-- No office, and the order for the chair waits for the manager who needs it.
do
    local w, env = world(22, {MANAGER = 1, BOOKKEEPER = 2})
    local mason = w.building(WORKSHOP, {type = 21})
    env.assign_rooms()
    check('no stone, no order', #mason.jobs == 0)
    w.df.global.world.items.other.BOULDER:push{flags = {}}
    env.assign_rooms()
    check('the chair is ordered at the workshop itself', #mason.jobs == 1
          and mason.jobs[0].job_type == 71 and mason.jobs[0].job_items[0].item_type == 31)
    env.assign_rooms()
    check('once', #mason.jobs == 1)

    for x = 4, 6 do for y = 4, 6 do
        w.set_tile(x, y, 9, w.df.tiletype_material.STONE, w.df.tiletype_shape.FLOOR)
    end end
    w.set_tile(4, 4, 9, w.df.tiletype_material.STONE, w.df.tiletype_shape.WALL)
    local chair = w.building(CHAIR, {})
    env.assign_rooms()
    check('the first finished chair becomes the manager\'s office', chair.is_room and chair.owner.id == 1)
    check('its floor and not its walls', chair.room.extents[0] == 2 and chair.room.extents[4] == 3)
end

do
    local w, env = world(9, {MANAGER = 1, BOOKKEEPER = 2})
    w.df.global.world.items.other.BOULDER:push{flags = {}}
    local mason = w.building(WORKSHOP, {type = 21})
    env.assign_rooms()
    check('a small fort needs no office', #mason.jobs == 0)
end

-- The title without the duties: DF looks an officer up by responsibility, and nobody was
-- listed there until the save was loaded again.
do
    local w, env = world(12, {})
    env.appoint_all()
    check('an appointed manager is listed for the work orders',
          #w.duties[1] == 1 and w.duties[1][0].histfig == w.post('MANAGER'), #w.duties[1])
    check('and the bookkeeper for the books', #w.duties[2] == 1)
    env.appoint_all()
    check('once each', #w.duties[1] == 1 and #w.duties[2] == 1)

    w, env = world(12, {MANAGER = 1, BOOKKEEPER = 2})
    env.appoint_all()
    check('one appointed earlier is put on the list', #w.duties[1] == 1 and w.duties[1][0].histfig == 1)
    w.units[1].job.current_job = {job_type = w.df.job_type.Rest}
    env.appoint_all(); env.appoint_all()
    check('a relieved one is replaced on it, not added to', #w.duties[1] == 1
          and w.duties[1][0].histfig == w.post('MANAGER') and w.post('MANAGER') ~= 1)
end

print(('\n%d passed, %d failed'):format(pass, fail))
os.exit(fail == 0 and 0 or 1)
