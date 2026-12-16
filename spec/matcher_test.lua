-- Tests for matcher.lua. Run from the repo root: lua5.1 spec/matcher_test.lua
package.path = "./?.lua;./spec/?.lua;" .. package.path
local Matcher = require("matcher")
local S = require("support")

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

local layouts, kw = S.layouts()

-- A straight polyline through the given letters' key centres, sampled every 15 px.
local function pathThrough(letters, keys)
    local pts = {}
    for i = 1, #letters - 1 do
        local a, b = keys[letters[i]], keys[letters[i + 1]]
        local len = math.sqrt((b.x - a.x) ^ 2 + (b.y - a.y) ^ 2)
        local n = math.max(1, math.floor(len / 15))
        for j = 0, n - 1 do
            pts[#pts + 1] = { x = a.x + (b.x - a.x) * j / n, y = a.y + (b.y - a.y) * j / n }
        end
    end
    local last = keys[letters[#letters]]
    pts[#pts + 1] = { x = last.x, y = last.y }
    return pts
end

local function words(list)
    local out = {}
    for i, w in ipairs(list) do
        out[i] = { w, 1000 - i }
    end
    return out
end

test("keyLetters folds case, accents and apostrophes, and collapses repeats", function()
    eq(table.concat(Matcher.keyLetters("Está", layouts.es), ""), "esta", "Está")
    eq(table.concat(Matcher.keyLetters("don't", layouts.en), ""), "dont", "don't")
    eq(table.concat(Matcher.keyLetters("hello", layouts.en), ""), "helo", "hello")
    eq(table.concat(Matcher.keyLetters("Ñandú", layouts.es), ""), "ñandu", "ñ with its own key")
    eq(table.concat(Matcher.keyLetters("año", layouts.en), ""), "ano", "ñ without a key")
    eq(Matcher.keyLetters("naïve€", layouts.en), nil, "letter without a key")
end)

test("a path through a word's keys ranks that word first", function()
    local m = Matcher:new(words({ "hello", "help", "hollow", "jello", "world", "word" }))
    m:setLayout(layouts.en, kw)
    eq(m:match(pathThrough({ "h", "e", "l", "o" }, layouts.en), 4)[1].word, "hello", "hello")
    eq(m:match(pathThrough({ "w", "o", "r", "l", "d" }, layouts.en), 4)[1].word, "world", "world")
end)

test("words that share a path are ordered by frequency", function()
    local m = Matcher:new({ { "esta", 1051900 }, { "está", 2433246 }, { "ésta", 48338 } })
    m:setLayout(layouts.es, kw)
    local c = m:match(pathThrough({ "e", "s", "t", "a" }, layouts.es), 4)
    eq(#c, 3, "candidates")
    eq(c[1].word, "está", "first")
    eq(c[2].word, "esta", "second")
    eq(c[3].word, "ésta", "third")
end)

test("words whose first or last key is far from the path's ends are pruned", function()
    local m = Matcher:new(words({ "hello", "pillow" }))
    m:setLayout(layouts.en, kw)
    local c = m:match(pathThrough({ "h", "e", "l", "o" }, layouts.en), 4)
    eq(#c, 1, "candidates")
end)

test("limit caps the number of candidates", function()
    local m = Matcher:new({ { "esta", 3 }, { "está", 2 }, { "ésta", 1 } })
    m:setLayout(layouts.es, kw)
    eq(#m:match(pathThrough({ "e", "s", "t", "a" }, layouts.es), 2), 2, "candidates")
end)

test("a path with fewer than two points matches nothing", function()
    local m = Matcher:new(words({ "hello" }))
    m:setLayout(layouts.en, kw)
    eq(#m:match({ { x = 1, y = 1 } }, 4), 0, "candidates")
end)

test("setLayout keeps the index when only key positions change", function()
    local m = Matcher:new(words({ "hello", "help" }))
    m:setLayout(layouts.en, kw)
    local index = m.by_first
    local moved = {}
    for letter, c in pairs(layouts.en) do
        moved[letter] = { x = c.x + 10, y = c.y + 20 }
    end
    m:setLayout(moved, kw)
    eq(m.by_first, index, "index reused")
    eq(m.keys, moved, "positions updated")
    eq(m:match(pathThrough({ "h", "e", "l", "o" }, moved), 4)[1].word, "hello", "match on moved keys")
    m:setLayout(layouts.es, kw)
    eq(m.by_first ~= index, true, "index rebuilt for a different letter set")
end)

test("upper and lower handle accented letters", function()
    eq(Matcher.upper("ñ"), "Ñ", "upper ñ")
    eq(Matcher.upper("é"), "É", "upper é")
    eq(Matcher.upper("a"), "A", "upper a")
    eq(Matcher.lower("Ü"), "ü", "lower Ü")
    eq(Matcher.lower("Q"), "q", "lower Q")
end)

test("loadWords reads word<TAB>count lines", function()
    local path = os.tmpname()
    local f = assert(io.open(path, "w"))
    f:write("the\t100\nI'm\t50\nbad line\n")
    f:close()
    local list = Matcher.loadWords(path)
    os.remove(path)
    eq(#list, 2, "entries")
    eq(list[2][1], "I'm", "word")
    eq(list[2][2], 50, "count")
end)

print(string.format("%d/%d passed", count - failures, count))
os.exit(failures == 0 and 0 or 1)
