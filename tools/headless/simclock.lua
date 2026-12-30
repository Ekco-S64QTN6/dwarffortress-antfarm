-- simclock.lua, for tools/headless.sh only: the bot's timers follow the game's calendar.
--
-- Every module waits in seconds of real time, which fits a game that plays at 100 frames a
-- second. A headless one plays ten times as fast, and "every five minutes" would come round
-- once in three months: a fort dies of thirst while the module that builds the still waits.
-- 100 frames therefore count as one second, on top of the real time that goes by.

if dfhack.sim_clock then return end

local real, start, ostime = dfhack.getTickCount, dfhack.getTickCount(), os.time
local t0, passed, last = ostime(), 0, nil

local function frames()
    local ok, now = pcall(function() return df.global.cur_year * 403200 + df.global.cur_year_tick end)
    if not ok or now < 1000 then return passed end
    -- A jump is a different world being loaded, not time going by.
    if last and now > last and now - last < 100000 then passed = passed + (now - last) end
    last = now
    return passed
end

dfhack.sim_clock = true
dfhack.getTickCount = function() return real() + frames() * 10 end
os.time = function(t)
    if t then return ostime(t) end
    return math.floor(t0 + (real() - start + frames() * 10) / 1000)
end
