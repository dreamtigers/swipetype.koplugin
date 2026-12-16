--[[--
Swipe typing for KOReader's on-screen keyboard (spike: path capture only).

While capture is on, drags that start on a letter key and reach another letter
key are taken over at the keyboard level. On release, the path is logged,
appended as one JSON line to `swipetype-paths.jsonl` in the data directory,
and the keys crossed are shown in a toast.

Taps and holds are left to the keyboard. Alternate-character swipes on letter
keys are off while capture is on: a short swipe that stays on its start key
types that key. Swipes on other keys (backspace, globe) are left to the keyboard.

@module koplugin.swipetype
--]]

local DataStorage = require("datastorage")
local Device = require("device")
local JSON = require("json")
local Notification = require("ui/widget/notification")
local VirtualKeyboard = require("ui/widget/virtualkeyboard")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local ffi = require("ffi")
local logger = require("logger")
local time = require("ui/time")
local Tracker = require("swipepath")
local _ = require("gettext")
local C = ffi.C
require("ffi/posix_h")

local SETTING = "swipetype_capture_enabled"
local LOG_FILE = DataStorage:getDataDir() .. "/swipetype-paths.jsonl"
-- Fraction of a key's width/height excluded on each side of its core.
local CORE_INSET = 0.25
-- Releases that VirtualKey turns into alternate characters (via onSwipeKey).
local ALT_SWIPE_GESTURES = {
    swipe = true,
    multiswipe = true,
}
-- Labels of VirtualKeys that do something other than type a character.
local COMMAND_LABELS = {
    [""] = true, -- backspace
    ["←"] = true,
    ["→"] = true,
    ["↑"] = true,
    ["↓"] = true,
}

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

local tracker = Tracker:new(function() end)
local session = {} -- per-path context the tracker doesn't hold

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

local function onKeyboardGesture(keyboard, ges)
    local kind = ges.ges
    if kind == "touch" then
        local resolve = makeResolver(keyboard)
        tracker:setResolver(resolve)
        local key = resolve(ges.pos.x, ges.pos.y)
        session.start_vk = key and key.vk
        session.key_w = key and key.w
        session.key_h = key and key.h
        session.key_rects = key and key.letter and letterKeyRects(keyboard)
    elseif not tracker:isActive() then
        return false
    end

    -- swipe & multiswipe carry the start point in pos and the lift point in end_pos.
    local pos = ges.end_pos or ges.pos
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
        x = pos and pos.x,
        y = pos and pos.y,
        t_us = ges.time and time.to_us(ges.time) or 0,
        lag_us = lag_us,
        direction = ges.direction,
    }
    if record then
        -- Alternate-character swipes are off on letter keys: a swipe that isn't a
        -- swipe-typed path types its start key, like a tap.
        local tap_start_key = not record.claimed and ALT_SWIPE_GESTURES[record.end_ges] and session.start_vk
        record.action = record.claimed and "claimed" or tap_start_key and "tap_start_key" or "passed"
        writeRecord(record)
        if record.claimed then
            Notification:notify(record.keys_str, Notification.SOURCE_ALWAYS_SHOW)
        elseif tap_start_key then
            session.start_vk:onTapSelect()
            consume = true
        end
        session.start_vk = nil
    end
    return consume
end

-- Patch once per KOReader session: the class is shared by every keyboard instance.
-- WidgetContainer:handleEvent propagates to children (the keys) before the keyboard
-- itself, so the keyboard-level view of each gesture happens here.
if not VirtualKeyboard._swipetype_orig_handleEvent then
    VirtualKeyboard._swipetype_orig_handleEvent = VirtualKeyboard.handleEvent
    VirtualKeyboard.handleEvent = function(self, event)
        if event.handler == "onGesture" and G_reader_settings:isTrue(SETTING) then
            local ok, consume = pcall(onKeyboardGesture, self, event.args[1])
            if not ok then
                logger.warn("SwipeType: gesture handler failed:", consume)
                tracker:reset()
            elseif consume then
                return true
            end
        end
        return VirtualKeyboard._swipetype_orig_handleEvent(self, event)
    end
end

local SwipeType = WidgetContainer:extend{
    name = "swipetype",
    is_doc_only = false,
}

function SwipeType:init()
    self.ui.menu:registerToMainMenu(self)
end

function SwipeType:addToMainMenu(menu_items)
    menu_items.swipetype = {
        text = _("Swipe typing: capture paths"),
        sorting_hint = "device",
        help_text = _("Records drags across letter keys of the on-screen keyboard to swipetype-paths.jsonl in the KOReader data directory."),
        checked_func = function()
            return G_reader_settings:isTrue(SETTING)
        end,
        callback = function()
            G_reader_settings:flipNilOrFalse(SETTING)
            tracker:reset()
        end,
    }
end

return SwipeType
