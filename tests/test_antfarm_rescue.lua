-- Tests for antfarm_rescue.lua: a fort in two pieces, and goods nobody claimed.
--
-- Run: lua tests/test_antfarm_rescue.lua   (from the repository root)

local stub = dofile('tests/df_stub.lua')
local SCRIPT = 'game/hack/scripts/antfarm_rescue.lua'

local pass, fail = 0, 0
local function check(name, ok, detail)
    if ok then pass = pass + 1; print('  ok    ' .. name); return end
    fail = fail + 1
    print(('  FAIL  %s%s'):format(name, detail ~= nil and ('  -- ' .. tostring(detail)) or ''))
end

print('antfarm_rescue')

local TYPES = {DRINK = 1, FOOD = 2, WEAPON = 3, CORPSE = 4, CORPSEPIECE = 5, REMAINS = 6, EGG = 7}

local function world()
    local w = stub.new()
    w.df.item_type = TYPES
    w.df.global.world.items = {all = {}, other = {DRINK = stub.vector{}, FOOD = stub.vector{}}}
    w.dfhack.items = {getPosition = function(it) return it.pos.x, it.pos.y, it.pos.z end}
    w.dfhack.maps.getTileFlags = function() return {hidden = false} end
    w.calls = {}
    w.severed = {}
    local function remedy(name, n) return function() table.insert(w.calls, name); return n end end
    w.remedies = {remedy('entrance', 1), remedy('shaft', 0), remedy('ramp', 1)}
    w.scripts = {antfarm_blueprint = {
        plan_summary = function() return {anchor = {x = 1, y = 1}, levels = {surface = 9}, step = 9} end,
        severed_levels = function() return w.severed end,
        ensure_entrance = function(p) return w.remedies[1](p) end,
        repair_shaft = function(p) return w.remedies[2](p) end,
        dig_out = function(p) return w.remedies[3](p) end,
    }}
    function w.ground(x, y, z, group) w.block_at(x, y, z).walkable[x % 16][y % 16] = group end
    function w.item(kind, n, x, y, z, flags, subtype)
        local it = {id = #w.df.global.world.items.all + 1, pos = {x = x, y = y, z = z}, flags = flags or {},
                    subtype = subtype and {id = subtype} or nil,
                    getType = function() return TYPES[kind] end, getStackSize = function() return n end}
        table.insert(w.df.global.world.items.all, it)
        if w.df.global.world.items.other[kind] then w.df.global.world.items.other[kind]:push(it) end
        return it
    end
    return w
end

-- Seven below, the food above, and every count in the fort looked healthy.
do
    local w = world()
    w.ground(1, 1, 9, 100); w.ground(1, 1, 5, 200)
    w.add_citizen(1, 1, 1, 9); w.add_citizen(2, 1, 1, 5); w.add_citizen(3, 1, 1, 5)
    w.item('DRINK', 50, 1, 1, 9)
    local env = stub.load(w, SCRIPT)
    check('those who cannot walk to the stores are found', #env.cut_off() == 2, #env.cut_off())
    w.item('FOOD', 2, 1, 1, 5)
    check('two plants for two dwarves are not stores', #env.cut_off() == 2, #env.cut_off())
    w.item('FOOD', 20, 1, 1, 5)
    check('a real stock of their own is', #env.cut_off() == 0)
end

do
    local w = world()
    w.ground(1, 1, 9, 100); w.ground(1, 1, 5, 200)
    w.add_citizen(1, 1, 1, 9); w.add_citizen(2, 1, 1, 5)
    w.item('DRINK', 50, 1, 1, 9)
    w.now = 1000000
    local env = stub.load(w, SCRIPT)
    env.tick()
    check('one look digs nothing', #w.calls == 0)
    w.advance(61000); env.tick()
    check('the second repairs the surface stairs', table.concat(w.calls, ',') == 'entrance', table.concat(w.calls, ','))
    w.advance(61000); env.tick()
    check('then the diggers get time', #w.calls == 1)
    w.advance(181000); env.tick()
    check('still in pieces: the next remedies, skipping one with nothing to dig',
          table.concat(w.calls, ',') == 'entrance,shaft,ramp', table.concat(w.calls, ','))
end

do
    local w = world()
    w.severed = {8, 7}
    w.now = 1000000
    local env = stub.load(w, SCRIPT)
    env.tick(); w.advance(61000); env.tick()
    check('a shaft nobody can enter is repaired before anyone starves', #w.calls == 1)
    w.severed = {}
    w.advance(400000); env.tick(); w.advance(61000); env.tick()
    check('a whole fort is left alone', #w.calls == 1)
    w.severed = {40}
    w.scripts.antfarm_lever = {report = function() return {closed = 2} end}
    w.advance(400000); env.tick(); w.advance(61000); env.tick()
    check('behind gates we shut, nobody digs a way in', #w.calls == 1)
end

-- A wrecked wagon: three picks lay forbidden beside a fort that had none.
do
    local w = world()
    w.ground(1, 1, 9, 100); w.ground(2, 1, 9, 100); w.ground(3, 1, 9, 300)
    w.add_citizen(1, 1, 1, 9)
    local lying = function(extra)
        local f = {forbid = true, foreign = true, on_ground = true}
        for k, v in pairs(extra or {}) do f[k] = v end
        return f
    end
    local pick = w.item('WEAPON', 1, 2, 1, 9, lying(), 'ITEM_WEAPON_PICK')
    local far = w.item('WEAPON', 1, 3, 1, 9, lying())
    local sold = w.item('WEAPON', 1, 2, 1, 9, lying{trader = true})
    local own = w.item('WEAPON', 1, 2, 1, 9, lying{foreign = false})
    local body = w.item('CORPSE', 1, 2, 1, 9, lying())
    local env = stub.load(w, SCRIPT)
    check('abandoned goods within reach are claimed', env.claim_abandoned() == 1 and not pick.flags.forbid)
    check('not what nobody can reach', far.flags.forbid)
    check('not what a merchant still owns', sold.flags.forbid)
    check('not what the fort itself put aside', own.flags.forbid)
    check('not the bodies', body.flags.forbid)
    check('picks are mentioned', env.antfarm_rescue_state.notes[1]:find('1 of them picks', 1, true) ~= nil,
          env.antfarm_rescue_state.notes[1])
    pick.flags.forbid = true
    check('what somebody forbids again stays forbidden', env.claim_abandoned() == 0 and pick.flags.forbid)

    pick = w.item('WEAPON', 1, 2, 1, 9, lying())
    w.df.global.world.units.active:push{citizen = false, invader = true, flags1 = {}}
    w.now = 1000000
    env.tick()
    check('nobody is sent for loot while an enemy is about', pick.flags.forbid)
end

-- A brawl turned lethal: fourteen against five, and nobody dared to go and drink.
do
    local w = world()
    w.df.activity_entry_type, w.df.activity_event_type = {Conflict = 7}, {Conflict = 3}
    w.df.conflict_level = {Encounter = 0, Horseplay = 1, Training = 2, Brawl = 3, Nonlethal = 4, Lethal = 5}
    w.df.mood_type = {Berserk = 7}
    local a, b, c = w.add_citizen(1, 1, 1, 9), w.add_citizen(2, 1, 1, 9), w.add_citizen(3, 1, 1, 9)
    local units = {[1] = a, [2] = b, [3] = c, [90] = {id = 90, mood = -1, flags1 = {}, civ_id = 5},
                   [70] = {id = 70, mood = -1, flags1 = {}, civ_id = 1, tame = true}}
    w.df.global.ui = w.df.global.ui or {}
    w.df.global.ui.civ_id = 1
    w.dfhack.units.isTame = function(u) return u.tame or false end
    w.df.unit = {find = function(id) return units[id] end}
    w.dfhack.units.isDead = function(u) return u.dead or false end
    w.df.global.cur_year, w.df.global.cur_year_tick = 27, 1000
    local acts = {}
    w.df.global.world.activities = {all = acts}
    local function fight(id, level, one, two)
        local e = {event_id = 0, flags = {dismissed = false}, getType = function() return 3 end,
                   sides = {{unit_ids = one, enemies = {{conflict_level = level}}},
                            {unit_ids = two, enemies = {{conflict_level = level}}}}}
        table.insert(acts, {id = id, type = 7, events = {e}})
        return e
    end
    local feud, play, raid = fight(1, 5, {1, 2, 70}, {3}), fight(2, 2, {1}, {2}), fight(3, 5, {1}, {90})
    local env = stub.load(w, SCRIPT)
    check('a fresh fight is left to end by itself', env.end_feuds() == 0 and not feud.flags.dismissed)
    w.df.global.cur_year_tick = 1700
    check('a deadly one is ended the same day, whatever animals are in it', env.end_feuds() == 1 and feud.flags.dismissed)
    check('sparring and a fight with an outsider are not', not play.flags.dismissed and not raid.flags.dismissed)
    local mad = fight(4, 5, {1}, {2})
    b.mood = 7
    env.end_feuds(); w.df.global.cur_year_tick = 9000
    check('nor is one against a berserk dwarf', env.end_feuds() == 0 and not mad.flags.dismissed)
    b.mood = -1; b.dead = true
    env.end_feuds(); w.df.global.cur_year_tick = 14000
    check('nor one whose other side is dead', env.end_feuds() == 0)
end

print(('\n%d passed, %d failed'):format(pass, fail))
os.exit(fail == 0 and 0 or 1)
