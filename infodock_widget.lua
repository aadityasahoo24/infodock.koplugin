--[[--
The full-screen Infodock view (drawn in landscape).
--]]--

local Blitbuffer = require("ffi/blitbuffer")
local CenterContainer = require("ui/widget/container/centercontainer")
local Device = require("device")
local Font = require("ui/font")
local FontList = require("fontlist")
local FrameContainer = require("ui/widget/container/framecontainer")
local Geom = require("ui/geometry")
local GestureRange = require("ui/gesturerange")
local HorizontalGroup = require("ui/widget/horizontalgroup")
local HorizontalSpan = require("ui/widget/horizontalspan")
local InputContainer = require("ui/widget/container/inputcontainer")
local LineWidget = require("ui/widget/linewidget")
local TextBoxWidget = require("ui/widget/textboxwidget")
local TextWidget = require("ui/widget/textwidget")
local UIManager = require("ui/uimanager")
local VerticalGroup = require("ui/widget/verticalgroup")
local VerticalSpan = require("ui/widget/verticalspan")
local lfs = require("libs/libkoreader-lfs")
local ImageWidget = require("ui/widget/imagewidget")
local OverlapGroup = require("ui/widget/overlapgroup")
local Data = require("infodock_data")
local ICS = require("infodock_ics")
local QUOTES = require("infodock_quotes")
local Screen = Device.screen
local _ = require("gettext")
local N_ = _.ngettext
local T = require("ffi/util").template

local BLACK = Blitbuffer.COLOR_BLACK
local DARK = Blitbuffer.COLOR_DARK_GRAY
local GRAY = Blitbuffer.COLOR_GRAY_9 or Blitbuffer.COLOR_GRAY
local WHITE = Blitbuffer.COLOR_WHITE

local function fontFile(preferred, fallback)
    if lfs.attributes(FontList.fontdir .. "/" .. preferred, "mode") == "file" then
        return preferred
    end
    return fallback
end

local FONTS = {
    serif = fontFile("Literata/Literata-Regular.ttf", "NotoSerif-Regular.ttf"),
    serif_bold = fontFile("Literata/Literata-Bold.ttf", "NotoSerif-Bold.ttf"),
    serif_italic = fontFile("Literata/Literata-Italic.ttf", "NotoSerif-Italic.ttf"),
    sans = "NotoSans-Regular.ttf",
    sans_bold = "NotoSans-Bold.ttf",
    icons = "nerdfonts/symbols.ttf",
}

local InfodockWidget = InputContainer:extend{
    name = "Infodock",
    covers_fullscreen = true,
    plugin = nil, -- owning plugin instance (settings, cache, callbacks)
}

function InfodockWidget:init()
    self.dimen = Geom:new{ x = 0, y = 0, w = Screen:getWidth(), h = Screen:getHeight() }
    self.ges_events = {
        Tap = { GestureRange:new{ ges = "tap", range = function() return self.dimen end } },
        Hold = { GestureRange:new{ ges = "hold", range = function() return self.dimen end } },
        Swipe = { GestureRange:new{ ges = "swipe", range = function() return self.dimen end } },
    }
    if Device:hasKeys() then
        self.key_events.Close = { { Device.input.group.Back } }
        self.key_events.Menu = { { "Menu" } }
    end
    self:build()
end

-- Font face from a target pixel size (KOReader scales sizes by screen size internally).
function InfodockWidget:face(name, px)
    local scale = Screen:scaleBySize(1000) / 1000
    return Font:getFace(FONTS[name], math.max(6, math.floor(px / scale + 0.5)))
end

function InfodockWidget:text(str, font, px, opts)
    opts = opts or {}
    return TextWidget:new{
        text = str,
        face = self:face(font, px),
        fgcolor = opts.color or BLACK,
        max_width = opts.max_width,
        padding = 0,
    }
end

function InfodockWidget:textbox(str, font, px, width, max_lines, opts)
    opts = opts or {}
    local tb = TextBoxWidget:new{
        text = str,
        face = self:face(font, px),
        width = width,
        fgcolor = opts.color or BLACK,
        alignment = opts.alignment or "left",
        line_height = opts.line_height or 0.2,
    }
    if max_lines and tb:getSize().h > tb:getLineHeight() * max_lines + 1 then
        tb:free()
        tb = TextBoxWidget:new{
            text = str,
            face = self:face(font, px),
            width = width,
            fgcolor = opts.color or BLACK,
            alignment = opts.alignment or "left",
            line_height = opts.line_height or 0.2,
            height = math.ceil(self:face(font, px).size * (1 + (opts.line_height or 0.2)) * max_lines) + 2,
            height_adjust = true,
            height_overflow_show_ellipsis = true,
        }
    end
    return tb
end

-- A box with a fixed size (FrameContainer's width/height don't constrain layout).
-- dy shifts the content up/down inside the box (used to trim a font's empty ascent).
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local FixedBox = WidgetContainer:extend{ w = 0, h = 0, dy = 0 }
function FixedBox:getSize()
    return Geom:new{ w = self.w, h = self.h }
end
function FixedBox:paintTo(bb, x, y)
    self.dimen = Geom:new{ x = x, y = y, w = self.w, h = self.h }
    if self[1] then self[1]:paintTo(bb, x, y + self.dy) end
end

local function box(w, h, widget, dy)
    return FixedBox:new{ w = math.floor(w), h = math.floor(h), dy = math.floor(dy or 0), widget }
end

local function hline(w, thick)
    return LineWidget:new{ dimen = Geom:new{ w = w, h = thick or 2 }, background = GRAY }
end

local function vline(h, thick)
    return LineWidget:new{ dimen = Geom:new{ w = thick or 2, h = h }, background = GRAY }
end

function InfodockWidget:formatTime(t)
    if G_reader_settings:isTrue("twelve_hour_clock") then
        local s = os.date("%I:%M", t):gsub("^0", "")
        return s, os.date("%p", t)
    end
    return os.date("%H:%M", t), nil
end

-- "HH:MM" (24h string from API) -> user's clock format
function InfodockWidget:formatHM(hm)
    if not hm then return "--" end
    local h, m = hm:match("(%d+):(%d+)")
    if not h then return hm end
    h = tonumber(h)
    if G_reader_settings:isTrue("twelve_hour_clock") then
        local suffix = h < 12 and "am" or "pm"
        h = h % 12
        if h == 0 then h = 12 end
        return string.format("%d:%s%s", h, m, suffix)
    end
    return string.format("%02d:%s", h, m)
end

function InfodockWidget:deg(v)
    if not v then return "--" end
    return string.format("%d°", math.floor(v + 0.5))
end

function InfodockWidget:sectionHeader(label, width, u)
    return VerticalGroup:new{
        align = "left",
        self:text(label, "sans_bold", 22 * u, { color = DARK }),
        VerticalSpan:new{ width = math.floor(6 * u) },
        hline(width, math.max(1, math.floor(2 * u))),
        VerticalSpan:new{ width = math.floor(10 * u) },
    }
end

-------------------------------------------------------------------------------
-- Left column: clock, date, agenda
-------------------------------------------------------------------------------

function InfodockWidget:buildLeft(w, h, u, now)
    local M = math.floor(36 * u)
    local inner = w - 2 * M
    local group = VerticalGroup:new{ align = "left" }

    -- Clock: as large as fits.
    local hm, ampm = self:formatTime(now)
    local clock_px = 330 * u
    local clock = self:text(hm, "serif", clock_px)
    local ampm_w = ampm and self:text(ampm, "sans_bold", 44 * u) or nil
    local avail = inner - (ampm_w and ampm_w:getSize().w + 12 * u or 0)
    if clock:getSize().w > avail then
        clock:free()
        clock_px = clock_px * avail / (clock:getSize().w + 1)
        clock = self:text(hm, "serif", clock_px)
    end
    -- Keep only the band where the digits are: [baseline - 0.74em, baseline + 0.04em].
    local clock_h = clock:getSize().h
    local em = clock.face.size
    local digits_top = clock._baseline_h - 0.74 * em
    local crop_bottom = clock_h - (clock._baseline_h + 0.04 * em)
    local clock_row = HorizontalGroup:new{ align = "top", clock }
    if ampm_w then
        -- AM/PM sits beside the top of the digits, like a watch face.
        table.insert(clock_row, HorizontalSpan:new{ width = math.floor(12 * u) })
        table.insert(clock_row, VerticalGroup:new{
            VerticalSpan:new{ width = math.floor(digits_top + 0.04 * em) },
            ampm_w,
        })
    end
    table.insert(group, box(inner, clock_h - digits_top - crop_bottom, clock_row, -digits_top))
    table.insert(group, VerticalSpan:new{ width = math.floor(24 * u) })

    -- Date
    local day_of_year, days_in_year, week = Data.dayOfYear(now)
    local date_line = os.date("%A, ", now) .. tostring(tonumber(os.date("%d", now))) .. os.date(" %B", now)
    table.insert(group, self:text(date_line, "serif_bold", 54 * u, { max_width = inner }))
    table.insert(group, VerticalSpan:new{ width = math.floor(6 * u) })
    table.insert(group, self:text(
        string.format("%s  ·  Day %d of %d  ·  Week %d", os.date("%Y", now), day_of_year, days_in_year, week),
        "sans", 26 * u, { color = DARK, max_width = inner }))
    table.insert(group, VerticalSpan:new{ width = math.floor(30 * u) })

    -- Agenda
    table.insert(group, self:sectionHeader("COMING UP", inner, u))
    local used = group:getSize().h
    group:resetLayout()
    local row_px = 31 * u
    local row_h = math.floor(row_px * 1.45)
    local max_rows = math.max(1, math.floor((h - 2 * M - used) / row_h))
    local rows = self:agendaRows(now, max_rows)
    local label_w = math.floor(150 * u)
    for __, r in ipairs(rows) do
        table.insert(group, box(inner, row_h, HorizontalGroup:new{
            align = "center",
            box(label_w, row_h, CenterContainer:new{
                dimen = Geom:new{ w = label_w, h = row_h },
                self:text(r.label, "sans_bold", row_px * 0.85, { max_width = label_w - 8 }),
            }),
            HorizontalSpan:new{ width = math.floor(14 * u) },
            CenterContainer:new{
                dimen = Geom:new{ w = inner - label_w - math.floor(14 * u), h = row_h },
                box(inner - label_w - math.floor(14 * u), math.floor(row_px * 1.2),
                    self:text(r.text, "sans", row_px, { max_width = inner - label_w - math.floor(14 * u),
                                                       color = r.dim and DARK or BLACK })),
            },
        }))
    end
    return box(w, h, FrameContainer:new{
        padding = M, padding_bottom = 0, bordersize = 0, background = WHITE, group,
    })
end

function InfodockWidget:agendaRows(now, max_rows)
    local rows = {}
    local cache = self.plugin.cache
    local today = os.date("*t", now)
    local function dayLabel(t)
        local d = os.date("*t", t)
        local diff = math.floor((os.time{ year = d.year, month = d.month, day = d.day, hour = 12 }
            - os.time{ year = today.year, month = today.month, day = today.day, hour = 12 }) / 86400 + 0.5)
        if diff == 0 then return _("Today"), true elseif diff == 1 then return _("Tomorrow") end
        return (os.date("%a %d", t):gsub(" 0", " "))
    end

    if cache.ics_text then
        local events = ICS.upcoming(cache.ics_text, 7, now)
        for __, ev in ipairs(events) do
            if #rows >= max_rows - 1 then break end
            local label
            if ev.all_day then
                label = dayLabel(ev.start)
            else
                local d, is_today = dayLabel(ev.start)
                label = is_today and self:formatHM(os.date("%H:%M", ev.start)) or d
            end
            local text = ev.summary
            if not ev.all_day and label ~= self:formatHM(os.date("%H:%M", ev.start)) then
                text = self:formatHM(os.date("%H:%M", ev.start)) .. "  " .. text
            end
            table.insert(rows, { label = label, text = text })
        end
    end

    for __, c in ipairs(Data.countdowns(self.plugin:getSetting("countdowns"), now)) do
        if #rows >= max_rows then break end
        if c.days <= 120 then
            local label = c.days == 0 and _("Today") or T(N_("1 day", "%1 days", c.days), c.days)
            local text = c.days == 0 and (c.name .. "!") or T(_("until %1"), c.name)
            table.insert(rows, { label = label, text = text })
        end
    end

    if #rows == 0 then
        local hint = self.plugin:getSetting("ics_url") ~= "" and _("Nothing on the calendar this week")
            or _("Add a calendar or countdowns in Settings")
        table.insert(rows, { label = "—", text = hint, dim = true })
    end
    return rows
end

-------------------------------------------------------------------------------
-- Right column: weather
-------------------------------------------------------------------------------

function InfodockWidget:buildRight(w, h, u)
    local M = math.floor(36 * u)
    local inner = w - 2 * M
    local loc = self.plugin:getSetting("location")
    local wx = self.plugin.cache.weather

    if not loc then
        return box(w, h, CenterContainer:new{
            dimen = Geom:new{ w = w, h = h },
            self:textbox("Tap the screen and choose Location to show the weather here.",
                "sans", 30 * u, inner, nil, { alignment = "center", color = DARK }),
        })
    end
    if not wx then
        local msg = self.plugin.status_msg or "Fetching weather…"
        return box(w, h, CenterContainer:new{
            dimen = Geom:new{ w = w, h = h },
            self:textbox(msg, "sans", 30 * u, inner, nil, { alignment = "center", color = DARK }),
        })
    end

    local group = VerticalGroup:new{ align = "left" }
    local label, icon = Data.describeWeather(wx.code, wx.is_day)

    -- Current conditions
    local icon_w = self:text(icon, "icons", 120 * u)
    local temp_w = self:text(self:deg(wx.temp), "serif_bold", 104 * u)
    local text_col = VerticalGroup:new{
        align = "left",
        temp_w,
        self:text(label, "sans", 34 * u, { max_width = inner - icon_w:getSize().w - 56 * u }),
    }
    table.insert(group, HorizontalGroup:new{
        align = "center",
        icon_w,
        HorizontalSpan:new{ width = math.floor(56 * u) },
        text_col,
    })
    table.insert(group, VerticalSpan:new{ width = math.floor(8 * u) })

    local details = {}
    if wx.feels then table.insert(details, T(_("Feels %1"), self:deg(wx.feels))) end
    if wx.humidity then table.insert(details, T(_("%1% humidity"), wx.humidity)) end
    if wx.wind then table.insert(details, T(_("%1 %2 wind"), math.floor(wx.wind + 0.5), wx.wind_unit)) end
    table.insert(group, self:text(table.concat(details, "  ·  "), "sans", 26 * u, { max_width = inner }))
    local today = wx.days[1]
    if today then
        table.insert(group, VerticalSpan:new{ width = math.floor(4 * u) })
        table.insert(group, self:text(
            T(_("High %1  ·  Low %2  ·  %3 %4  %5 %6"), self:deg(today.hi), self:deg(today.lo),
                Data.wi(Data.icons.sunrise), self:formatHM(today.sunrise_ts and os.date("%H:%M", today.sunrise_ts)
                    or (today.sunrise and today.sunrise:sub(12, 16))),
                Data.wi(Data.icons.sunset), self:formatHM(today.sunset_ts and os.date("%H:%M", today.sunset_ts)
                    or (today.sunset and today.sunset:sub(12, 16)))),
            "sans", 26 * u, { max_width = inner }))
    end
    local heads = Data.weatherHeadsUp(wx)
    if heads then
        table.insert(group, VerticalSpan:new{ width = math.floor(10 * u) })
        table.insert(group, self:text(heads, "serif_italic", 30 * u, { max_width = inner }))
    end
    table.insert(group, VerticalSpan:new{ width = math.floor(20 * u) })

    -- Next hours (every 2 hours)
    table.insert(group, self:sectionHeader(string.upper(loc.name or _("Weather")), inner, u))
    local hours = {}
    for i = 2, #wx.hours, 2 do
        if #hours >= 5 then break end
        table.insert(hours, wx.hours[i])
    end
    if #hours > 0 then
        local cell_w = math.floor(inner / #hours)
        local row = HorizontalGroup:new{ align = "top" }
        for __, hr in ipairs(hours) do
            local _, hicon = Data.describeWeather(hr.code, hr.is_day)
            local cell = VerticalGroup:new{
                align = "center",
                self:text(self:formatHM(hr.time), "sans", 22 * u, { color = DARK }),
                self:text(hicon, "icons", 42 * u),
                self:text(self:deg(hr.temp), "sans_bold", 28 * u),
            }
            if hr.pop and hr.pop >= 20 then
                table.insert(cell, self:text(string.format("%d%%", hr.pop), "sans", 20 * u, { color = DARK }))
            end
            table.insert(row, CenterContainer:new{ dimen = Geom:new{ w = cell_w, h = cell:getSize().h }, cell })
        end
        table.insert(group, row)
    end
    table.insert(group, VerticalSpan:new{ width = math.floor(16 * u) })

    -- Next days
    local days = {}
    for i = 2, math.min(4, #wx.days) do table.insert(days, wx.days[i]) end
    if #days > 0 then
        local cell_w = math.floor(inner / #days)
        local row = HorizontalGroup:new{ align = "top" }
        for __, d in ipairs(days) do
            local y, m, dd = (d.date or ""):match("(%d+)-(%d+)-(%d+)")
            local name = y and os.date("%A", os.time{ year = tonumber(y), month = tonumber(m), day = tonumber(dd), hour = 12 }) or "?"
            local _, dicon = Data.describeWeather(d.code, true)
            local cell = HorizontalGroup:new{
                align = "center",
                self:text(dicon, "icons", 44 * u),
                HorizontalSpan:new{ width = math.floor(10 * u) },
                VerticalGroup:new{
                    align = "left",
                    self:text(name:sub(1, 3), "sans_bold", 24 * u),
                    self:text(self:deg(d.hi) .. " / " .. self:deg(d.lo), "sans", 24 * u, { color = DARK }),
                },
            }
            table.insert(row, CenterContainer:new{ dimen = Geom:new{ w = cell_w, h = cell:getSize().h }, cell })
        end
        table.insert(group, row)
    end

    return box(w, h, FrameContainer:new{
        padding = M, padding_bottom = 0, bordersize = 0, background = WHITE, group,
    })
end

-------------------------------------------------------------------------------
-- Bottom band: on this day, quote, status
-------------------------------------------------------------------------------

function InfodockWidget:buildBottom(w, h, left_w, u, now)
    local M = math.floor(36 * u)
    local status_h = math.floor(48 * u)
    local band_h = h - status_h
    local lw, rw = left_w, w - left_w

    -- On this day
    local otd = self.plugin.cache.onthisday
    local today = os.date("*t", now)
    local left
    local left_inner = lw - 2 * M
    if otd and otd.month == today.month and otd.day == today.day and #otd.items > 0 then
        local item = otd.items[(today.yday % #otd.items) + 1]
        local years_ago = today.year - item.year
        left = VerticalGroup:new{
            align = "left",
            self:sectionHeader(T(_("ON THIS DAY  ·  %1  ·  %2 YEARS AGO"), item.year, years_ago), left_inner, u),
            self:textbox(item.text, "serif", 34 * u, left_inner, 4),
        }
    else
        left = VerticalGroup:new{
            align = "left",
            self:sectionHeader(_("ON THIS DAY"), left_inner, u),
            self:text(self.plugin:getSetting("show_onthisday") and _("Will appear when online") or _("Turned off"),
                "sans", 26 * u, { color = DARK }),
        }
    end

    -- Sun & moon arc, or the quote
    local right_inner = rw - 2 * M
    local right
    if self.plugin:getSetting("bottom_right") == "quote" then
        local q = QUOTES[(today.yday % #QUOTES) + 1]
        right = VerticalGroup:new{
            align = "left",
            self:sectionHeader(_("THOUGHT FOR TODAY"), right_inner, u),
            self:textbox("“" .. q[1] .. "”", "serif_italic", 34 * u, right_inner, 4),
            VerticalSpan:new{ width = math.floor(8 * u) },
            self:text("— " .. q[2], "sans", 24 * u, { color = DARK }),
        }
    else
        right = self:buildSky(right_inner, band_h - math.floor(30 * u), u, now)
    end

    local band = HorizontalGroup:new{
        align = "top",
        box(lw, band_h, FrameContainer:new{ padding = M, padding_top = math.floor(18 * u), padding_bottom = 0,
            bordersize = 0, background = WHITE, left }),
        vline(band_h - math.floor(24 * u), math.max(1, math.floor(2 * u))),
        box(rw - math.max(1, math.floor(2 * u)), band_h, FrameContainer:new{ padding = M, padding_top = math.floor(18 * u),
            padding_bottom = 0, bordersize = 0, background = WHITE, right }),
    }

    -- Status strip
    local moon = Data.moon(now)
    local status_left = T(_("%1  %2, %3% lit"), moon.icon, moon.name, moon.illumination)
    if not moon.full and moon.days_to_full > 0 and moon.days_to_full <= 14 then
        status_left = status_left .. " · " .. T(N_("full in 1 day", "full in %1 days", moon.days_to_full), moon.days_to_full)
    end
    local strip = self:buildStrip(w, status_h, u, status_left)

    return VerticalGroup:new{
        align = "left",
        hline(w, math.max(1, math.floor(3 * u))),
        band,
        strip,
    }
end

--- The thin status line at the bottom of every page.
function InfodockWidget:buildStrip(w, status_h, u, status_left)
    local M = math.floor(36 * u)
    local parts = {}
    if self.plugin.clock_warning then table.insert(parts, self.plugin.clock_warning) end
    local powerd = Device:getPowerDevice()
    if powerd and Device:hasBattery() then
        local cap = powerd:getCapacity()
        if cap then
            table.insert(parts, string.format("%s%d%%", powerd:isCharging() and "⚡" or (_("Battery") .. " "), cap))
        end
    end
    local upd = self.plugin.cache.weather and self.plugin.cache.weather.fetched
    if upd then
        table.insert(parts, T(_("Updated %1"), self:formatHM(os.date("%H:%M", upd))))
    elseif self.plugin.status_msg then
        table.insert(parts, self.plugin.status_msg)
    end
    if self.plugin.updating then table.insert(parts, _("Refreshing…")) end
    local dots = {}
    for i = 1, self.plugin.NUM_PAGES do dots[i] = (i == self.plugin.page) and "●" or "○" end
    table.insert(parts, table.concat(dots, " "))
    local right_txt = self:text(table.concat(parts, "  ·  "), "sans", 22 * u, { color = DARK })
    local left_txt = self:text(status_left, "sans", 22 * u, { color = DARK,
        max_width = w - 2 * M - right_txt:getSize().w - math.floor(20 * u) })
    local fill = w - 2 * M - left_txt:getSize().w - right_txt:getSize().w
    return box(w, status_h, VerticalGroup:new{
        align = "left",
        hline(w, math.max(1, math.floor(2 * u))),
        CenterContainer:new{
            dimen = Geom:new{ w = w, h = status_h - math.max(1, math.floor(2 * u)) },
            HorizontalGroup:new{
                align = "center",
                left_txt,
                HorizontalSpan:new{ width = math.max(0, fill) },
                right_txt,
            },
        },
    })
end

local function duration(sec)
    sec = math.max(0, sec)
    local h = math.floor(sec / 3600)
    local m = math.floor((sec % 3600) / 60)
    if h == 0 then return T(_("%1 min"), m) end
    return T(_("%1h %2m"), h, string.format("%02d", m))
end

--- Sun by day, moon (in its phase) by night, travelling along one arc.
function InfodockWidget:buildSky(width, height, u, now)
    local SkyArc = require("infodock_sky")
    local phase = Data.skyPhase(self.plugin.cache.weather, now)
    if not phase then
        return VerticalGroup:new{
            align = "left",
            self:sectionHeader(_("SUN & MOON"), width, u),
            self:textbox(_("Set a location: sunrise and sunset come with the weather."), "sans", 26 * u, width, 3,
                { color = DARK }),
        }
    end
    local moon = Data.moon(now)
    local header, body, left, right, center
    local remaining = phase.end_ts - now
    local function at(icon_cp, ts)
        return self:text(Data.wi(icon_cp) .. " " .. self:formatHM(os.date("%H:%M", ts)), "sans", 22 * u, { color = DARK })
    end
    if phase.is_day then
        header = T(_("SUN  ·  %1 OF DAYLIGHT LEFT"), duration(remaining))
        body = self:text(Data.wi(0xF00D), "icons", 58 * u)
        left, right = at(Data.icons.sunrise, phase.start_ts), at(Data.icons.sunset, phase.end_ts)
        center = self:text(T(_("%1% of the day gone"), math.floor(phase.fraction * 100 + 0.5)),
            "sans", 22 * u, { color = DARK })
    else
        header = T(_("MOON  ·  %1  ·  %2% LIT"), string.upper(moon.name), moon.illumination)
        body = self:text(moon.icon, "icons", 58 * u)
        left, right = at(Data.icons.sunset, phase.start_ts), at(Data.icons.sunrise, phase.end_ts)
        center = self:text(T(_("Sunrise in %1"), duration(remaining)), "sans", 22 * u, { color = DARK })
    end
    local head = self:sectionHeader(header, width, u)
    return VerticalGroup:new{
        align = "left",
        head,
        SkyArc:new{
            width = width,
            height = math.max(80, height - head:getSize().h),
            fraction = phase.fraction,
            body = body,
            left_label = left,
            right_label = right,
            center_label = center,
            dot = math.max(2, math.floor(4 * u)),
        },
    }
end

-------------------------------------------------------------------------------
-- Gallery page
-------------------------------------------------------------------------------

function InfodockWidget:buildGallery(W, H, u, now)
    local item = self.plugin.gallery:current()
    local M = math.floor(28 * u)
    local dots = {}
    for i = 1, self.plugin.NUM_PAGES do dots[i] = (i == self.plugin.page) and "●" or "○" end
    local clock = self:formatHM(os.date("%H:%M", now))

    if not (item and lfs.attributes(item.path, "mode") == "file") then
        local msg = self.plugin.gallery_status or _("A new picture will appear once Infodock is online.")
        return OverlapGroup:new{
            dimen = Geom:new{ w = W, h = H },
            CenterContainer:new{ dimen = Geom:new{ w = W, h = H },
                self:textbox(msg, "sans", 30 * u, math.floor(W * 0.6), nil, { alignment = "center", color = DARK }) },
            self:buildStrip(W, math.floor(48 * u), u, clock),
        }
    end

    -- Photos fill the screen; paintings are never cropped.
    -- (Computed here rather than with crop_to_fit, which older KOReader versions lack.)
    local scale = 0
    if item.cover and item.w and item.h and item.w > 0 and item.h > 0 then
        scale = math.max(W / item.w, H / item.h)
    end
    local picture = ImageWidget:new{
        file = item.path, width = W, height = H, scale_factor = scale,
        file_do_cache = false, alpha = false,
    }
    local layers = OverlapGroup:new{
        dimen = Geom:new{ w = W, h = H },
        CenterContainer:new{ dimen = Geom:new{ w = W, h = H }, picture },
    }
    if self.plugin.hide_caption then return layers end

    -- The note in the corner.
    local cw = math.min(math.floor(W * 0.42), math.floor(620 * u))
    local inner = cw - 2 * math.floor(18 * u)
    local note = VerticalGroup:new{ align = "left" }
    table.insert(note, self:textbox(item.title or "", "serif_bold", 32 * u, inner, 2))
    if item.subtitle then
        table.insert(note, VerticalSpan:new{ width = math.floor(2 * u) })
        table.insert(note, self:textbox(item.subtitle, "sans", 21 * u, inner, 2, { color = DARK }))
    end
    if item.fact then
        table.insert(note, VerticalSpan:new{ width = math.floor(10 * u) })
        table.insert(note, self:textbox(item.fact, "serif_italic", 23 * u, inner, 5))
    end
    table.insert(note, VerticalSpan:new{ width = math.floor(10 * u) })
    local foot = { clock }
    if item.credit then table.insert(foot, 1, item.credit) end
    table.insert(foot, table.concat(dots, " "))
    table.insert(note, self:textbox(table.concat(foot, "  ·  "), "sans", 17 * u, inner, 2, { color = DARK }))

    local note_box = FrameContainer:new{
        background = WHITE, bordersize = math.max(1, math.floor(2 * u)), color = BLACK,
        radius = math.floor(10 * u), padding = math.floor(18 * u), padding_top = math.floor(14 * u),
        width = cw,
        note,
    }
    note_box.overlap_offset = { M, H - note_box:getSize().h - M }
    table.insert(layers, note_box)
    return layers
end

-------------------------------------------------------------------------------
-- News page
-------------------------------------------------------------------------------

function InfodockWidget:buildNews(W, H, u, now)
    local M = math.floor(36 * u)
    local status_h = math.floor(48 * u)
    local left_w = math.floor(W * 0.56)
    local right_w = W - left_w - 2
    local body_h = H - status_h - M
    local news = self.plugin.cache.news or {}

    local function column(width, title, entries, render)
        local inner = width - 2 * M
        local group = VerticalGroup:new{ align = "left" }
        local head = self:sectionHeader(title, inner, u)
        table.insert(group, head)
        local used = head:getSize().h
        local avail = body_h - M
        if #entries == 0 then
            table.insert(group, self:text(self.plugin.news_status or "Headlines will appear once Infodock is online.",
                "sans", 26 * u, { color = DARK, max_width = inner }))
        end
        for __, e in ipairs(entries) do
            local item = render(e, inner)
            local h = item:getSize().h + math.floor(18 * u)
            if used + h > avail then item:free() break end
            table.insert(group, item)
            table.insert(group, VerticalSpan:new{ width = math.floor(18 * u) })
            used = used + h
        end
        return box(width, body_h, FrameContainer:new{
            padding = M, padding_bottom = 0, bordersize = 0, background = WHITE, group,
        })
    end

    local feed = news.feed or {}
    local left = column(left_w, string.upper(feed.feed or _("Headlines")), feed.items or {}, function(e, inner)
        local g = VerticalGroup:new{ align = "left", self:textbox(e.title, "sans_bold", 28 * u, inner, 2) }
        if e.text and e.text ~= "" then
            table.insert(g, VerticalSpan:new{ width = math.floor(4 * u) })
            table.insert(g, self:textbox(e.text, "sans", 22 * u, inner, 2, { color = DARK }))
        end
        return g
    end)
    local right = column(right_w, _("WIKIPEDIA  ·  IN THE NEWS"), news.wiki or {}, function(e, inner)
        return self:textbox(e.text, "serif", 27 * u, inner, 4)
    end)

    local left_status = self:formatHM(os.date("%H:%M", now)) .. "  ·  World news"
    if news.fetched then left_status = left_status .. " as of " .. self:formatHM(os.date("%H:%M", news.fetched)) end
    return VerticalGroup:new{
        align = "left",
        HorizontalGroup:new{
            align = "top",
            left,
            vline(body_h - M, 2),
            right,
        },
        VerticalSpan:new{ width = M },
        self:buildStrip(W, status_h, u, left_status),
    }
end

-------------------------------------------------------------------------------

function InfodockWidget:build()
    local W, H = self.dimen.w, self.dimen.h
    local u = math.min(H / 1072, W / 1448)
    local now = os.time()
    local top_h = math.floor(H * 0.66)
    local bottom_h = H - top_h
    local left_w = math.floor(W * 0.55)
    local sep = math.max(1, math.floor(2 * u))
    local right_w = W - left_w - sep

    local page = self.plugin.page or 1
    local content
    if page == 2 then
        content = self:buildGallery(W, H, u, now)
    elseif page == 3 then
        content = self:buildNews(W, H, u, now)
    else
        content = VerticalGroup:new{
            align = "left",
            HorizontalGroup:new{
                align = "center",
                self:buildLeft(left_w, top_h, u, now),
                vline(top_h - math.floor(72 * u), sep),
                self:buildRight(right_w, top_h, u),
            },
            self:buildBottom(W, bottom_h - math.max(1, math.floor(3 * u)), left_w, u, now),
        }
    end

    if self[1] then self[1]:free() end
    self[1] = FrameContainer:new{
        width = W, height = H, padding = 0, margin = 0, bordersize = 0,
        background = WHITE,
        content,
    }
end

--- Rebuild and repaint. mode: "ui" (partial) or "full" (flash, clears ghosting).
function InfodockWidget:refresh(mode)
    self:build()
    local dither = self.plugin.page == 2
    UIManager:setDirty(self, function()
        return mode or "ui", self.dimen, dither
    end)
end

function InfodockWidget:onShow()
    UIManager:setDirty(self, function() return "full", self.dimen, self.plugin.page == 2 end)
    return true
end

-- Left/right: change page. Up/down: frontlight brightness.
function InfodockWidget:onSwipe(_, ges)
    local dir = ges and ges.direction
    if dir == "west" then
        self.plugin:changePage(1)
    elseif dir == "east" then
        self.plugin:changePage(-1)
    elseif dir == "north" or dir == "south" then
        self.plugin:changeBrightness(ges)
    end
    return true
end

function InfodockWidget:onTap()
    self.plugin:showMenu()
    return true
end
-- On the gallery, hold hides or shows the note; elsewhere it opens the menu.
function InfodockWidget:onHold()
    if self.plugin.page == 2 then
        self.plugin.hide_caption = not self.plugin.hide_caption
        self:refresh("full")
        return true
    end
    return self:onTap()
end
InfodockWidget.onMenu = InfodockWidget.onTap

function InfodockWidget:onClose()
    self.plugin:closeDock()
    return true
end

function InfodockWidget:onCloseWidget()
    self.plugin:onDockClosed()
end

return InfodockWidget
