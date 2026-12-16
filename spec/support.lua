-- Shared helpers for the matcher tests and evaluation: key geometry, synthetic paths.
package.path = "./?.lua;./spec/?.lua;" .. package.path
local Matcher = require("matcher")

local M = {}

M.kobo = dofile("spec/fixtures/kobo_en_2026-12-15.lua")

--- Key centres and key width from an array of {k, x, y, w, h}.
function M.keysFromRects(rects)
    local keys, kw = {}, nil
    for _, r in ipairs(rects) do
        keys[r.k] = { x = r.x + r.w / 2, y = r.y + r.h / 2 }
        kw = kw or r.w
    end
    return keys, kw
end

--- Kobo geometry for the en layout, and for the es layout (ñ after l, where en has ",").
function M.layouts()
    local en, kw = M.keysFromRects(M.kobo.key_rects)
    local es = {}
    for k, c in pairs(en) do
        es[k] = c
    end
    es["ñ"] = { x = en.l.x + (en.l.x - en.k.x), y = en.l.y }
    return { en = en, es = es }, kw
end

--- Kobo fixture paths with points as {x=, y=}.
function M.koboPaths()
    local out = {}
    for _, p in ipairs(M.kobo.paths) do
        local pts = {}
        for i, xy in ipairs(p.points) do
            pts[i] = { x = xy[1], y = xy[2] }
        end
        out[#out + 1] = { word = p.word, points = pts }
    end
    return out
end

--- Park-Miller RNG: deterministic under Lua 5.1 and LuaJIT.
function M.rng(seed)
    local s = seed
    local r = {}
    function r.uniform()
        s = (s * 16807) % 2147483647
        return s / 2147483647
    end
    function r.gauss()
        local u1, u2 = math.max(r.uniform(), 1e-12), r.uniform()
        return math.sqrt(-2 * math.log(u1)) * math.cos(2 * math.pi * u2)
    end
    return r
end

--[[--
A synthetic swipe for `word`: each letter's key centre plus Gaussian noise (sigma
in key widths), some letters pulled up to 0.4 key widths toward the previous one (turning early),
corners cut by Chaikin smoothing, sampled every `step` px.
--]]
function M.synthPath(word, keys, kw, rng, opts)
    opts = opts or {}
    local sigma = opts.sigma or 0.10
    local early = opts.early or 0.15
    local step = opts.step or 18
    local cut = opts.cut or 0.10
    local passes = opts.passes or 1
    local letters = Matcher.keyLetters(word, keys)
    if not letters or #letters < 2 then
        return nil
    end
    local xs, ys = {}, {}
    for i, l in ipairs(letters) do
        local c = keys[l]
        local x, y = c.x + rng.gauss() * sigma * kw, c.y + rng.gauss() * sigma * kw
        if i > 1 and i < #letters and rng.uniform() < early then
            local dx, dy = xs[i - 1] - x, ys[i - 1] - y
            local f = math.min(0.4, 0.4 * kw / math.max(math.sqrt(dx * dx + dy * dy), 1))
            x, y = x + dx * f, y + dy * f
        end
        xs[i], ys[i] = x, y
    end
    for _ = 1, passes do
        local nx, ny = { xs[1] }, { ys[1] }
        for i = 1, #xs - 1 do
            nx[#nx + 1] = (1 - cut) * xs[i] + cut * xs[i + 1]
            ny[#ny + 1] = (1 - cut) * ys[i] + cut * ys[i + 1]
            nx[#nx + 1] = cut * xs[i] + (1 - cut) * xs[i + 1]
            ny[#ny + 1] = cut * ys[i] + (1 - cut) * ys[i + 1]
        end
        nx[#nx + 1], ny[#ny + 1] = xs[#xs], ys[#ys]
        xs, ys = nx, ny
    end
    local pts = { { x = xs[1], y = ys[1] } }
    local carry = 0
    for i = 2, #xs do
        local dx, dy = xs[i] - xs[i - 1], ys[i] - ys[i - 1]
        local len = math.sqrt(dx * dx + dy * dy)
        local t = step - carry
        while t <= len do
            pts[#pts + 1] = { x = xs[i - 1] + dx * t / len + rng.gauss() * 2, y = ys[i - 1] + dy * t / len + rng.gauss() * 2 }
            t = t + step
        end
        carry = len - (t - step)
    end
    pts[#pts + 1] = { x = xs[#xs], y = ys[#ys] }
    return pts
end

--- A deterministic sample of words from a word list: n1 from ranks 1..3000, n2 from 3001..20000.
function M.sampleWords(words, keys, rng, n1, n2)
    local out = {}
    local function pick(lo, hi, n)
        local got = 0
        while got < n do
            local w = words[lo + math.floor(rng.uniform() * (hi - lo + 1))][1]
            local letters = Matcher.keyLetters(w, keys)
            if letters and #letters >= 2 then
                out[#out + 1] = w
                got = got + 1
            end
        end
    end
    pick(1, 3000, n1)
    pick(3001, math.min(20000, #words), n2)
    return out
end

--- A deterministic sample of n words drawn in proportion to their counts, as in running text.
function M.sampleTokens(words, keys, rng, n)
    local cum, total = {}, 0
    for i, w in ipairs(words) do
        total = total + w[2]
        cum[i] = total
    end
    local out = {}
    while #out < n do
        local target = rng.uniform() * total
        local lo, hi = 1, #cum
        while lo < hi do
            local mid = math.floor((lo + hi) / 2)
            if cum[mid] < target then lo = mid + 1 else hi = mid end
        end
        local w = words[lo][1]
        local letters = Matcher.keyLetters(w, keys)
        if letters and #letters >= 2 then
            out[#out + 1] = w
        end
    end
    return out
end

return M
