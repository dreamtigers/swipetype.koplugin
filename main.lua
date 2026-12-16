--[[--
Swipe typing for KOReader's on-screen keyboard.

While swipe typing is on and the keyboard shows the base or shift layer of a
layout with a word list (`en`, `es`), drags that start on a letter key and reach
another letter key are taken over at the keyboard level. On release, the path
is matched against the word list: the best word is typed, and up to four
candidates appear in a bar above the keyboard. Tapping a candidate replaces the
typed word. Backspace right after a swiped word deletes the whole word.

Taps and holds are left to the keyboard. Alternate-character swipes on letter
keys are off while swipe typing is on: a short swipe that stays on its start
key types that key. Swipes on other keys (backspace, globe) are left to the
keyboard, as is everything on other layouts and layers.

@module koplugin.swipetype
--]]

local CandidateBar = require("candidatebar")
local DataStorage = require("datastorage")
local Device = require("device")
local JSON = require("json")
local Matcher = require("matcher")
local Notification = require("ui/widget/notification")
local Tracker = require("swipepath")
local UIManager = require("ui/uimanager")
local VirtualKeyboard = require("ui/widget/virtualkeyboard")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffi = require("ffi")
local logger = require("logger")
local time = require("ui/time")
local _ = require("gettext")
local C = ffi.C
require("ffi/posix_h")

local SwipeType = WidgetContainer:extend{
    name = "swipetype",
    is_doc_only = false,
}

local SETTING_ENABLED = "swipetype_enabled"
local SETTING_SAVE_PATHS = "swipetype_save_paths"
local LOG_FILE = DataStorage:getDataDir() .. "/swipetype-paths.jsonl"
local CANDIDATES = 4
-- Fraction of a key's width/height excluded on each side of its core.
local CORE_INSET = 0.25
-- Word list per keyboard layout language.
local WORD_LISTS = {
    en = "en",
    es = "es",
}
-- Releases that VirtualKey turns into alternate characters (via onSwipeKey).
local ALT_SWIPE_GESTURES = {
    swipe = true,
    multiswipe = true,
}
local BACKSPACE_LABEL = "\238\157\173" -- U+E76D
-- Labels of VirtualKeys that do something other than type a character.
local COMMAND_LABELS = {
    [BACKSPACE_LABEL] = true,
    ["←"] = true,
    ["→"] = true,
    ["↑"] = true,
    ["↓"] = true,
}
-- A swiped word typed right after one of these gets no leading space.
local NO_SPACE_AFTER = {
    ["("] = true, ["["] = true, ["{"] = true, ["¿"] = true, ["¡"] = true,
    ['"'] = true, ["'"] = true, ["«"] = true, ["“"] = true, ["‘"] = true,
    ["/"] = true, ["-"] = true, ["@"] = true, ["#"] = true,
}

local function isEnabled()
    return G_reader_settings:nilOrTrue(SETTING_ENABLED)
end

local function isLetterKey(vk)
    local kb = vk.keyboard
    local key, label = vk.key, vk.label
    if kb.symbolmode or type(key) ~= "string" or COMMAND_LABELS[label] then
        return false
    end
    if kb.shiftmode_keys[label] or kb.shiftmode_keys[key] or kb.symbolmode_keys[label]
        or kb.utf8mode_keys[label] or kb.umlautmode_keys[label] then
        return false
    end
    -- Exactly one UTF-8 character.
    if not key:match("^[\1-\127\194-\244][\128-\191]*$") then
        return false
    end
    if #key == 1 then
        return key:match("^%a$") ~= nil
    end
    return true
end

local function inRect(x, y, r, inset_x, inset_y)
    inset_x, inset_y = inset_x or 0, inset_y or 0
    return x >= r.x + inset_x and x < r.x + r.w - inset_x
       and y >= r.y + inset_y and y < r.y + r.h - inset_y
end

--- Resolver for `swipepath`: maps a screen point to the VirtualKey under it.
local function makeResolver(keyboard)
    return function(x, y)
        for _, row in ipairs(keyboard.layout or {}) do
            for _, vk in ipairs(row) do
                -- vk.dimen includes half the key padding on each side, so rects tile the keyboard.
                local hit = vk.dimen
                if hit and hit.x and inRect(x, y, hit) then
                    local face = vk[1] and vk[1].dimen or hit
                    return {
                        vk = vk,
                        label = vk.key or vk.label,
                        letter = isLetterKey(vk),
                        core = inRect(x, y, face, face.w * CORE_INSET, face.h * CORE_INSET),
                        w = face.w,
                        h = face.h,
                    }
                end
            end
        end
    end
end

--- Rects of the letter keys' hit areas, for offline analysis of the recorded paths.
local function letterKeyRects(keyboard)
    local rects = {}
    for _, row in ipairs(keyboard.layout or {}) do
        for _, vk in ipairs(row) do
            local d = vk.dimen
            if d and d.x and isLetterKey(vk) then
                table.insert(rects, { k = vk.key, x = d.x, y = d.y, w = d.w, h = d.h })
            end
        end
    end
    return rects
end

--- Centres of the letter keys' hit areas by lowercase letter, and their mean width; nil before the first paint.
local function letterKeyCentres(keyboard)
    local keys, w_sum, n = {}, 0, 0
    for _, row in ipairs(keyboard.layout or {}) do
        for _, vk in ipairs(row) do
            local d = vk.dimen
            if d and d.x and isLetterKey(vk) then
                keys[Matcher.lower(vk.key)] = { x = d.x + d.w / 2, y = d.y + d.h / 2 }
                w_sum, n = w_sum + d.w, n + 1
            end
        end
    end
    if n > 0 then
        return keys, w_sum / n
    end
end

--- Word list language of the current keyboard layout, or nil if it has none.
local function wordListLang()
    local layout = G_reader_settings:readSetting("keyboard_layout")
        or G_reader_settings:readSetting("language") or "en"
    return WORD_LISTS[layout:match("^%a+")]
end

--- True when the keyboard is on a layer that swipe-types.
local function onSwipeLayer(keyboard)
    return not keyboard.symbolmode and not keyboard.umlautmode
end

--- Current time on the clock the touch driver stamps events with, or nil if unknown.
local function nowOnInputClock()
    local gd = Device.input and Device.input.gesture_detector
    local clock = gd and gd:getClockSource()
    if clock == C.CLOCK_MONOTONIC then
        return time.monotonic()
    elseif clock == C.CLOCK_REALTIME then
        return time.realtime()
    elseif clock == C.CLOCK_BOOTTIME then
        return time.boottime()
    end
end

-- One matcher at a time: the word list of the current layout's language.
local loaded = { lang = nil, matcher = nil }

--- The matcher for the keyboard's layout, with its key geometry set; nil if there is none.
local function matcherFor(keyboard)
    local lang = wordListLang()
    if not lang then
        return nil
    end
    if loaded.lang ~= lang then
        local t0 = time.monotonic()
        local words, err = Matcher.loadWords(SwipeType.path .. "/dict/" .. lang .. ".txt")
        if not words then
            logger.warn("SwipeType: cannot load word list", lang, err)
            return nil
        end
        loaded.lang, loaded.matcher = lang, Matcher:new(words)
        logger.info("SwipeType: loaded", #words, lang, "words in", time.to_ms(time.monotonic() - t0), "ms")
    end
    local keys, key_w = letterKeyCentres(keyboard)
    if not keys then
        return nil
    end
    local t0 = time.monotonic()
    local indexed = loaded.matcher.signature
    loaded.matcher:setLayout(keys, key_w)
    if loaded.matcher.signature ~= indexed then
        logger.info("SwipeType: indexed", lang, "words in", time.to_ms(time.monotonic() - t0), "ms")
    end
    return loaded.matcher
end

local function charCount(s)
    local n = 0
    for _ in Matcher.chars(s) do
        n = n + 1
    end
    return n
end

--- Applies the keyboard's shift state: one-shot shift capitalises the first letter, caps lock all.
local function applyCase(word, keyboard)
    if not keyboard.shiftmode then
        return word
    end
    local caps_lock = keyboard.release_shift == false
    local out = {}
    for ch in Matcher.chars(word) do
        out[#out + 1] = (caps_lock or #out == 0) and Matcher.upper(ch) or ch
    end
    return table.concat(out)
end

local tracker = Tracker:new(function() end)
local session = {} -- per-path context the tracker doesn't hold
local bar -- the CandidateBar on screen, if any
-- The last swiped word: { inputbox, word, charpos, words }.
local last

local function closeBar()
    if bar then
        bar:close()
        bar = nil
    end
end

--- True while the last swiped word is still just before the cursor, untouched.
local function lastIsIntact(keyboard)
    local box = keyboard.inputbox
    if not (last and box and last.inputbox == box and box.charpos == last.charpos and box.charlist) then
        return false
    end
    local n = charCount(last.word)
    if box.charpos - n < 1 then
        return false
    end
    return table.concat(box.charlist, "", box.charpos - n, box.charpos - 1) == last.word
end

local function deleteBeforeCursor(box, n)
    for _ = 1, n do
        box:delChar()
    end
end

--- Types the first of `words` and shows all of them in the candidate bar.
local function typeWord(keyboard, words)
    local box = keyboard.inputbox
    local prev = box.charlist and box.charlist[box.charpos - 1]
    local text = words[1]
    if prev and not prev:match("^%s$") and not NO_SPACE_AFTER[prev] then
        text = " " .. text
    end
    box:addChars(text)
    -- Same as a tapped letter: a one-shot shift turns off after one word.
    if keyboard.shiftmode and not keyboard.symbolmode and keyboard.release_shift then
        keyboard:setLayer("Shift")
    end
    last = { inputbox = box, word = words[1], charpos = box.charpos, words = words }
    closeBar()
    if #words > 1 then
        bar = CandidateBar:new{ words = words, keyboard = keyboard }
        bar:show()
    end
end

--- Replaces the last swiped word with candidate `index`.
local function replaceWord(keyboard, index)
    if not lastIsIntact(keyboard) then
        return
    end
    local word = last.words[index]
    if not word or word == last.word then
        return
    end
    local box = keyboard.inputbox
    deleteBeforeCursor(box, charCount(last.word))
    box:addChars(word)
    last.word, last.charpos = word, box.charpos
end

local function writeRecord(record)
    record.at = os.date("!%Y-%m-%dT%H:%M:%SZ")
    record.device = Device.model
    record.screen = { w = Device.screen:getWidth(), h = Device.screen:getHeight(), dpi = Device.screen:getDPI() }
    record.layout = G_reader_settings:readSetting("keyboard_layout")
    record.key_w = session.key_w
    record.key_h = session.key_h
    record.key_rects = session.key_rects
    record.koreader = require("version"):getCurrentRevision()

    local ok, line = pcall(JSON.encode, record)
    if not ok then
        logger.warn("SwipeType: cannot encode path:", line)
        return
    end
    logger.info("SwipeType: path", line)
    local f, err = io.open(LOG_FILE, "a")
    if not f then
        logger.warn("SwipeType: cannot open", LOG_FILE, err)
        return
    end
    f:write(line, "\n")
    f:close()
end

--- Handles the end of a claimed path: match, type, show candidates.
local function onSwipedWord(keyboard, record)
    local t0 = time.monotonic()
    local matcher = matcherFor(keyboard)
    local cands = matcher and matcher:match(record.points, CANDIDATES) or {}
    record.match_ms = time.to_ms(time.monotonic() - t0)
    record.candidates = {}
    local words = {}
    for i, c in ipairs(cands) do
        record.candidates[i] = c.word
        words[i] = applyCase(c.word, keyboard)
    end
    if #words > 0 then
        typeWord(keyboard, words)
    else
        Notification:notify(_("No matching word"), Notification.SOURCE_ALWAYS_SHOW)
    end
end

local function onKeyboardGesture(keyboard, ges)
    local kind = ges.ges
    local pos = ges.pos

    -- Taps on the candidate bar; any other gesture there is swallowed.
    if bar and pos and bar:contains(pos.x, pos.y) then
        if kind == "tap" then
            local index = bar:wordAt(pos.x, pos.y)
            closeBar()
            if index then
                replaceWord(keyboard, index)
            end
        end
        return true
    end

    if kind == "tap" or kind == "hold" or kind == "double_tap" then
        -- Backspace right after a swiped word deletes the whole word.
        if kind == "tap" and pos and lastIsIntact(keyboard) then
            local key = makeResolver(keyboard)(pos.x, pos.y)
            if key and key.vk.label == BACKSPACE_LABEL then
                closeBar()
                deleteBeforeCursor(keyboard.inputbox, charCount(last.word))
                last = nil
                return true
            end
        end
        closeBar()
    end

    if kind == "touch" then
        if not (wordListLang() and onSwipeLayer(keyboard)) then
            tracker:reset()
            return false
        end
        local resolve = makeResolver(keyboard)
        tracker:setResolver(resolve)
        local key = resolve(pos.x, pos.y)
        session.start_vk = key and key.vk
        session.key_w = key and key.w
        session.key_h = key and key.h
        session.key_rects = key and key.letter and G_reader_settings:isTrue(SETTING_SAVE_PATHS)
            and letterKeyRects(keyboard)
    elseif not tracker:isActive() then
        return false
    end

    -- swipe & multiswipe carry the start point in pos and the lift point in end_pos.
    local at = ges.end_pos or pos
    local lag_us
    local now = nowOnInputClock()
    if now and ges.time then
        lag_us = time.to_us(now - ges.time)
        if lag_us < 0 or lag_us > 10e6 then
            lag_us = nil
        end
    end

    local consume, record = tracker:feed{
        ges = kind,
        x = at and at.x,
        y = at and at.y,
        t_us = ges.time and time.to_us(ges.time) or 0,
        lag_us = lag_us,
        direction = ges.direction,
    }
    if record then
        -- Alternate-character swipes are off on letter keys: a swipe that isn't a
        -- swipe-typed path types its start key, like a tap.
        local tap_start_key = not record.claimed and ALT_SWIPE_GESTURES[record.end_ges] and session.start_vk
        record.action = record.claimed and "claimed" or tap_start_key and "tap_start_key" or "passed"
        closeBar()
        if record.claimed then
            onSwipedWord(keyboard, record)
        elseif tap_start_key then
            session.start_vk:onTapSelect()
            consume = true
        end
        session.start_vk = nil
        if G_reader_settings:isTrue(SETTING_SAVE_PATHS) then
            writeRecord(record)
        end
    end
    return consume
end

-- Patch once per KOReader session: the class is shared by every keyboard instance.
-- WidgetContainer:handleEvent propagates to children (the keys) before the keyboard
-- itself, so the keyboard-level view of each gesture happens here.
if not VirtualKeyboard._swipetype_orig_handleEvent then
    VirtualKeyboard._swipetype_orig_handleEvent = VirtualKeyboard.handleEvent
    VirtualKeyboard.handleEvent = function(self, event)
        if isEnabled() then
            if event.handler == "onGesture" then
                local ok, consume = pcall(onKeyboardGesture, self, event.args[1])
                if not ok then
                    logger.warn("SwipeType: gesture handler failed:", consume)
                    tracker:reset()
                elseif consume then
                    return true
                end
            elseif event.handler == "onShow" then
                -- Load the word list before the first swipe, once the keys have been painted.
                local keyboard = self
                UIManager:scheduleIn(1, function()
                    local ok, err = pcall(matcherFor, keyboard)
                    if not ok then
                        logger.warn("SwipeType: cannot prepare matcher:", err)
                    end
                end)
            elseif event.handler == "onCloseWidget" then
                closeBar()
                last = nil
                tracker:reset()
            end
        end
        return VirtualKeyboard._swipetype_orig_handleEvent(self, event)
    end
end

function SwipeType:init()
    -- Setting from the LYF-18 spike, superseded by SETTING_ENABLED.
    G_reader_settings:delSetting("swipetype_capture_enabled")
    self.ui.menu:registerToMainMenu(self)
end

function SwipeType:addToMainMenu(menu_items)
    menu_items.swipetype = {
        text = _("Swipe typing"),
        sorting_hint = "device",
        sub_item_table = {
            {
                text = _("Swipe typing"),
                help_text = _("Type a word by sliding a finger across its letters on the on-screen keyboard. Works with the English and Spanish keyboard layouts."),
                checked_func = isEnabled,
                callback = function()
                    G_reader_settings:flipNilOrTrue(SETTING_ENABLED)
                    closeBar()
                    last = nil
                    tracker:reset()
                end,
            },
            {
                text = _("Save swipe paths"),
                help_text = _("Appends every swipe to swipetype-paths.jsonl in the KOReader data directory, for debugging."),
                checked_func = function()
                    return G_reader_settings:isTrue(SETTING_SAVE_PATHS)
                end,
                callback = function()
                    G_reader_settings:flipNilOrFalse(SETTING_SAVE_PATHS)
                end,
            },
        },
    }
end

return SwipeType
