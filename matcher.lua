--[[--
Matches a swipe path against a word list.

Pure Lua: no KOReader dependencies, so it runs under plain Lua 5.1 for tests.

A word's *template* is the polyline through the centres of its letters' keys
(repeated letters collapse to one point). Words are pruned to those whose first
key is near the path's start and whose last key is near its end, then scored:

- `loc`: mean distance between the path and the template, both resampled to
  `N` points spaced evenly along their length, in key widths;
- `cover`: for each letter, how far the path stays from its key beyond
  `params.cover_slack` key widths, squared and averaged;
- `freq`: how much rarer the word is than the most frequent word (natural log
  of the count ratio).

Lower `loc + w_cover * cover + w_freq * freq` is better (see `Matcher.params`).

Usage:

    local m = Matcher:new(words)            -- { {word, count}, ... }
    m:setLayout(keys, key_w)                -- keys: { [letter] = {x=, y=} }
    local cands = m:match(points, 4)        -- points: { {x=, y=}, ... }
    -- cands: { {word=, score=}, ... }, best first

@module matcher
--]]

local N = 32 -- resampled points per path and template

local UTF8_CHAR = "[%z\1-\127\194-\244][\128-\191]*"

local LOWER = {
    ["Á"] = "á", ["É"] = "é", ["Í"] = "í", ["Ó"] = "ó", ["Ú"] = "ú", ["Ü"] = "ü", ["Ñ"] = "ñ",
    ["À"] = "à", ["È"] = "è", ["Ì"] = "ì", ["Ò"] = "ò", ["Ù"] = "ù",
    ["Â"] = "â", ["Ê"] = "ê", ["Î"] = "î", ["Ô"] = "ô", ["Û"] = "û",
    ["Ä"] = "ä", ["Ë"] = "ë", ["Ï"] = "ï", ["Ö"] = "ö", ["Ç"] = "ç",
}

-- Letters without a key of their own type with the key of their base letter.
local BASE = {
    ["á"] = "a", ["à"] = "a", ["â"] = "a", ["ä"] = "a",
    ["é"] = "e", ["è"] = "e", ["ê"] = "e", ["ë"] = "e",
    ["í"] = "i", ["ì"] = "i", ["î"] = "i", ["ï"] = "i",
    ["ó"] = "o", ["ò"] = "o", ["ô"] = "o", ["ö"] = "o",
    ["ú"] = "u", ["ù"] = "u", ["û"] = "u", ["ü"] = "u",
    ["ç"] = "c", ["ñ"] = "n",
}

local Matcher = {
    -- Scoring parameters; distances are in key widths.
    params = {
        start_radius = 1.3, -- around the path's start, for a word's first letter
        end_radius = 1.3, -- around the path's end, for a word's last letter
        cover_slack = 0.5, -- how far a path may pass from a letter at no cost
        w_cover = 1.0,
        w_freq = 0.04,
    },
}
Matcher.__index = Matcher

local UPPER = {}
for upper, lower in pairs(LOWER) do
    UPPER[lower] = upper
end

--- Lowercases one UTF-8 character.
function Matcher.lower(ch)
    return LOWER[ch] or ch:lower()
end

--- Uppercases one UTF-8 character.
function Matcher.upper(ch)
    return UPPER[ch] or ch:upper()
end

--- Iterates over the UTF-8 characters of a string.
function Matcher.chars(s)
    return s:gmatch(UTF8_CHAR)
end

--- Splits a word into the letters of the keys that type it, or nil if a letter has no key.
function Matcher.keyLetters(word, keys)
    local out = {}
    for ch in word:gmatch(UTF8_CHAR) do
        if ch ~= "'" then
            ch = Matcher.lower(ch)
            if not keys[ch] then
                ch = BASE[ch]
                if not ch or not keys[ch] then
                    return nil
                end
            end
            if out[#out] ~= ch then
                out[#out + 1] = ch
            end
        end
    end
    return out
end

--- Reads a word list file (lines of "word<TAB>count") into an array of {word, count}.
function Matcher.loadWords(path)
    local f, err = io.open(path, "r")
    if not f then
        return nil, err
    end
    local words = {}
    for line in f:lines() do
        local w, c = line:match("^([^\t]+)\t(%d+)")
        if w then
            words[#words + 1] = { w, tonumber(c) }
        end
    end
    f:close()
    return words
end

--- Creates a matcher. `words` is an array of {word, count}; the matcher keeps its own compact copy.
function Matcher:new(words)
    local max_count = 1
    for _, w in ipairs(words) do
        if w[2] > max_count then
            max_count = w[2]
        end
    end
    local log_max = math.log(max_count)
    local list, freq = {}, {}
    for i, w in ipairs(words) do
        list[i] = w[1]
        freq[i] = log_max - math.log(w[2])
    end
    return setmetatable({ list = list, freq = freq }, self)
end

-- Index entries are arrays, which take less memory than tables with named fields.
local E_WORD, E_LETTERS, E_LAST, E_FREQ = 1, 2, 3, 4

--[[--
Sets the key geometry. `keys` maps each lowercase letter to its key centre;
`key_w` is a key's width in the same units. The word index is rebuilt only
when the set of letters changes.
--]]
function Matcher:setLayout(keys, key_w)
    self.keys = keys
    self.key_w = key_w
    local letters = {}
    for letter in pairs(keys) do
        letters[#letters + 1] = letter
    end
    table.sort(letters)
    local signature = table.concat(letters)
    if signature == self.signature then
        return
    end
    self.signature = signature
    local by_first = {}
    local freq = self.freq
    for i, word in ipairs(self.list) do
        local word_letters = Matcher.keyLetters(word, keys)
        if word_letters and #word_letters >= 2 then
            local first = word_letters[1]
            local bucket = by_first[first]
            if not bucket then
                bucket = {}
                by_first[first] = bucket
            end
            bucket[#bucket + 1] = { word, table.concat(word_letters), word_letters[#word_letters], freq[i] }
        end
    end
    self.by_first = by_first
end

local function dist(ax, ay, bx, by)
    local dx, dy = ax - bx, ay - by
    return math.sqrt(dx * dx + dy * dy)
end

--- Resamples a polyline (arrays xs, ys) to n points spaced evenly along its length.
local function resample(xs, ys, n)
    local count = #xs
    local cum = { 0 }
    for i = 2, count do
        cum[i] = cum[i - 1] + dist(xs[i - 1], ys[i - 1], xs[i], ys[i])
    end
    local total = cum[count]
    local rx, ry = {}, {}
    if total == 0 then
        for i = 1, n do
            rx[i], ry[i] = xs[1], ys[1]
        end
        return rx, ry, 0
    end
    local seg = 2
    for i = 1, n do
        local target = total * (i - 1) / (n - 1)
        while seg < count and cum[seg] < target do
            seg = seg + 1
        end
        local span = cum[seg] - cum[seg - 1]
        local f = span > 0 and (target - cum[seg - 1]) / span or 0
        rx[i] = xs[seg - 1] + (xs[seg] - xs[seg - 1]) * f
        ry[i] = ys[seg - 1] + (ys[seg] - ys[seg - 1]) * f
    end
    return rx, ry, total
end

local function lettersNear(keys, x, y, radius)
    local set = {}
    for letter, c in pairs(keys) do
        if dist(x, y, c.x, c.y) <= radius then
            set[letter] = true
        end
    end
    return set
end

-- Scores one indexed word against a path resampled to N points (px, py).
function Matcher:_score(e, px, py)
    local kw, keys = self.key_w, self.keys
    local letters = {}
    for ch in e[E_LETTERS]:gmatch(UTF8_CHAR) do
        letters[#letters + 1] = ch
    end
    local tx, ty = {}, {}
    for i = 1, #letters do
        local c = keys[letters[i]]
        tx[i], ty[i] = c.x, c.y
    end
    local rx, ry = resample(tx, ty, N)
    local loc = 0
    for i = 1, N do
        loc = loc + dist(px[i], py[i], rx[i], ry[i])
    end
    loc = loc / N / kw
    local cover = 0
    for i = 1, #letters do
        local c = keys[letters[i]]
        local dmin = math.huge
        for j = 1, N do
            local d = dist(px[j], py[j], c.x, c.y)
            if d < dmin then
                dmin = d
            end
        end
        local miss = dmin / kw - self.params.cover_slack
        if miss > 0 then
            cover = cover + miss * miss
        end
    end
    cover = cover / #letters
    return {
        word = e[E_WORD],
        score = loc + self.params.w_cover * cover + self.params.w_freq * e[E_FREQ],
        loc = loc,
        cover = cover,
        freq = e[E_FREQ],
    }
end

--- Scores `word` against a path regardless of pruning, for debugging. Returns nil if it isn't indexed.
function Matcher:explain(points, word)
    local xs, ys = {}, {}
    for i, p in ipairs(points) do
        xs[i], ys[i] = p.x, p.y
    end
    local px, py = resample(xs, ys, N)
    for _, list in pairs(self.by_first) do
        for _, e in ipairs(list) do
            if e[E_WORD] == word then
                local r = self:_score(e, px, py)
                local f, l = points[1], points[#points]
                local cf, cl = self.keys[e[E_LETTERS]:match(UTF8_CHAR)], self.keys[e[E_LAST]]
                r.start_dist = dist(f.x, f.y, cf.x, cf.y) / self.key_w
                r.end_dist = dist(l.x, l.y, cl.x, cl.y) / self.key_w
                return r
            end
        end
    end
end

--[[--
Returns up to `limit` candidates for a path, best first.

@tparam table points array of {x=, y=}
@int[opt=4] limit
@treturn table array of {word=, score=, loc=, cover=, freq=}
--]]
function Matcher:match(points, limit)
    limit = limit or 4
    if not self.by_first or #points < 2 then
        return {}
    end
    local kw, keys = self.key_w, self.keys
    local xs, ys = {}, {}
    for i, p in ipairs(points) do
        xs[i], ys[i] = p.x, p.y
    end
    local px, py = resample(xs, ys, N)
    local first = points[1]
    local last = points[#points]
    local starts = lettersNear(keys, first.x, first.y, self.params.start_radius * kw)
    local ends = lettersNear(keys, last.x, last.y, self.params.end_radius * kw)

    local scored = {}
    for letter in pairs(starts) do
        for _, e in ipairs(self.by_first[letter] or {}) do
            if ends[e[E_LAST]] then
                scored[#scored + 1] = self:_score(e, px, py)
            end
        end
    end
    table.sort(scored, function(a, b) return a.score < b.score end)
    local out = {}
    for i = 1, math.min(limit, #scored) do
        out[i] = scored[i]
    end
    return out
end

return Matcher
