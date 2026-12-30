-- Tests for antfarm_defence.lua: where cage traps go and what they are built from.
--
-- Run: lua tests/test_antfarm_defence.lua   (from the repository root)

local stub = dofile('tests/df_stub.lua')
local SCRIPT = 'game/hack/scripts/antfarm_defence.lua'

local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then pass = pass + 1; print('  ok    ' .. name); return end
    fail = fail + 1
    print(('  FAIL  %s%s'):format(name, detail ~= nil and ('  -- ' .. tostring(detail)) or ''))
end

print('antfarm_defence')

local function item(kind) return {kind = kind, flags = {}, getType = function() return kind end} end

local function fresh(cages, mechanisms)
    local w = stub.new()
    local df = w.df
    df.building_type = {Trap = 1, Chain = 2}
    df.trap_type = {CageTrap = 3, [3] = 'CageTrap'}
    df.item_type.CAGE, df.item_type.TRAPPARTS, df.item_type.CHAIN = 61, 62, 63
    w.scripts = {antfarm_blueprint = {plan_summary = function()
        return {anchor = {x = 100, y = 100}, levels = {surface = 40}, step = 7}
    end}}
    for x = 70, 130 do for y = 70, 130 do
        w.set_tile(x, y, 40, df.tiletype_material.SOIL, df.tiletype_shape.FLOOR)
    end end
    local all = {}
    for _ = 1, cages do all[#all + 1] = item(61) end
    for _ = 1, mechanisms do all[#all + 1] = item(62) end
    df.global.world.items.all = all
    df.global.world.buildings = {all = {}}
    local built = {}
    w.dfhack.buildings = {findAtTile = function() return nil end,
        constructBuilding = function(o) built[#built + 1] = o; return {} end}
    return w, stub.load(w, SCRIPT), built
end

do
    local _, env, built = fresh(6, 4)
    env.build_cage_traps()
    check('as many traps as there are mechanisms for', #built == 4, #built)
    local mechanisms, inside, lane = true, false, false
    for _, b in ipairs(built) do
        if #b.items ~= 1 or b.items[1].kind ~= 62 then mechanisms = false end
        if b.pos.y < 100 + 14 then inside = true end
        if math.abs(b.pos.x - 100) <= 1 then lane = true end
    end
    check('built from a mechanism; the cage is loaded into it later', mechanisms)
    check('outside the south gate, never on ground Dreamfort builds on', not inside)
    check('with a lane left for wagons', not lane)
end

do
    local _, env, built = fresh(6, 0)
    local _, why = env.build_cage_traps()
    check('no mechanisms, no traps, and it says so', #built == 0 and tostring(why):find('mechanism') ~= nil, why)
    _, env, built = fresh(0, 6)
    env.build_cage_traps()
    check('no cages, no traps', #built == 0)
end

print(('\n%d passed, %d failed'):format(pass, fail))
os.exit(fail == 0 and 0 or 1)
