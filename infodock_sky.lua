--[[--
Sun / moon arc for Infodock.

The sun rises at the left end of the arc at sunrise and reaches the right end at
sunset, moving along it by the share of daylight that has passed. After sunset the
moon, drawn in its current phase, crosses the same arc until the next sunrise.
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local Geom = require("ui/geometry")
local Widget = require("ui/widget/widget")

local BLACK = Blitbuffer.COLOR_BLACK
local DARK = Blitbuffer.COLOR_DARK_GRAY
local LIGHT = Blitbuffer.COLOR_GRAY_D or Blitbuffer.COLOR_LIGHT_GRAY

local SkyArc = Widget:extend{
    width = 400,
    height = 200,
    fraction = 0,      -- 0 at the start of the arc, 1 at the end
    body = nil,        -- TextWidget drawn at the current position (sun or moon glyph)
    left_label = nil,  -- TextWidget under the left end
    right_label = nil, -- TextWidget under the right end
    center_label = nil,-- TextWidget centred under the arc
    dot = 3,           -- dot size of the arc line, in px
}

function SkyArc:getSize()
    return Geom:new{ w = self.width, h = self.height }
end

local function labelHeight(w)
    return w and w:getSize().h or 0
end

function SkyArc:geometry()
    local label_h = math.max(labelHeight(self.left_label), labelHeight(self.right_label), labelHeight(self.center_label))
    local body_h = self.body and self.body:getSize().h or 0
    local base_y = self.height - label_h - math.floor(self.dot * 3) -- horizon line
    local margin_x = math.floor(body_h * 0.6)
    local x0, x1 = margin_x, self.width - margin_x
    local peak = math.max(10, base_y - math.floor(body_h * 0.55)) -- room for the body at the top
    return x0, x1, base_y, peak, label_h
end

function SkyArc:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.width, h = self.height }
    local x0, x1, base_y, peak = self:geometry()
    local f = math.max(0, math.min(1, self.fraction or 0))
    local d = self.dot

    -- Horizon
    bb:paintRect(x, y + base_y, self.width, math.max(1, math.floor(d / 2)), DARK)

    -- Arc: solid where the body has travelled, dotted ahead of it.
    local steps = math.floor((x1 - x0) / d)
    for i = 0, steps do
        local t = i / steps
        local px = x0 + t * (x1 - x0)
        local py = base_y - peak * math.sin(math.pi * t)
        if t <= f then
            bb:paintRect(x + math.floor(px - d / 2), y + math.floor(py - d / 2), d, d, BLACK)
        elseif i % 3 == 0 then
            bb:paintRect(x + math.floor(px - d / 2), y + math.floor(py - d / 2), d, d, LIGHT)
        end
    end

    -- End ticks
    for __, ex in ipairs({ x0, x1 }) do
        bb:paintRect(x + math.floor(ex - d / 2), y + base_y - d * 2, d, d * 4, DARK)
    end

    -- Body (sun or moon), on a white disc so the arc doesn't cut through it.
    if self.body then
        local bs = self.body:getSize()
        local px = x0 + f * (x1 - x0)
        local py = base_y - peak * math.sin(math.pi * f)
        local r = math.floor(math.max(bs.w, bs.h) * 0.42)
        bb:paintCircle(x + math.floor(px), y + math.floor(py), r, Blitbuffer.COLOR_WHITE)
        self.body:paintTo(bb, x + math.floor(px - bs.w / 2), y + math.floor(py - bs.h / 2))
    end

    -- Labels under the horizon
    local label_y = y + base_y + d * 3
    if self.left_label then
        self.left_label:paintTo(bb, x, label_y)
    end
    if self.right_label then
        self.right_label:paintTo(bb, x + self.width - self.right_label:getSize().w, label_y)
    end
    if self.center_label then
        self.center_label:paintTo(bb, x + math.floor((self.width - self.center_label:getSize().w) / 2), label_y)
    end
end

function SkyArc:free()
    for __, w in ipairs({ self.body, self.left_label, self.right_label, self.center_label }) do
        if w and w.free then w:free() end
    end
end

return SkyArc
