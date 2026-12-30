-- Tests for antfarm_locations.lua: animals that belong on a pasture or a nest box.
--
-- Run: lua tests/test_antfarm_locations.lua   (from the repository root)

local stub = dofile('tests/df_stub.lua')
local SCRIPT = 'game/hack/scripts/antfarm_locations.lua'

local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then pass = pass + 1; print('  ok    ' .. name); return end
    fail = fail + 1
    print(('  FAIL  %s%s'):format(name, detail ~= nil and ('  -- ' .. tostring(detail)) or ''))
end

print('antfarm_locations')

local ASSIGNED = 31

local function world()
    local w = stub.new()
    for _, k in ipairs({'GRASS_LIGHT', 'GRASS_DARK', 'GRASS_DRY', 'GRASS_DEAD'}) do
        w.df.tiletype_material[k] = w.df.tiletype_material[k] or k
    end
    for _, k in ipairs({'FLOOR', 'SHRUB', 'SAPLING'}) do
        w.df.tiletype_shape[k] = w.df.tiletype_shape[k] or k
    end
    w.df.general_ref_type = {BUILDING_CIVZONE_ASSIGNED = ASSIGNED}
    w.df.general_ref_building_civzone_assignedst = 'civzone_assigned'
    w.df.global.ui.civ_id = 5
    local zones, boxes, units = {}, {}, {}
    w.df.building_type = {Civzone = 1}
    w.df.global.world.buildings = {other = {NEST_BOX = boxes}, all = zones}
    w.df.global.world.units = {active = units, all = units}
    for _, k in ipairs({'isTame', 'isGrazer', 'isEggLayer', 'isFemale', 'isDead'}) do
        w.dfhack.units[k] = function(u) return u[k] or false end
    end
    w.dfhack.units.isActive = function() return true end
    w.dfhack.units.isCitizen = function(u) return u.citizen or false end
    -- The game turns {new = type} into an object of that type.
    local function refs()
        return {insert = function(self, _, ref)
            ref.getType = function() return ref.new == 'civzone_assigned' and ASSIGNED or 0 end
            table.insert(self, ref)
        end}
    end
    function w.zone(id, x1, y1, x2, y2)
        local z = {getType = function() return 1 end, id = id, x1 = x1, y1 = y1, x2 = x2, y2 = y2, z = 9,
                   zone_flags = {pen_pasture = true, active = true}, assigned_units = {}}
        z.assigned_units.insert = function(self, _, v) table.insert(self, v) end
        table.insert(zones, z)
        return z
    end
    function w.box(x, y)
        table.insert(boxes, {x1 = x, y1 = y, z = 9, getBuildStage = function() return 1 end,
                             getMaxBuildStage = function() return 1 end})
    end
    function w.animal(id, traits)
        local u = {id = id, civ_id = 5, flags1 = {}, flags2 = {}, isTame = true, general_refs = refs()}
        for k, v in pairs(traits) do u[k] = v end
        table.insert(units, u)
        return u
    end
    return w
end

do
    local w = world()
    local nest, meadow = w.zone(1, 3, 3, 3, 3), w.zone(2, 10, 10, 34, 20)
    w.box(3, 3)
    w.animal(1, {isGrazer = true}); w.animal(2, {isGrazer = true})
    w.animal(3, {isGrazer = true, flags1 = {merchant = true}})
    w.animal(4, {isGrazer = true, flags2 = {slaughter = true}})
    w.animal(5, {isGrazer = true, civ_id = 6})
    w.animal(6, {isEggLayer = true, isFemale = true}); w.animal(7, {})
    local env = stub.load(w, SCRIPT)
    check('the fort\'s grazers go to the big pasture', env.fill_pastures() == 2 and #meadow.assigned_units == 2,
          #meadow.assigned_units)
    check('the hen is left to autonestbox, which can work now', #nest.assigned_units == 0)
    check('nobody is assigned twice', env.fill_pastures() == 0 and #meadow.assigned_units == 2)
end

do
    local w = world()
    local nest = w.zone(1, 3, 3, 3, 3)
    w.animal(1, {isEggLayer = true, isFemale = true}); w.animal(2, {isEggLayer = true, isFemale = true})
    w.animal(3, {isGrazer = true})
    local env = stub.load(w, SCRIPT)
    check('no box, no pasture: nothing to do', env.fill_pastures() == 0)
    w.box(3, 3)
    check('without a grazer the first hen shows autonestbox how', env.fill_pastures() == 1 and #nest.assigned_units == 1)
    check('one is enough', env.fill_pastures() == 0 and #nest.assigned_units == 1)
end

print(('\n%d passed, %d failed'):format(pass, fail))
os.exit(fail == 0 and 0 or 1)
