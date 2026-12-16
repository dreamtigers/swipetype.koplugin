-- Tests for swipepath.lua. Run from the repo root: lua5.1 spec/swipepath_test.lua
package.path = "./?.lua;" .. package.path
local Tracker = require("swipepath")

-- A 3x1 keyboard row "a b c", keys 100 px wide and tall; core is the middle 50 %.
-- A "#" key (not a letter) sits below "a".
local function resolve(x, y)
    if y >= 0 and y < 100 and x >= 0 and x < 300 then
        local i = math.floor(x / 100)
        local lx, ly = x - i * 100, y
        return {
            label = ({ "a", "b", "c" })[i + 1],
            letter = true,
            core = lx >= 25 and lx < 75 and ly >= 25 and ly < 75,
        }
    elseif y >= 100 and y < 200 and x >= 0 and x < 100 then
        return { label = "#", letter = false, core = true }
    end
end

local failures, count = 0, 0
local function test(name, fn)
    count = count + 1
    local ok, err = pcall(fn)
    if not ok then
        failures = failures + 1
        print("FAIL " .. name .. ": " .. tostring(err))
    else
        print("ok   " .. name)
    end
end
local function eq(actual, expected, what)
    if actual ~= expected then
        error(string.format("%s: expected %s, got %s", what or "value", tostring(expected), tostring(actual)), 2)
    end
end

local function ev(ges, x, y, ms, extra)
    local e = { ges = ges, x = x, y = y, t_us = 1e9 + ms * 1000 }
    for k, v in pairs(extra or {}) do e[k] = v end
    return e
end

test("drag across letters is claimed, consumed and recorded", function()
    local t = Tracker:new(resolve)
    eq(t:feed(ev("touch", 50, 50, 0)), false, "touch consume")
    eq(t:feed(ev("pan", 110, 50, 30)), false, "pan in b's edge")
    eq(t:feed(ev("pan", 150, 50, 60)), true, "pan in b's core")
    eq(t:feed(ev("pan", 250, 50, 90)), true, "pan in c")
    local consume, rec = t:feed(ev("swipe", 260, 50, 100, { direction = "east" }))
    eq(consume, true, "release consume")
    eq(rec.claimed, true, "claimed")
    eq(rec.claimed_at, 3, "claimed_at")
    eq(rec.keys_str, "a-b-c", "keys_str")
    eq(rec.start_key, "a", "start_key")
    eq(rec.end_ges, "swipe", "end_ges")
    eq(rec.direction, "east", "direction")
    eq(rec.n_points, 5, "n_points")
    eq(rec.duration_ms, 100, "duration_ms")
    eq(rec.points[2].t, 30, "relative time")
    eq(t:isActive(), false, "inactive after release")
end)

test("drag that only grazes the next key's edge is left to the keyboard", function()
    local t = Tracker:new(resolve)
    t:feed(ev("touch", 50, 50, 0))
    eq(t:feed(ev("pan", 115, 50, 30)), false, "pan")
    local consume, rec = t:feed(ev("swipe", 120, 50, 40, { direction = "east" }))
    eq(consume, false, "release consume")
    eq(rec.claimed, false, "claimed")
    eq(rec.keys_str, "a-b", "keys_str")
end)

test("drag onto a non-letter key is not claimed", function()
    local t = Tracker:new(resolve)
    t:feed(ev("touch", 50, 50, 0))
    t:feed(ev("pan", 50, 150, 30))
    local consume, rec = t:feed(ev("swipe", 50, 160, 40))
    eq(consume, false, "release consume")
    eq(rec.keys_str, "a", "keys_str")
    eq(rec.points[2].k, "#", "non-letter key label kept on the point")
end)

test("touch outside letter keys does not start a path", function()
    local t = Tracker:new(resolve)
    t:feed(ev("touch", 50, 150, 0))
    eq(t:isActive(), false, "active")
    local consume, rec = t:feed(ev("pan", 150, 50, 30))
    eq(consume, false, "pan consume")
    eq(rec, nil, "record")
end)

test("hold drops the path and is passed on", function()
    local t = Tracker:new(resolve)
    t:feed(ev("touch", 50, 50, 0))
    eq(t:feed(ev("hold", 50, 50, 500)), false, "hold consume")
    eq(t:isActive(), false, "active")
    local consume, rec = t:feed(ev("pan_release", 250, 50, 900))
    eq(consume, false, "later release consume")
    eq(rec, nil, "record")
end)

test("tap drops the path", function()
    local t = Tracker:new(resolve)
    t:feed(ev("touch", 50, 50, 0))
    eq(t:feed(ev("tap", 50, 50, 80)), false, "tap consume")
    eq(t:isActive(), false, "active")
end)

test("slow drag ending in pan_release is claimed", function()
    local t = Tracker:new(resolve)
    t:feed(ev("touch", 50, 50, 0))
    t:feed(ev("pan", 150, 50, 400))
    local consume, rec = t:feed(ev("pan_release", 160, 50, 1200))
    eq(consume, true, "release consume")
    eq(rec.end_ges, "pan_release", "end_ges")
end)

test("returning to a key records it again; consecutive repeats collapse", function()
    local t = Tracker:new(resolve)
    t:feed(ev("touch", 50, 50, 0))
    t:feed(ev("pan", 150, 50, 20))
    t:feed(ev("pan", 160, 50, 30))
    t:feed(ev("pan", 50, 50, 40))
    local _, rec = t:feed(ev("swipe", 40, 50, 50))
    eq(rec.keys_str, "a-b-a", "keys_str")
end)

test("lag is recorded in ms when given", function()
    local t = Tracker:new(resolve)
    t:feed(ev("touch", 50, 50, 0, { lag_us = 12345 }))
    local _, rec = t:feed(ev("swipe", 250, 50, 10))
    eq(rec.points[1].lag, 12.3, "lag")
    eq(rec.points[2].lag, nil, "lag when absent")
end)

test("a new touch replaces an unfinished path", function()
    local t = Tracker:new(resolve)
    t:feed(ev("touch", 50, 50, 0))
    t:feed(ev("pan", 150, 50, 20))
    t:feed(ev("touch", 250, 50, 1000))
    local _, rec = t:feed(ev("swipe", 255, 50, 1010))
    eq(rec.start_key, "c", "start_key")
    eq(rec.n_points, 2, "n_points")
end)

print(string.format("%d/%d passed", count - failures, count))
os.exit(failures == 0 and 0 or 1)
