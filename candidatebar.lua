--[[--
A row of word candidates drawn just above the on-screen keyboard.

It is a toast, so UIManager draws it on top and never lets it stop input. It
handles no gestures itself: the keyboard wrapper in main.lua asks `wordAt`
whether a tap landed on it.

@module candidatebar
--]]

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local LineWidget = require("ui/widget/linewidget")
local Size = require("ui/size")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local Screen = Device.screen

local CandidateBar = WidgetContainer:extend{
    toast = true,
    words = nil, -- array of strings; the first is the one typed
    keyboard = nil, -- the VirtualKeyboard it sits above
}

function CandidateBar:init()
    local kb = self.keyboard
    -- Showing or closing a widget sets Input's tap settings from it: keep the keyboard's.
    self.disable_double_tap = kb.disable_double_tap
    self.tap_interval_override = kb.tap_interval_override

    local width = Screen:getWidth()
    local height = Screen:scaleBySize(44)
    local n = #self.words
    local border, line = Size.border.thin, Size.line.medium
    local inner_w = width - 2 * border
    local cell_w = math.floor((inner_w - (n - 1) * line) / n)
    local face = Font:getFace("infont", 20)
    local row = HorizontalGroup:new{ allow_mirroring = false }
    self.cells = {}
    for i, word in ipairs(self.words) do
        local w = (i == n) and (inner_w - (cell_w + line) * (n - 1)) or cell_w
        table.insert(row, CenterContainer:new{
            dimen = Geom:new{ w = w, h = height },
            TextWidget:new{
                text = word,
                face = face,
                bold = i == 1,
                max_width = w - 2 * Size.padding.default,
            },
        })
        if i < n then
            table.insert(row, LineWidget:new{
                dimen = Geom:new{ w = line, h = height },
                background = Blitbuffer.COLOR_DARK_GRAY,
            })
        end
        self.cells[i] = { x = border + (i - 1) * (cell_w + line), w = w }
    end
    self.dimen = Geom:new{
        x = 0,
        -- The keyboard is bottom-aligned on the screen.
        y = Screen:getHeight() - kb.dimen.h - height - 2 * border,
        w = width,
        h = height + 2 * border,
    }
    self[1] = FrameContainer:new{
        background = Blitbuffer.COLOR_WHITE,
        bordersize = border,
        margin = 0,
        padding = 0,
        row,
    }
end

--- Shows the bar.
function CandidateBar:show()
    -- WidgetContainer:paintTo offsets by self.dimen, so the window itself stays at 0, 0.
    UIManager:show(self, "ui", self.dimen)
end

--- Closes the bar.
function CandidateBar:close()
    UIManager:close(self, "ui", self.dimen)
end

--- True when (x, y) is on the bar.
function CandidateBar:contains(x, y)
    local d = self.dimen
    return x >= d.x and x < d.x + d.w and y >= d.y and y < d.y + d.h
end

--- Index of the word under (x, y), or nil.
function CandidateBar:wordAt(x, y)
    if not self:contains(x, y) then
        return nil
    end
    for i, c in ipairs(self.cells) do
        if x >= c.x and x < c.x + c.w then
            return i
        end
    end
end

return CandidateBar
