--[[--
Minimal iCalendar (ICS) reader for Infodock.
Handles single events, all-day events, UTC/local times and simple RRULEs
(DAILY/WEEKLY/MONTHLY/YEARLY with INTERVAL, UNTIL, COUNT and weekly BYDAY).
Ignores EXDATE/RECURRENCE-ID overrides: good enough for a glanceable dashboard.
--]]--

local ICS = {}

-- Offset (seconds) of local time from UTC at time t.
local function utcOffset(t)
    local utc = os.date("!*t", t)
    utc.isdst = os.date("*t", t).isdst
    return os.difftime(t, os.time(utc))
end

-- Parse an ICS date/time value. Returns epoch, all_day.
local function parseDT(value, params)
    if not value then return nil end
    local y, m, d
    if value:match("^%d%d%d%d%d%d%d%d$") or (params and params:find("VALUE=DATE", 1, true) and not value:find("T")) then
        y, m, d = value:match("^(%d%d%d%d)(%d%d)(%d%d)")
        return os.time{ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 0 }, true
    end
    local Y, M, D, h, mi, s, z = value:match("^(%d%d%d%d)(%d%d)(%d%d)T(%d%d)(%d%d)(%d%d)(Z?)$")
    if not Y then return nil end
    local t = os.time{ year = tonumber(Y), month = tonumber(M), day = tonumber(D),
                       hour = tonumber(h), min = tonumber(mi), sec = tonumber(s) }
    if z == "Z" then
        t = t + utcOffset(t)
    end
    -- TZID times are treated as device-local time (correct when the calendar shares the Kindle's zone).
    return t, false
end

local function unfold(text)
    text = text:gsub("\r\n", "\n"):gsub("\r", "\n")
    return text:gsub("\n[ \t]", "")
end

local function unescape(s)
    return (s:gsub("\\n", " "):gsub("\\N", " "):gsub("\\,", ","):gsub("\\;", ";"):gsub("\\\\", "\\"))
end

local WEEKDAYS = { SU = 1, MO = 2, TU = 3, WE = 4, TH = 5, FR = 6, SA = 7 }

local function parseRule(rule)
    local r = {}
    for k, v in rule:gmatch("([A-Z]+)=([^;]+)") do r[k] = v end
    r.INTERVAL = tonumber(r.INTERVAL) or 1
    r.COUNT = tonumber(r.COUNT)
    if r.UNTIL then r.UNTIL = parseDT(r.UNTIL) end
    if r.BYDAY then
        local days = {}
        for code in r.BYDAY:gmatch("%a%a") do
            if WEEKDAYS[code] then days[WEEKDAYS[code]] = true end
        end
        r.BYDAY = next(days) and days or nil
    end
    return r
end

local function addPeriod(t, freq, n)
    local d = os.date("*t", t)
    if freq == "DAILY" then d.day = d.day + n
    elseif freq == "WEEKLY" then d.day = d.day + 7 * n
    elseif freq == "MONTHLY" then d.month = d.month + n
    elseif freq == "YEARLY" then d.year = d.year + n
    else return nil end
    d.isdst = nil
    return os.time(d)
end

-- Occurrences of one event that start within [from, to).
local function occurrences(ev, from, to)
    local out = {}
    local duration = ev.duration or 0
    if not ev.rrule then
        if ev.start < to and ev.start + math.max(duration, 1) > from then
            table.insert(out, ev.start)
        end
        return out
    end
    local r = ev.rrule
    local freq = r.FREQ
    local count = 0
    local t = ev.start
    local guard = 0
    -- Long-running daily/weekly series without COUNT: jump close to the window first.
    if not r.COUNT and (freq == "DAILY" or freq == "WEEKLY") and t < from then
        local period = (freq == "DAILY" and 86400 or 604800) * r.INTERVAL
        local k = math.floor((from - t) / period) - 1
        if k > 0 then t = addPeriod(t, freq, k * r.INTERVAL) end
    end
    while t and t < to and guard < 5000 do
        guard = guard + 1
        if r.UNTIL and t > r.UNTIL then break end
        if freq == "WEEKLY" and r.BYDAY then
            -- expand each weekday of this week
            local wd = os.date("*t", t).wday
            for day = 1, 7 do
                if r.BYDAY[day] then
                    local d = os.date("*t", t)
                    d.day = d.day + (day - wd)
                    d.isdst = nil
                    local occ = os.time(d)
                    if occ >= ev.start and (not r.UNTIL or occ <= r.UNTIL) then
                        count = count + 1
                        if r.COUNT and count > r.COUNT then return out end
                        if occ < to and occ + math.max(duration, 1) > from then table.insert(out, occ) end
                    end
                end
            end
        else
            count = count + 1
            if r.COUNT and count > r.COUNT then break end
            if t + math.max(duration, 1) > from then table.insert(out, t) end
        end
        t = addPeriod(t, freq, r.INTERVAL)
    end
    return out
end

--- Parse ICS text, return events overlapping the next `days` days (sorted).
function ICS.upcoming(text, days, now)
    now = now or os.time()
    local today = os.date("*t", now)
    local from = os.time{ year = today.year, month = today.month, day = today.day, hour = 0 }
    local to = from + (days or 7) * 86400
    local events = {}
    text = unfold(text or "")
    for block in text:gmatch("BEGIN:VEVENT(.-)END:VEVENT") do
        local ev = {}
        local dtend
        for line in block:gmatch("[^\n]+") do
            local name, params, value = line:match("^([%w%-]+)([^:]*):(.*)$")
            if name == "SUMMARY" then ev.summary = unescape(value)
            elseif name == "DTSTART" then ev.start, ev.all_day = parseDT(value, params)
            elseif name == "DTEND" then dtend = parseDT(value, params)
            elseif name == "RRULE" then ev.rrule = parseRule(value)
            elseif name == "STATUS" and value == "CANCELLED" then ev.cancelled = true
            end
        end
        if ev.start and not ev.cancelled then
            ev.duration = dtend and (dtend - ev.start) or (ev.all_day and 86400 or 0)
            for __, occ in ipairs(occurrences(ev, from, to)) do
                -- skip timed events that already finished today
                local finished = not ev.all_day and (occ + math.max(ev.duration, 0)) < now
                if not finished then
                    table.insert(events, { start = occ, all_day = ev.all_day, summary = ev.summary or "(untitled)" })
                end
            end
        end
    end
    table.sort(events, function(a, b)
        if a.start == b.start then return (a.all_day and 0 or 1) < (b.all_day and 0 or 1) end
        return a.start < b.start
    end)
    return events
end

return ICS
