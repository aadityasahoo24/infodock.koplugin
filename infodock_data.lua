--[[--
Data fetching and calculations for Infodock.
Network sources (no API keys): Open-Meteo (weather + geocoding), Wikipedia "on this day".
Local calculations: moon phase, countdowns, day-of-year.
--]]--

local logger = require("logger")
local _ = require("gettext")
local T = require("ffi/util").template

local Data = {}

-- Wikimedia asks automated clients to identify themselves.
Data.USER_AGENT = "Infodock/1.1 (KOReader plugin; https://github.com/aadityasahoo24/infodock.koplugin)"

local function urlencode(s)
    return (tostring(s):gsub("[^%w%-_%.~]", function(c)
        return string.format("%%%02X", string.byte(c))
    end))
end
Data.urlencode = urlencode

--- GET a URL, return body string (or true when saved to `to_file`), err/headers.
function Data.httpGet(url, extra_headers, to_file)
    local http = require("socket.http")
    local socket = require("socket")
    local socketutil = require("socketutil")
    local sink = {}
    local headers = {
        ["Accept-Encoding"] = "identity",
        ["User-Agent"] = Data.USER_AGENT,
        ["Accept"] = "application/json, text/calendar, */*",
    }
    for k, v in pairs(extra_headers or {}) do headers[k] = v end
    local fh
    if to_file then
        fh = io.open(to_file, "wb")
        if not fh then return nil, "cannot write " .. to_file end
        socketutil:set_timeout(socketutil.FILE_BLOCK_TIMEOUT, socketutil.FILE_TOTAL_TIMEOUT)
    else
        socketutil:set_timeout(socketutil.LARGE_BLOCK_TIMEOUT, socketutil.LARGE_TOTAL_TIMEOUT)
    end
    local ok, code, resp_headers, status = pcall(function()
        return socket.skip(1, http.request{
            url = url,
            method = "GET",
            headers = headers,
            sink = fh and socketutil.file_sink(fh) or socketutil.table_sink(sink),
            redirect = true,
        })
    end)
    socketutil:reset_timeout()
    Data.last_headers = type(resp_headers) == "table" and resp_headers or nil
    if not ok then
        logger.warn("Infodock: request crashed", url, code)
        return nil, tostring(code)
    end
    if code ~= 200 then
        logger.warn("Infodock: HTTP", code, status, url)
        if to_file then os.remove(to_file) end
        return nil, tostring(status or code)
    end
    if to_file then return true end
    return table.concat(sink)
end

-- Days since 1970-01-01 for a proleptic Gregorian date (no timezone involved).
local function daysFromCivil(y, m, d)
    y = m <= 2 and y - 1 or y
    local era = math.floor(y / 400)
    local yoe = y - era * 400
    local doy = math.floor((153 * (m + (m > 2 and -3 or 9)) + 2) / 5) + d - 1
    local doe = yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy
    return era * 146097 + doe - 719468
end

--- "YYYY-MM-DDTHH:MM" in a zone that is `offset` seconds from UTC -> Unix time.
function Data.isoToEpoch(iso, offset)
    if type(iso) ~= "string" then return nil end
    local y, m, d, h, mi = iso:match("^(%d+)-(%d+)-(%d+)T(%d+):(%d+)")
    if not y then return nil end
    return daysFromCivil(tonumber(y), tonumber(m), tonumber(d)) * 86400
        + tonumber(h) * 3600 + tonumber(mi) * 60 - (offset or 0)
end

local MONTHS = { Jan = 1, Feb = 2, Mar = 3, Apr = 4, May = 5, Jun = 6, Jul = 7, Aug = 8, Sep = 9, Oct = 10, Nov = 11, Dec = 12 }

--- Unix time from an HTTP Date header ("Wed, 23 Dec 2026 01:08:35 GMT"), or nil.
function Data.httpDateToEpoch(date)
    if type(date) ~= "string" then return nil end
    local d, mon, y, h, mi, sec = date:match("(%d+) (%a+) (%d+) (%d+):(%d+):(%d+)")
    if not d or not MONTHS[mon] then return nil end
    return daysFromCivil(tonumber(y), MONTHS[mon], tonumber(d)) * 86400
        + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(sec)
end

--- The device's current offset from UTC, in seconds.
function Data.localUtcOffset(t)
    t = t or os.time()
    local utc = os.date("!*t", t)
    utc.isdst = os.date("*t", t).isdst
    return os.difftime(t, os.time(utc))
end

local function decodeJSON(body)
    if not body then return nil end
    local JSON = require("json")
    local ok, res = pcall(JSON.decode, body)
    if ok and type(res) == "table" then return res end
    logger.warn("Infodock: bad JSON", res)
    return nil
end

local function getJSON(url)
    local body, err = Data.httpGet(url)
    if not body then return nil, err end
    local res = decodeJSON(body)
    if not res then return nil, "bad response" end
    return res
end
Data.getJSON = getJSON

local function num(v)
    return type(v) == "number" and v or nil
end

local function str(v)
    return type(v) == "string" and v or nil
end

-------------------------------------------------------------------------------
-- Geocoding
-------------------------------------------------------------------------------

--- Search for a place by name. Returns list of {name, label, lat, lon, timezone}.
function Data.searchPlace(query)
    local url = "https://geocoding-api.open-meteo.com/v1/search?count=8&language=en&format=json&name="
        .. urlencode(query)
    local res, err = getJSON(url)
    if not res then return nil, err end
    local out = {}
    for __, r in ipairs(type(res.results) == "table" and res.results or {}) do
        local lat, lon = num(r.latitude), num(r.longitude)
        if lat and lon then
            local parts = { str(r.name) or "?" }
            if str(r.admin1) and r.admin1 ~= r.name then table.insert(parts, r.admin1) end
            if str(r.country) then table.insert(parts, r.country) end
            table.insert(out, {
                name = str(r.name) or "?",
                label = table.concat(parts, ", "),
                lat = lat,
                lon = lon,
            })
        end
    end
    return out
end

-------------------------------------------------------------------------------
-- Weather
-------------------------------------------------------------------------------

-- weather-icons codepoints -> where KOReader's bundled Nerd Fonts symbols.ttf keeps them
-- (read from the font's glyph names; the block is not a simple offset).
local NERD = {
    [0xF00D] = 0xE30D, [0xF02E] = 0xE32B, [0xF002] = 0xE302, [0xF086] = 0xE37E,
    [0xF013] = 0xE312, [0xF014] = 0xE313, [0xF01C] = 0xE31B, [0xF019] = 0xE318,
    [0xF01A] = 0xE319, [0xF0B5] = 0xE3AD, [0xF01B] = 0xE31A, [0xF01E] = 0xE31D,
    [0xF051] = 0xE34C, [0xF052] = 0xE34D, [0xF07A] = 0xE373, [0xF050] = 0xE34B,
    [0xF084] = 0xE37C, [0xF055] = 0xE350, [0xF07B] = 0xE374,
}
for i = 0, 27 do NERD[0xF095 + i] = 0xE38D + i end -- moon phases

local function wi(cp)
    return require("util").unicodeCodepointToUtf8(NERD[cp] or 0xE374)
end
Data.wi = wi

Data.icons = {
    sunrise = 0xF051, sunset = 0xF052, humidity = 0xF07A, wind = 0xF050,
    umbrella = 0xF084, thermometer = 0xF055, uv = 0xF00D,
}

-- WMO weather interpretation codes -> {label, day icon, night icon, kind}
local WMO = {
    [0]  = { _("Clear sky"),            0xF00D, 0xF02E, "clear" },
    [1]  = { _("Mainly clear"),         0xF00D, 0xF02E, "clear" },
    [2]  = { _("Partly cloudy"),        0xF002, 0xF086, "cloud" },
    [3]  = { _("Overcast"),             0xF013, 0xF013, "cloud" },
    [45] = { _("Fog"),                  0xF014, 0xF014, "fog" },
    [48] = { _("Freezing fog"),         0xF014, 0xF014, "fog" },
    [51] = { _("Light drizzle"),        0xF01C, 0xF01C, "rain" },
    [53] = { _("Drizzle"),              0xF01C, 0xF01C, "rain" },
    [55] = { _("Heavy drizzle"),        0xF01C, 0xF01C, "rain" },
    [56] = { _("Freezing drizzle"),     0xF0B5, 0xF0B5, "ice" },
    [57] = { _("Freezing drizzle"),     0xF0B5, 0xF0B5, "ice" },
    [61] = { _("Light rain"),           0xF019, 0xF019, "rain" },
    [63] = { _("Rain"),                 0xF019, 0xF019, "rain" },
    [65] = { _("Heavy rain"),           0xF019, 0xF019, "rain" },
    [66] = { _("Freezing rain"),        0xF0B5, 0xF0B5, "ice" },
    [67] = { _("Freezing rain"),        0xF0B5, 0xF0B5, "ice" },
    [71] = { _("Light snow"),           0xF01B, 0xF01B, "snow" },
    [73] = { _("Snow"),                 0xF01B, 0xF01B, "snow" },
    [75] = { _("Heavy snow"),           0xF01B, 0xF01B, "snow" },
    [77] = { _("Snow grains"),          0xF01B, 0xF01B, "snow" },
    [80] = { _("Light showers"),        0xF01A, 0xF01A, "rain" },
    [81] = { _("Showers"),              0xF01A, 0xF01A, "rain" },
    [82] = { _("Violent showers"),      0xF01A, 0xF01A, "rain" },
    [85] = { _("Snow showers"),         0xF01B, 0xF01B, "snow" },
    [86] = { _("Heavy snow showers"),   0xF01B, 0xF01B, "snow" },
    [95] = { _("Thunderstorm"),         0xF01E, 0xF01E, "storm" },
    [96] = { _("Thunderstorm, hail"),   0xF01E, 0xF01E, "storm" },
    [99] = { _("Thunderstorm, hail"),   0xF01E, 0xF01E, "storm" },
}

function Data.describeWeather(code, is_day)
    local w = WMO[code] or { _("Unknown"), 0xF07B, 0xF07B, "unknown" }
    return w[1], wi(is_day == false and w[3] or w[2]), w[4]
end

--- Fetch weather for a location. Returns a table ready for display.
function Data.fetchWeather(loc, units)
    local fahrenheit = units == "fahrenheit"
    local url = string.format(
        "https://api.open-meteo.com/v1/forecast?latitude=%.4f&longitude=%.4f"
        .. "&current=temperature_2m,apparent_temperature,relative_humidity_2m,weather_code,wind_speed_10m,is_day"
        .. "&hourly=temperature_2m,weather_code,precipitation_probability,is_day"
        .. "&daily=weather_code,temperature_2m_max,temperature_2m_min,sunrise,sunset,precipitation_probability_max,uv_index_max"
        .. "&timezone=auto&forecast_days=4%s",
        loc.lat, loc.lon,
        fahrenheit and "&temperature_unit=fahrenheit&wind_speed_unit=mph" or "")
    local res, err = getJSON(url)
    if not res or type(res.current) ~= "table" then return nil, err or "no data" end

    local cur, hourly, daily = res.current, res.hourly or {}, res.daily or {}
    local w = {
        fetched = os.time(),
        units = fahrenheit and "fahrenheit" or "celsius",
        wind_unit = fahrenheit and "mph" or "km/h",
        temp = num(cur.temperature_2m),
        feels = num(cur.apparent_temperature),
        humidity = num(cur.relative_humidity_2m),
        wind = num(cur.wind_speed_10m),
        code = num(cur.weather_code),
        is_day = cur.is_day == 1,
        now_iso = str(cur.time), -- location-local "YYYY-MM-DDTHH:MM"
        utc_offset = num(res.utc_offset_seconds) or 0,
        server_time = Data.last_headers and Data.httpDateToEpoch(Data.last_headers.date),
        hours = {},
        days = {},
    }

    -- Hourly: find the slot for the current hour (location time), keep the next 12.
    local times = type(hourly.time) == "table" and hourly.time or {}
    local now_hour = w.now_iso and w.now_iso:sub(1, 13) or ""
    local start
    for i, t in ipairs(times) do
        if type(t) == "string" and t:sub(1, 13) >= now_hour then start = i break end
    end
    if start then
        for i = start, math.min(start + 12, #times) do
            table.insert(w.hours, {
                time = times[i]:sub(12, 16),
                temp = num(hourly.temperature_2m and hourly.temperature_2m[i]),
                code = num(hourly.weather_code and hourly.weather_code[i]),
                pop = num(hourly.precipitation_probability and hourly.precipitation_probability[i]),
                is_day = hourly.is_day and hourly.is_day[i] == 1,
            })
        end
    end

    local dtimes = type(daily.time) == "table" and daily.time or {}
    for i, d in ipairs(dtimes) do
        table.insert(w.days, {
            date = str(d),
            code = num(daily.weather_code and daily.weather_code[i]),
            hi = num(daily.temperature_2m_max and daily.temperature_2m_max[i]),
            lo = num(daily.temperature_2m_min and daily.temperature_2m_min[i]),
            sunrise = str(daily.sunrise and daily.sunrise[i]),
            sunset = str(daily.sunset and daily.sunset[i]),
            sunrise_ts = Data.isoToEpoch(daily.sunrise and daily.sunrise[i], num(res.utc_offset_seconds)),
            sunset_ts = Data.isoToEpoch(daily.sunset and daily.sunset[i], num(res.utc_offset_seconds)),
            pop = num(daily.precipitation_probability_max and daily.precipitation_probability_max[i]),
            uv = num(daily.uv_index_max and daily.uv_index_max[i]),
        })
    end
    return w
end

--- One-line "heads up" derived from the forecast, or nil.
function Data.weatherHeadsUp(w)
    if not w or #w.hours == 0 then return nil end
    local now_kind = select(3, Data.describeWeather(w.code, w.is_day))
    local wet = { rain = true, snow = true, ice = true, storm = true }
    if wet[now_kind] then
        for i = 2, #w.hours do
            local h = w.hours[i]
            local kind = select(3, Data.describeWeather(h.code, h.is_day))
            if not wet[kind] and (h.pop or 0) < 40 then
                return T(_("Should ease off around %1"), h.time)
            end
        end
        return _("Wet for the next 12 hours")
    end
    for i = 2, #w.hours do
        local h = w.hours[i]
        local kind = select(3, Data.describeWeather(h.code, h.is_day))
        if (h.pop or 0) >= 50 or kind == "storm" then
            local msg = (kind == "snow" and _("Snow likely around %1 (%2%)")) or (kind == "storm" and _("Storms likely around %1 (%2%)"))
                or (kind == "ice" and _("Freezing rain likely around %1 (%2%)")) or _("Rain likely around %1 (%2%)")
            return T(msg, h.time, h.pop or 0)
        end
    end
    local today = w.days[1]
    local freeze = w.units == "fahrenheit" and 32 or 0
    if today and today.lo and today.lo <= freeze then
        return _("Frost likely tonight")
    end
    local windy = w.units == "fahrenheit" and 25 or 40
    if w.wind and w.wind >= windy then
        return _("Very windy right now")
    end
    if today and today.uv and today.uv >= 6 then
        return T(_("High UV today (%1)"), math.floor(today.uv + 0.5))
    end
    return _("No rain expected in the next 12 hours")
end

-------------------------------------------------------------------------------
-- Wikipedia: on this day
-------------------------------------------------------------------------------

function Data.fetchOnThisDay(month, day)
    local url = string.format("https://en.wikipedia.org/api/rest_v1/feed/onthisday/selected/%02d/%02d", month, day)
    local res, err = getJSON(url)
    if not res then return nil, err end
    local items = {}
    for __, e in ipairs(type(res.selected) == "table" and res.selected or {}) do
        local text, year = str(e.text), num(e.year)
        if text and year and #text < 240 then
            table.insert(items, { year = year, text = text })
        end
    end
    if #items == 0 then return nil, "nothing found" end
    return { month = month, day = day, items = items }
end

-------------------------------------------------------------------------------
-- Moon
-------------------------------------------------------------------------------

local SYNODIC = 29.530588853
local REF_NEW_MOON = 947182440 -- 2000-01-06 18:14 UTC

local MOON_NAMES = {
    _("New moon"), _("Waxing crescent"), _("First quarter"), _("Waxing gibbous"),
    _("Full moon"), _("Waning gibbous"), _("Last quarter"), _("Waning crescent"),
}

function Data.moon(t)
    t = t or os.time()
    local age = ((t - REF_NEW_MOON) / 86400) % SYNODIC
    local frac = age / SYNODIC
    local idx28 = math.floor(frac * 28 + 0.5) % 28
    local idx8 = math.floor(frac * 8 + 0.5) % 8
    local illum = (1 - math.cos(2 * math.pi * frac)) / 2
    local days_to_full = ((SYNODIC / 2) - age) % SYNODIC
    local name = MOON_NAMES[idx8 + 1]
    local full = illum >= 0.97 or idx8 == 4
    if illum >= 0.97 then name = MOON_NAMES[5] elseif illum <= 0.03 then name = MOON_NAMES[1] end
    return {
        icon = wi(0xF095 + idx28),
        name = name,
        full = full,
        illumination = math.floor(illum * 100 + 0.5),
        days_to_full = math.floor(days_to_full + 0.5),
    }
end

-------------------------------------------------------------------------------
-- Countdowns ("Name MM-DD" or "Name YYYY-MM-DD", one per line)
-------------------------------------------------------------------------------

local function midnight(y, m, d)
    return os.time{ year = y, month = m, day = d, hour = 12 } -- noon avoids DST edge cases
end

function Data.parseCountdowns(text)
    local list = {}
    for line in (text or ""):gmatch("[^\r\n]+") do
        local name, y, m, d = line:match("^%s*(.-)%s+(%d%d%d%d)%-(%d%d?)%-(%d%d?)%s*$")
        if not name then
            name, m, d = line:match("^%s*(.-)%s+(%d%d?)%-(%d%d?)%s*$")
        end
        if name and name ~= "" then
            table.insert(list, { name = name, year = tonumber(y), month = tonumber(m), day = tonumber(d) })
        end
    end
    return list
end

--- Upcoming countdowns sorted by days left: {name, days}.
function Data.countdowns(text, now)
    now = now or os.time()
    local today = os.date("*t", now)
    local today_noon = midnight(today.year, today.month, today.day)
    local out = {}
    for __, c in ipairs(Data.parseCountdowns(text)) do
        local target
        if c.year then
            target = midnight(c.year, c.month, c.day)
        else
            target = midnight(today.year, c.month, c.day)
            if target < today_noon then target = midnight(today.year + 1, c.month, c.day) end
        end
        local days = math.floor((target - today_noon) / 86400 + 0.5)
        if days >= 0 then table.insert(out, { name = c.name, days = days }) end
    end
    table.sort(out, function(a, b) return a.days < b.days end)
    return out
end

function Data.dayOfYear(now)
    local t = os.date("*t", now or os.time())
    local leap = (t.year % 4 == 0 and t.year % 100 ~= 0) or t.year % 400 == 0
    return t.yday, leap and 366 or 365, tonumber(os.date("%V", now or os.time()))
end

-------------------------------------------------------------------------------
-- Paintings (Wikimedia Commons)
-------------------------------------------------------------------------------

--- Download a screen-sized copy of a Commons file to `path`.
function Data.fetchArt(file_name, path, max_w, max_h)
    local url = "https://commons.wikimedia.org/w/api.php?action=query&format=json&formatversion=2"
        .. "&prop=imageinfo&iiprop=url&redirects=1"
        .. "&iiurlwidth=" .. math.floor(max_w) .. "&iiurlheight=" .. math.floor(max_h)
        .. "&titles=" .. urlencode("File:" .. file_name)
    local res, err = getJSON(url)
    if not res then return nil, err end
    local pages = res.query and res.query.pages
    local info = type(pages) == "table" and pages[1] and pages[1].imageinfo and pages[1].imageinfo[1]
    local thumb = info and str(info.thumburl)
    if not thumb then return nil, "image not found" end
    return Data.httpGet(thumb, { Accept = "image/jpeg, image/*" }, path)
end

-------------------------------------------------------------------------------
-- News
-------------------------------------------------------------------------------

local function stripHTML(s)
    local util = require("util")
    s = s:gsub("<!%-%-.-%-%->", ""):gsub("<[^>]+>", "")
    s = util.htmlEntitiesToUtf8(s)
    return (s:gsub("%s+", " "):gsub("^ ", ""):gsub(" $", ""))
end
Data.stripHTML = stripHTML

local function xmlField(item, tag)
    local v = item:match("<" .. tag .. "[^>]*>(.-)</" .. tag .. ">")
    if not v then return nil end
    v = v:gsub("^%s*<!%[CDATA%[(.-)%]%]>%s*$", "%1")
    return stripHTML(v)
end

--- Headlines from an RSS/Atom feed: { feed = title, items = { {title, text} } }.
function Data.fetchFeed(url, max_items)
    local body, err = Data.httpGet(url, { Accept = "application/rss+xml, application/atom+xml, text/xml, */*" })
    if not body then return nil, err end
    local channel = body:match("<channel>(.-)<item") or body:match("<feed[^>]*>(.-)<entry") or ""
    local feed_title = xmlField(channel, "title") or _("News")
    local items = {}
    for item in body:gmatch("<item[^>]*>(.-)</item>") do
        local t = xmlField(item, "title")
        if t and t ~= "" then table.insert(items, { title = t, text = xmlField(item, "description") }) end
        if #items >= (max_items or 12) then break end
    end
    if #items == 0 then
        for entry in body:gmatch("<entry[^>]*>(.-)</entry>") do
            local t = xmlField(entry, "title")
            if t and t ~= "" then table.insert(items, { title = t, text = xmlField(entry, "summary") }) end
            if #items >= (max_items or 12) then break end
        end
    end
    if #items == 0 then return nil, "no headlines in feed" end
    return { feed = feed_title, items = items }
end

--- Wikipedia "In the news" for today.
function Data.fetchWikiNews()
    local url = "https://en.wikipedia.org/api/rest_v1/feed/featured/" .. os.date("%Y/%m/%d")
    local res, err = getJSON(url)
    if not res then return nil, err end
    local items = {}
    for __, n in ipairs(type(res.news) == "table" and res.news or {}) do
        local story = str(n.story)
        if story then table.insert(items, { text = stripHTML(story) }) end
    end
    if #items == 0 then return nil, "no stories" end
    return items
end

-------------------------------------------------------------------------------
-- Sun / moon arc
-------------------------------------------------------------------------------

--- Where we are between sunrise and sunset (or sunset and sunrise).
-- Returns { is_day, fraction (0..1), start_ts, end_ts } or nil without data.
function Data.skyPhase(w, now)
    now = now or os.time()
    if not w or type(w.days) ~= "table" or #w.days == 0 then return nil end
    local days = {}
    for __, d in ipairs(w.days) do
        if d.sunrise_ts and d.sunset_ts then table.insert(days, d) end
    end
    if #days == 0 then return nil end
    -- Cached forecasts get old: shift by whole days until the first sunset is still ahead.
    local shift = 0
    while days[#days].sunset_ts + shift < now do shift = shift + 86400 end
    local prev_set = days[1].sunset_ts + shift - 86400
    for i, d in ipairs(days) do
        local rise, set = d.sunrise_ts + shift, d.sunset_ts + shift
        if now < rise then
            return { is_day = false, start_ts = prev_set, end_ts = rise,
                     fraction = (now - prev_set) / math.max(1, rise - prev_set) }
        elseif now <= set then
            return { is_day = true, start_ts = rise, end_ts = set,
                     fraction = (now - rise) / math.max(1, set - rise) }
        end
        prev_set = set
        if i == #days then
            local next_rise = rise + 86400
            return { is_day = false, start_ts = set, end_ts = next_rise,
                     fraction = (now - set) / math.max(1, next_rise - set) }
        end
    end
end

return Data
