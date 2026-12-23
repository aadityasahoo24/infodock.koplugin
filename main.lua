--[[--
Infodock: a landscape dashboard for KOReader (built for a jailbroken Kindle).

Open it from Tools → Infodock, or bind "Infodock" to a gesture.
Tap the screen while it is showing for refresh / settings / close.

@module koplugin.Infodock
--]]--

local ButtonDialog = require("ui/widget/buttondialog")
local DataStorage = require("datastorage")
local Device = require("device")
local Dispatcher = require("dispatcher")
local Event = require("ui/event")
local InfoMessage = require("ui/widget/infomessage")
local InputDialog = require("ui/widget/inputdialog")
local LuaSettings = require("luasettings")
local NetworkMgr = require("ui/network/manager")
local PluginShare = require("pluginshare")
local UIManager = require("ui/uimanager")
local WidgetContainer = require("ui/widget/container/widgetcontainer")
local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template
local Data = require("infodock_data")
local Gallery = require("infodock_gallery")
local lfs = require("libs/libkoreader-lfs")
local Screen = Device.screen

local DEFAULTS = {
    location = nil,           -- { name, label, lat, lon }
    units = "celsius",        -- or "fahrenheit"
    ics_url = "",
    countdowns = "Christmas 12-25\nNew Year 01-01",
    show_onthisday = true,
    refresh_minutes = 30,
    flip = false,             -- use the other landscape orientation
    full_refresh_minutes = 15,
    bottom_right = "sky",     -- or "quote"
    news_url = "https://feeds.bbci.co.uk/news/world/rss.xml",
    show_wikinews = true,
    cycle_minutes = 0,        -- 0 = stay on the chosen page
    gallery_mix = "both",     -- or "landscapes" or "paintings"
    clock_sync = false,       -- Kindle only, needs root: set the system clock automatically
}

local Infodock = WidgetContainer:extend{
    name = "infodock",
    is_doc_only = false,
    NUM_PAGES = 3, -- 1 dashboard, 2 gallery, 3 news
    page = 1,
}

function Infodock:init()
    self.settings = LuaSettings:open(DataStorage:getSettingsDir() .. "/infodock.lua")
    self.cache = self.settings:readSetting("cache") or {}
    self.ics_file = DataStorage:getDataDir() .. "/cache/infodock.ics"
    self.cache_dir = DataStorage:getDataDir() .. "/cache"
    self.page = self.settings:readSetting("page") or 1
    self.gallery = Gallery:new{ dir = self.cache_dir .. "/infodock_gallery" }
    -- Pictures from older versions (one painting a day).
    for f in lfs.dir(self.cache_dir) do
        if f:match("^infodock_art_%d+%.jpg$") then os.remove(self.cache_dir .. "/" .. f) end
    end
    self.settings:delSetting("art_offset")
    self:loadICS()
    Dispatcher:registerAction("infodock_show", {
        category = "none", event = "ShowInfodock", title = _("Infodock"), general = true,
    })
    self.ui.menu:registerToMainMenu(self)
end

function Infodock:getSetting(key)
    local v = self.settings:readSetting(key)
    if v == nil then return DEFAULTS[key] end
    return v
end

function Infodock:setSetting(key, value)
    self.settings:saveSetting(key, value)
    self.settings:flush()
end

function Infodock:saveCache()
    self.settings:saveSetting("cache", {
        weather = self.cache.weather,
        weather_key = self.cache.weather_key,
        onthisday = self.cache.onthisday,
        news = self.cache.news,
        clock_synced = self.cache.clock_synced,
    })
    self.settings:flush()
end

function Infodock:loadICS()
    local f = io.open(self.ics_file, "r")
    if f then
        self.cache.ics_text = f:read("*a")
        f:close()
    end
end

function Infodock:saveICS(text)
    self.cache.ics_text = text
    local dir = DataStorage:getDataDir() .. "/cache"
    require("libs/libkoreader-lfs").mkdir(dir)
    local f = io.open(self.ics_file, "w")
    if f then
        f:write(text or "")
        f:close()
    end
end

function Infodock:addToMainMenu(menu_items)
    menu_items.infodock = {
        text = _("Infodock"),
        sorting_hint = "tools",
        callback = function() self:showDock() end,
    }
end

function Infodock:onShowInfodock()
    self:showDock()
    return true
end

-------------------------------------------------------------------------------
-- Showing / closing
-------------------------------------------------------------------------------

local saved_keepalive, saved_pause
local function keepAwake(on)
    if on then
        saved_keepalive, saved_pause = PluginShare.keepalive, PluginShare.pause_auto_suspend
        PluginShare.keepalive, PluginShare.pause_auto_suspend = true, true
    else
        PluginShare.keepalive, PluginShare.pause_auto_suspend = saved_keepalive, saved_pause
    end
    if Device:isKindle() then
        os.execute("lipc-set-prop com.lab126.powerd preventScreenSaver " .. (on and "1" or "0"))
    end
end

function Infodock:showDock()
    if self.dock then return end
    self.orig_rotation = Screen:getRotationMode()
    local landscape = self:getSetting("flip") and Screen.DEVICE_ROTATED_COUNTER_CLOCKWISE
        or Screen.DEVICE_ROTATED_CLOCKWISE
    Screen:setRotationMode(landscape)

    keepAwake(true)
    self:checkTimezone()
    if self.page == 2 then self.gallery:advance() end
    local InfodockWidget = require("infodock_widget")
    self.dock = InfodockWidget:new{ plugin = self }
    UIManager:show(self.dock)

    self.last_full = os.time()
    self.last_page_change = os.time()
    self:scheduleClock()
    self:scheduleGalleryRefill(5)
    -- Fetch now if the data is missing or stale, otherwise on schedule.
    local w = self.cache.weather
    local stale = not w or (os.time() - (w.fetched or 0)) > self:getSetting("refresh_minutes") * 60
        or self.cache.weather_key ~= self:weatherKey()
    local news = self.cache.news
    local news_stale = not news or (os.time() - (news.fetched or 0)) > self:getSetting("refresh_minutes") * 60
    if stale or self:onThisDayStale() or news_stale or not self.gallery:current() then
        UIManager:nextTick(function() self:fetchAll(true) end)
    else
        self:scheduleData()
    end
end

function Infodock:closeDock()
    if self.dock then
        UIManager:close(self.dock)
    end
end

-- Called from the widget's onCloseWidget.
function Infodock:onDockClosed()
    self:unscheduleAll()
    keepAwake(false)
    self.dock = nil
    if self.orig_rotation ~= nil then
        Screen:setRotationMode(self.orig_rotation)
        self.orig_rotation = nil
    end
    UIManager:setDirty(nil, "full")
end

function Infodock:onCloseWidget()
    -- Plugin instance is going away (e.g. switching between reader and file browser).
    if self.dock then self:closeDock() end
end

-------------------------------------------------------------------------------
-- Pages, brightness, paintings
-------------------------------------------------------------------------------

function Infodock:changePage(delta, keep_timer)
    self.page = ((self.page - 1 + delta) % self.NUM_PAGES) + 1
    -- A new picture every time the gallery comes up.
    if self.page == 2 then self.gallery:advance() end
    self.settings:saveSetting("page", self.page)
    if not keep_timer then self.last_page_change = os.time() end
    if self.dock then
        self.last_full = os.time()
        self.dock:refresh("full")
    end
    -- Fetch what the new page needs if we don't have it yet.
    if self.page == 2 then self:scheduleGalleryRefill(1) end
    if self.page == 3 and not self.cache.news then
        UIManager:nextTick(function() self:fetchAll(false) end)
    end
end

function Infodock:changeBrightness(ges)
    if not Device:hasFrontlight() then return end
    local event = ges.direction == "north" and "IncreaseFlIntensity" or "DecreaseFlIntensity"
    self.ui:handleEvent(Event:new(event, ges))
end

function Infodock:showBrightnessDialog()
    if Device:hasFrontlight() then
        self.ui:handleEvent(Event:new("ShowFlDialog"))
    else
        UIManager:show(InfoMessage:new{ text = _("This device has no frontlight."), timeout = 2 })
    end
end

--- Screen size in landscape, which is how pictures are shown.
function Infodock:landscapeSize()
    local a, b = Screen:getWidth(), Screen:getHeight()
    return math.max(a, b), math.min(a, b)
end

--- Download one picture for the queue. Returns true if one was added.
function Infodock:refillGallery()
    if not self.gallery:wantsMore() then return false end
    local w, h = self:landscapeSize()
    local item, err = self.gallery:fetchOne(self:getSetting("gallery_mix"), w, h)
    if not item then
        self.gallery_status = T(_("Couldn't download a picture (%1)."), tostring(err))
        logger.warn("Infodock: picture:", err)
        return false
    end
    self.gallery_status = nil
    -- Nothing on show yet: show this one straight away.
    if not self.gallery:current() then
        self.gallery:advance()
        if self.dock and self.page == 2 then self.dock:refresh("full") end
    end
    return true
end

--- Top the queue up in the background, one picture at a time, only when online.
function Infodock:scheduleGalleryRefill(delay)
    if self.gallery_task then UIManager:unschedule(self.gallery_task) end
    self.gallery_task = self.gallery_task or function()
        if not self.dock or not NetworkMgr:isOnline() or self.updating then return end
        if self:refillGallery() and self.gallery:wantsMore() then
            UIManager:scheduleIn(30, self.gallery_task)
        end
    end
    UIManager:scheduleIn(delay or 1, self.gallery_task)
end

function Infodock:nextPicture()
    self.page = 2
    self.settings:saveSetting("page", self.page)
    self.last_page_change = os.time()
    if self.gallery:advance() then
        if self.dock then self.dock:refresh("full") end
        self:scheduleGalleryRefill(1)
    else
        -- Queue empty: fetch one now (asks to turn Wi-Fi on if needed).
        if self.dock then self.dock:refresh("full") end
        NetworkMgr:runWhenOnline(function()
            if not self.dock then return end
            self.gallery:advance()
            self:refillGallery()
            self.gallery:advance()
            if self.dock then self.dock:refresh("full") end
            self:scheduleGalleryRefill(10)
        end)
    end
end

-------------------------------------------------------------------------------
-- Clock
-------------------------------------------------------------------------------

local function isRoot()
    local ok, ffi = pcall(require, "ffi")
    if not ok then return false end
    pcall(function() ffi.cdef("unsigned int getuid(void);") end)
    local ok2, uid = pcall(function() return ffi.C.getuid() end)
    return ok2 and uid == 0
end

-- os.execute returns 0 (Lua 5.1) or true (5.2 compat) on success.
local function run(cmd)
    local a = os.execute(cmd)
    return a == 0 or a == true
end

local function fmtOffset(sec)
    local sign = sec < 0 and "-" or "+"
    sec = math.abs(sec)
    local h, m = math.floor(sec / 3600), math.floor((sec % 3600) / 60)
    return m == 0 and string.format("UTC%s%d", sign, h) or string.format("UTC%s%d:%02d", sign, h, m)
end

--- Compare the device's timezone with the weather location's (doesn't need root).
function Infodock:checkTimezone()
    local w = self.cache.weather
    self.clock_warning = nil
    local loc = self:getSetting("location")
    if w and w.utc_offset and loc then
        local mine = Data.localUtcOffset()
        if math.abs(mine - w.utc_offset) >= 900 then
            self.clock_warning = T(_("Device clock is on %1 but %2 is %3"), fmtOffset(mine), loc.name, fmtOffset(w.utc_offset))
        end
    end
end

--- Keep the Kindle's clock right: NTP first, then the weather server's clock.
-- Returns a short human-readable result.
function Infodock:syncClock(force)
    local w = self.cache.weather
    self:checkTimezone()

    if not self:getSetting("clock_sync") and not force then return nil end
    if not force and self.cache.clock_synced and os.time() - self.cache.clock_synced < 6 * 3600 then return nil end
    if not Device:isKindle() and not force then return nil end
    if not isRoot() then return _("Can't set the clock: KOReader isn't running as root.") end

    local util = require("util")
    local before = os.time()
    local how
    if util.which("ntpdate") and run("ntpdate pool.ntp.org >/dev/null 2>&1") then
        how = _("an NTP server")
    elseif w and w.server_time and math.abs(os.difftime(w.server_time, w.fetched or before)) > 60 then
        -- Server time was captured when the weather was fetched; carry it forward.
        local target = w.server_time + (before - (w.fetched or before))
        if lfs.attributes("/usr/sbin/setdate", "mode") == "file" then
            os.execute(string.format("/usr/sbin/setdate '%d'", target))
        else
            os.execute(string.format("date -u -s '@%d' >/dev/null 2>&1", target))
        end
        how = _("the weather server")
    end
    if how then
        os.execute("hwclock -u -w >/dev/null 2>&1")
        if Device:isKindle() and how == _("an NTP server") and lfs.attributes("/usr/sbin/setdate", "mode") == "file" then
            os.execute(string.format("/usr/sbin/setdate '%d'", os.time()))
        end
        self.cache.clock_synced = os.time()
        local drift = os.time() - before
        return T(_("Clock set from %1 (%2 s)."), how, (drift >= 0 and "+" or "") .. drift)
    end
    if w and w.server_time and math.abs(os.difftime(w.server_time, w.fetched or before)) <= 60 then
        self.cache.clock_synced = os.time()
        return _("Clock is already correct.")
    end
    return _("Couldn't reach a time server.")
end

-------------------------------------------------------------------------------
-- Scheduling
-------------------------------------------------------------------------------

function Infodock:unscheduleAll()
    if self.clock_task then UIManager:unschedule(self.clock_task) end
    if self.data_task then UIManager:unschedule(self.data_task) end
    if self.gallery_task then UIManager:unschedule(self.gallery_task) end
end

function Infodock:scheduleClock()
    if self.clock_task then UIManager:unschedule(self.clock_task) end
    self.clock_task = self.clock_task or function()
        if not self.dock then return end
        local cycle = self:getSetting("cycle_minutes")
        if cycle > 0 and os.time() - (self.last_page_change or 0) >= cycle * 60 then
            self.last_page_change = os.time()
            self:changePage(1, true)
            self:scheduleClock()
            return
        end
        local full_every = self:getSetting("full_refresh_minutes") * 60
        if os.time() - (self.last_full or 0) >= full_every then
            self.last_full = os.time()
            self.dock:refresh("full")
        else
            self.dock:refresh("ui")
        end
        self:scheduleClock()
    end
    local sec = tonumber(os.date("%S"))
    UIManager:scheduleIn(60 - sec + 0.5, self.clock_task)
end

function Infodock:scheduleData()
    if self.data_task then UIManager:unschedule(self.data_task) end
    self.data_task = self.data_task or function()
        if self.dock then self:fetchAll(false) end
    end
    UIManager:scheduleIn(self:getSetting("refresh_minutes") * 60, self.data_task)
end

function Infodock:onSuspend()
    if self.dock then self:unscheduleAll() end
end

function Infodock:onResume()
    if self.dock then
        self:scheduleClock()
        UIManager:scheduleIn(3, function()
            if self.dock then self:fetchAll(false) end
        end)
    end
end

-------------------------------------------------------------------------------
-- Fetching
-------------------------------------------------------------------------------

function Infodock:weatherKey()
    local loc = self:getSetting("location")
    if not loc then return nil end
    return string.format("%.3f,%.3f,%s", loc.lat, loc.lon, self:getSetting("units"))
end

function Infodock:onThisDayStale()
    if not self:getSetting("show_onthisday") then return false end
    local o = self.cache.onthisday
    local t = os.date("*t")
    return not o or o.month ~= t.month or o.day ~= t.day
end

--- Fetch everything. interactive=true may prompt to turn on Wi-Fi.
function Infodock:fetchAll(interactive)
    if self.updating then return end
    local function doFetch()
        if not self.dock then return end
        self.updating = true
        self.dock:refresh("ui")
        UIManager:forceRePaint()

        local errors = {}
        local loc = self:getSetting("location")
        if loc then
            local w, err = Data.fetchWeather(loc, self:getSetting("units"))
            if w then
                self.cache.weather = w
                self.cache.weather_key = self:weatherKey()
            else
                table.insert(errors, "weather: " .. tostring(err))
            end
        end
        if self:onThisDayStale() then
            local t = os.date("*t")
            local o, err = Data.fetchOnThisDay(t.month, t.day)
            if o then self.cache.onthisday = o else table.insert(errors, "wikipedia: " .. tostring(err)) end
        end
        local ics_url = self:getSetting("ics_url")
        if ics_url ~= "" then
            local body, err = Data.httpGet((ics_url:gsub("^webcal://", "https://")))
            if body and body:find("BEGIN:VCALENDAR", 1, true) then
                self:saveICS(body)
            else
                table.insert(errors, "calendar: " .. tostring(err or "not an ICS file"))
            end
        end

        if self.gallery:wantsMore() then self:refillGallery() end

        local news = { fetched = os.time() }
        local news_url = self:getSetting("news_url")
        if news_url ~= "" then
            local feed, err = Data.fetchFeed(news_url, 12)
            if feed then news.feed = feed else table.insert(errors, "news: " .. tostring(err)) end
        end
        if self:getSetting("show_wikinews") then
            local wiki, err = Data.fetchWikiNews()
            if wiki then news.wiki = wiki else table.insert(errors, "news: " .. tostring(err)) end
        end
        if news.feed or news.wiki then
            self.cache.news = news
            self.news_status = nil
        else
            self.news_status = "Couldn't load the news right now."
        end

        local clock_msg = self:syncClock(false)
        if clock_msg then logger.info("Infodock:", clock_msg) end

        self.updating = false
        self.status_msg = #errors > 0 and T(_("Couldn't update %1"), errors[1]:match("^(%w+)") or "") or nil
        if #errors > 0 then logger.warn("Infodock:", table.concat(errors, "; ")) end
        self:saveCache()
        if self.dock then
            self.last_full = os.time()
            self.dock:refresh("full")
            self:scheduleData()
        end
    end

    if NetworkMgr:isOnline() then
        doFetch()
    elseif interactive then
        self.status_msg = "Waiting for Wi-Fi…"
        if self.dock then self.dock:refresh("ui") end
        NetworkMgr:runWhenOnline(doFetch)
        self:scheduleData()
    else
        self.status_msg = _("Offline")
        if self.dock then self.dock:refresh("ui") end
        self:scheduleData()
    end
end

-------------------------------------------------------------------------------
-- In-dock menu and settings
-------------------------------------------------------------------------------

function Infodock:showMenu()
    local loc = self:getSetting("location")
    local dialog
    local function close_then(fn)
        return function()
            UIManager:close(dialog)
            fn()
        end
    end
    dialog = ButtonDialog:new{
        title = _("Infodock") .. "   " .. _("← → pages  ·  ↑ ↓ light"),
        title_align = "center",
        buttons = {
            {{ text = _("Refresh now"), callback = close_then(function() self:fetchAll(true) end) }},
            {{ text = T(_("Location: %1"), loc and loc.name or _("not set")), callback = close_then(function() self:askLocation() end) }},
            {{ text = "Calendar link (ICS)" .. (self:getSetting("ics_url") ~= "" and " ✓" or ""),
               callback = close_then(function() self:askICS() end) }},
            {
                { text = _("Next picture"), callback = close_then(function() self:nextPicture() end) },
                { text = T(_("Pictures: %1"), ({ both = _("all"), landscapes = _("landscapes"), paintings = _("paintings") })[self:getSetting("gallery_mix")] or _("all")),
                  callback = close_then(function()
                      local order = { both = "landscapes", landscapes = "paintings", paintings = "both" }
                      self:setSetting("gallery_mix", order[self:getSetting("gallery_mix")] or "both")
                      -- Pictures already downloaded may be the wrong kind now.
                      for __, it in ipairs(self.gallery.queue) do os.remove(it.path) end
                      self.gallery.queue = {}
                      self.gallery:save()
                      self:nextPicture()
                  end) },
            },
            {
                { text = _("Countdowns"), callback = close_then(function() self:askCountdowns() end) },
                { text = _("News feed (RSS)"), callback = close_then(function() self:askNewsFeed() end) },
            },
            {
                { text = T(_("Corner: %1"), self:getSetting("bottom_right") == "quote" and _("quote") or _("sun & moon")),
                  callback = close_then(function()
                      self:setSetting("bottom_right", self:getSetting("bottom_right") == "quote" and "sky" or "quote")
                      if self.dock then self.dock:refresh("full") end
                  end) },
                { text = T(_("Cycle pages: %1"), self:getSetting("cycle_minutes") > 0 and T(_("%1 min"), self:getSetting("cycle_minutes")) or _("off")),
                  callback = close_then(function() self:askCycle() end) },
            },
            {
              { text = _("Brightness…"), callback = close_then(function() self:showBrightnessDialog() end) },
              { text = _("Sync clock now"), callback = close_then(function()
                  NetworkMgr:runWhenOnline(function()
                      self:fetchAll(false)
                      local msg = self:syncClock(true) or _("Clock checked.")
                      UIManager:show(InfoMessage:new{ text = msg .. "\n" .. T(_("Now: %1"), os.date("%H:%M  %d %b %Y"))
                          .. (self.clock_warning and ("\n" .. self.clock_warning) or ""), timeout = 6 })
                      if self.dock then self.dock:refresh("full") end
                  end)
              end) },
            },
            {
                { text = self:getSetting("units") == "fahrenheit" and _("Units: °F") or _("Units: °C"),
                  callback = close_then(function()
                      self:setSetting("units", self:getSetting("units") == "fahrenheit" and "celsius" or "fahrenheit")
                      self:fetchAll(true)
                  end) },
                { text = T(_("On this day: %1"), self:getSetting("show_onthisday") and _("on") or _("off")),
                  callback = close_then(function()
                      self:setSetting("show_onthisday", not self:getSetting("show_onthisday"))
                      if self:getSetting("show_onthisday") then self:fetchAll(true) else self.dock:refresh("full") end
                  end) },
            },
            {
                { text = _("Rotate 180°"), callback = close_then(function()
                      self:setSetting("flip", not self:getSetting("flip"))
                      self:closeDock()
                      UIManager:nextTick(function() self:showDock() end)
                  end) },
                { text = T(_("Update every %1 min"), self:getSetting("refresh_minutes")),
                  callback = close_then(function() self:askRefreshInterval() end) },
            },
            {{ text = _("Close Infodock"), callback = close_then(function() self:closeDock() end) }},
        },
    }
    UIManager:show(dialog)
end

function Infodock:askLocation()
    local dlg
    dlg = InputDialog:new{
        title = _("Weather location"),
        input = "",
        input_hint = _("City name, e.g. Lisbon"),
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dlg) end },
            { text = _("Search"), is_enter_default = true, callback = function()
                local q = dlg:getInputText()
                UIManager:close(dlg)
                if q and q:match("%S") then
                    NetworkMgr:runWhenOnline(function() self:pickPlace(q) end)
                end
            end },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function Infodock:pickPlace(query)
    local results, err = Data.searchPlace(query)
    if not results then
        UIManager:show(InfoMessage:new{ text = T(_("Search failed: %1"), tostring(err)) })
        return
    end
    if #results == 0 then
        UIManager:show(InfoMessage:new{ text = "No places found for “" .. query .. "”." })
        return
    end
    local dialog
    local buttons = {}
    for __, r in ipairs(results) do
        table.insert(buttons, {{ text = r.label, callback = function()
            UIManager:close(dialog)
            self:setSetting("location", { name = r.name, label = r.label, lat = r.lat, lon = r.lon })
            self.cache.weather = nil
            self:fetchAll(true)
        end }})
    end
    table.insert(buttons, {{ text = _("Cancel"), callback = function() UIManager:close(dialog) end }})
    dialog = ButtonDialog:new{ title = _("Choose your location"), title_align = "center", buttons = buttons }
    UIManager:show(dialog)
end

function Infodock:askICS()
    local dlg
    dlg = InputDialog:new{
        title = _("Calendar link (ICS)"),
        description = _("Paste a public or secret iCal link, e.g. Google Calendar → Settings → your calendar → \"Secret address in iCal format\". Leave empty to turn off."),
        input = self:getSetting("ics_url"),
        input_hint = "https://…/basic.ics",
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dlg) end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local url = (dlg:getInputText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
                UIManager:close(dlg)
                self:setSetting("ics_url", url)
                if url == "" then
                    self:saveICS(nil)
                    os.remove(self.ics_file)
                    if self.dock then self.dock:refresh("full") end
                else
                    self:fetchAll(true)
                end
            end },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function Infodock:askCountdowns()
    local dlg
    dlg = InputDialog:new{
        title = _("Countdowns"),
        description = _("One per line: a name, then MM-DD for yearly dates or YYYY-MM-DD for one-off dates.\nExample: Mum's birthday 03-14"),
        input = self:getSetting("countdowns"),
        allow_newline = true,
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dlg) end },
            { text = _("Save"), callback = function()
                self:setSetting("countdowns", dlg:getInputText() or "")
                UIManager:close(dlg)
                if self.dock then self.dock:refresh("full") end
            end },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function Infodock:askRefreshInterval()
    local dialog
    local buttons = {}
    for __, m in ipairs({ 15, 30, 60, 120 }) do
        table.insert(buttons, {{ text = m .. " minutes", callback = function()
            UIManager:close(dialog)
            self:setSetting("refresh_minutes", m)
            self:scheduleData()
            if self.dock then self.dock:refresh("ui") end
        end }})
    end
    dialog = ButtonDialog:new{ title = _("Update weather every"), title_align = "center", buttons = buttons }
    UIManager:show(dialog)
end

function Infodock:askNewsFeed()
    local dlg
    dlg = InputDialog:new{
        title = _("News feed (RSS)"),
        description = _("Any RSS or Atom link. Default: BBC News – World. Leave empty to show only Wikipedia's \"In the news\"."),
        input = self:getSetting("news_url"),
        buttons = {{
            { text = _("Cancel"), id = "close", callback = function() UIManager:close(dlg) end },
            { text = _("Default"), callback = function()
                UIManager:close(dlg)
                self:setSetting("news_url", DEFAULTS.news_url)
                self:fetchAll(true)
            end },
            { text = _("Save"), is_enter_default = true, callback = function()
                local url = (dlg:getInputText() or ""):gsub("^%s+", ""):gsub("%s+$", "")
                UIManager:close(dlg)
                self:setSetting("news_url", url)
                self:fetchAll(true)
            end },
        }},
    }
    UIManager:show(dlg)
    dlg:onShowKeyboard()
end

function Infodock:askCycle()
    local dialog
    local buttons = {}
    for __, m in ipairs({ 0, 5, 15, 30, 60 }) do
        table.insert(buttons, {{ text = m == 0 and _("Off") or T(_("%1 minutes"), m), callback = function()
            UIManager:close(dialog)
            self:setSetting("cycle_minutes", m)
            self.last_page_change = os.time()
            if self.dock then self.dock:refresh("ui") end
        end }})
    end
    dialog = ButtonDialog:new{ title = _("Switch to the next page every"), title_align = "center", buttons = buttons }
    UIManager:show(dialog)
end

return Infodock
