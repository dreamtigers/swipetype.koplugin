--[[--
Swipe path tracker for a single contact on an on-screen keyboard.

Pure Lua: no KOReader dependencies, so it runs under plain Lua 5.1 for tests.

A tracker starts on a `touch` that lands on a letter key, records every `pan`,
and ends on `swipe`, `multiswipe` or `pan_release`. Any other gesture (`hold`,
`tap`, two-finger gestures, ...) drops the path.

A path is *claimed* once one of its points lands in the core of a letter key
other than the start key. Claimed paths are swipe-typed words: the caller
consumes their gestures. Unclaimed paths belong to the keyboard's own key
handlers (taps, alternate-character swipes) and the caller passes them on.

Gesture input to `Tracker:feed`:

    {
        ges = "touch" | "pan" | "swipe" | "multiswipe" | "pan_release" | <other>,
        x, y = number,      -- position; the lift position for releases
        t_us = number,      -- event timestamp, µs
        lag_us = number,    -- optional: handling time minus event time, µs
    }

Resolver passed to `Tracker:new`:

    resolve(x, y) -> nil | {
        label = string,     -- what the key types (or its label)
        letter = boolean,   -- true for keys that take part in swipe typing
        core = boolean,     -- true when (x, y) is in the key's inner area
    }

@module swipepath
--]]

local END_GESTURES = {
    swipe = true,
    multiswipe = true,
    pan_release = true,
}

local function round1(v)
    return math.floor(v * 10 + 0.5) / 10
end

local Tracker = {}
Tracker.__index = Tracker

--- Creates a tracker. `resolve` maps a point to the key under it (see module doc).
function Tracker:new(resolve)
    return setmetatable({ resolve = resolve, path = nil }, self)
end

--- Replaces the resolver (e.g. when a different keyboard instance is on screen).
function Tracker:setResolver(resolve)
    self.resolve = resolve
end

--- True while a path is being recorded.
function Tracker:isActive()
    return self.path ~= nil
end

function Tracker:reset()
    self.path = nil
end

function Tracker:_addPoint(ev)
    local path = self.path
    local key = self.resolve(ev.x, ev.y)
    local point = {
        x = ev.x,
        y = ev.y,
        t = round1((ev.t_us - path.t0_us) / 1000),
        g = ev.ges,
    }
    if ev.lag_us then
        point.lag = round1(ev.lag_us / 1000)
    end
    if key then
        point.k = key.label
        if key.letter then
            if key.label ~= path.keys[#path.keys] then
                table.insert(path.keys, key.label)
            end
            if not path.claimed and key.core and key.label ~= path.start_key then
                path.claimed = true
                path.claimed_at = #path.points + 1
            end
        end
    end
    table.insert(path.points, point)
end

function Tracker:_finish(ev)
    local path = self.path
    self.path = nil
    local last = path.points[#path.points]
    return {
        claimed = path.claimed,
        claimed_at = path.claimed_at,
        start_key = path.start_key,
        keys = path.keys,
        keys_str = table.concat(path.keys, "-"),
        end_ges = ev.ges,
        direction = ev.direction,
        duration_ms = last.t,
        n_points = #path.points,
        points = path.points,
    }
end

--[[--
Feeds one gesture.

@treturn boolean consume: true when the caller should stop the gesture here
@treturn table|nil record: the finished path, on the gesture that ends it
--]]
function Tracker:feed(ev)
    local kind = ev.ges
    if kind == "touch" then
        self.path = nil
        local key = ev.x and self.resolve(ev.x, ev.y)
        if key and key.letter then
            self.path = {
                t0_us = ev.t_us,
                start_key = key.label,
                keys = {},
                points = {},
                claimed = false,
            }
            self:_addPoint(ev)
        end
        return false
    end

    if not self.path then
        return false
    end

    if kind == "pan" then
        self:_addPoint(ev)
        return self.path.claimed
    end

    if END_GESTURES[kind] then
        if ev.x then
            self:_addPoint(ev)
        end
        local record = self:_finish(ev)
        return record.claimed, record
    end

    -- hold, tap, two-finger gestures, ...: not a swipe-typed path.
    self.path = nil
    return false
end

return Tracker
