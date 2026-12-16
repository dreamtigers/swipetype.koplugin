-- Scores the matcher on the Kobo fixture and on synthetic paths.
-- Run from the repo root: luajit spec/eval_matcher.lua [-v] [--check]   (or lua5.1)
--   -v       list every word that isn't the first candidate
--   --check  exit 1 if a score falls below its floor in FLOORS
package.path = "./?.lua;./spec/?.lua;" .. package.path
local Matcher = require("matcher")
local S = require("support")

local verbose, check = false, false
for _, a in ipairs(arg or {}) do
    if a == "-v" then verbose = true elseif a == "--check" then check = true end
end

-- Minimum {top1, top4} per set. The Kobo set includes "plugin", which isn't in the word list.
local FLOORS = {
    kobo = { 0.84, 0.94 },
    en = { 0.85, 0.97 },
    es = { 0.80, 0.97 },
}
local layouts, kw = S.layouts()

local function rank(cands, word)
    for i, c in ipairs(cands) do
        if c.word == word then
            return i
        end
    end
end

local function score(name, matcher, cases)
    local top1, top4, t = 0, 0, 0
    for _, case in ipairs(cases) do
        local t0 = os.clock()
        local cands = matcher:match(case.points, 4)
        t = t + os.clock() - t0
        local r = rank(cands, case.word)
        if r == 1 then top1 = top1 + 1 end
        if r then top4 = top4 + 1 end
        if verbose and r ~= 1 then
            local got = {}
            for _, c in ipairs(cands) do
                got[#got + 1] = string.format("%s(%.2f)", c.word, c.score)
            end
            print(string.format("  %-12s rank %-4s %s", case.word, tostring(r), table.concat(got, " ")))
        end
    end
    print(string.format("%-14s n=%-4d top1 %5.1f%%  top4 %5.1f%%  %.1f ms/match",
        name, #cases, 100 * top1 / #cases, 100 * top4 / #cases, 1000 * t / #cases))
    return top1 / #cases, top4 / #cases
end

local results = {}
for _, lang in ipairs({ "en", "es" }) do
    local t0 = os.clock()
    local words = assert(Matcher.loadWords("dict/" .. lang .. ".txt"))
    local m = Matcher:new(words)
    m:setLayout(layouts[lang], kw)
    print(string.format("%s: %d words, load + index %.0f ms", lang, #words, 1000 * (os.clock() - t0)))
    if lang == "en" then
        results.kobo = { score("kobo en", m, S.koboPaths()) }
    end
    local rng = S.rng(lang == "en" and 1234 or 5678)
    local cases = {}
    for _, w in ipairs(S.sampleWords(words, layouts[lang], rng, 150, 50)) do
        cases[#cases + 1] = { word = w, points = S.synthPath(w, layouts[lang], kw, rng) }
    end
    results[lang] = { score("synthetic " .. lang, m, cases) }
end
if check then
    local ok = true
    for name, floor in pairs(FLOORS) do
        local r = results[name]
        if r[1] < floor[1] or r[2] < floor[2] then
            print(string.format("below floor: %s top1 %.3f (min %.2f) top4 %.3f (min %.2f)", name, r[1], floor[1], r[2], floor[2]))
            ok = false
        end
    end
    os.exit(ok and 0 or 1)
end
return results
