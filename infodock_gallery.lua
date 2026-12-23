--[[--
Gallery for Infodock: a new picture every time the gallery page is shown.

Pictures come from Wikimedia Commons: featured landscape photos, featured paintings
and a short list of famous paintings. Each picture gets a caption (title, a short
description, a fact from the Wikipedia article it links to, and its credit).

A small queue of pictures is downloaded ahead of time, so showing the next one is
instant. Category lists are cached for a month to keep requests to Wikimedia low.
--]]--

local LuaSettings = require("luasettings")
local lfs = require("libs/libkoreader-lfs")
local logger = require("logger")
local Data = require("infodock_data")
local ART = require("infodock_art")
local _ = require("gettext")
local T = require("ffi/util").template

local COMMONS_API = "https://commons.wikimedia.org/w/api.php"
local POOL_MAX_AGE = 30 * 86400
local QUEUE_SIZE = 2
local RECENT_MAX = 150
local BACKOFF = 15 * 60 -- after Wikimedia says "too many requests"

local LANDSCAPE_CATS = {
    "Featured pictures of landscapes", "Featured pictures of mountains", "Featured pictures of lakes",
    "Featured pictures of waterfalls", "Featured pictures of beaches", "Featured pictures of forests",
    "Featured pictures of sunsets", "Featured pictures of coasts",
}
local PAINTING_CATS = {
    "Featured pictures of paintings from France", "Featured pictures of paintings from the Netherlands",
    "Featured pictures of paintings from Italy", "Featured pictures of paintings from Spain",
    "Featured pictures of paintings from the United Kingdom", "Featured pictures of paintings from the United States",
    "Featured pictures of paintings from Germany", "Featured pictures of paintings from Japan",
    "Featured pictures of paintings from Russia", "Featured pictures of paintings from Norway",
    "Featured pictures of paintings from Poland", "Featured pictures of paintings from Sweden",
    "Featured pictures of paintings from Belgium", "Featured pictures of paintings from Austria",
    "Featured pictures of Christian paintings",
}
-- Share of paintings taken from the hand-picked list of famous ones.
local FAMOUS_SHARE = 0.3

local Gallery = {}
Gallery.__index = Gallery

function Gallery:new(o)
    o = setmetatable(o or {}, self)
    lfs.mkdir(o.dir)
    o.state = LuaSettings:open(o.dir .. "/state.lua")
    o.queue = o.state:readSetting("queue") or {}
    o.cur = o.state:readSetting("current")
    o.recent = o.state:readSetting("recent") or {}
    o.pools = o.state:readSetting("pools") or {}
    o.last_kind = o.state:readSetting("last_kind")
    o.backoff_until = 0
    math.randomseed(os.time())
    o.counter = o.state:readSetting("counter") or 0
    -- Drop entries whose files disappeared.
    local function exists(it) return it and lfs.attributes(it.path, "mode") == "file" end
    if not exists(o.cur) then o.cur = nil end
    local q = {}
    for __, it in ipairs(o.queue) do if exists(it) then table.insert(q, it) end end
    o.queue = q
    return o
end

function Gallery:save()
    self.state:saveSetting("queue", self.queue)
    self.state:saveSetting("current", self.cur)
    self.state:saveSetting("recent", self.recent)
    self.state:saveSetting("pools", self.pools)
    self.state:saveSetting("last_kind", self.last_kind)
    self.state:saveSetting("counter", self.counter)
    self.state:flush()
end

--- The picture on show (or nil).
function Gallery:current()
    return self.cur
end

--- Move to the next downloaded picture. Returns true if the picture changed.
function Gallery:advance()
    local nxt = table.remove(self.queue, 1)
    if not nxt then return false end
    if self.cur and self.cur.path ~= nxt.path then os.remove(self.cur.path) end
    self.cur = nxt
    self:save()
    return true
end

function Gallery:wantsMore()
    return #self.queue < QUEUE_SIZE and os.time() >= self.backoff_until
end

-------------------------------------------------------------------------------
-- Choosing a picture
-------------------------------------------------------------------------------

local function isRecent(self, title)
    for __, t in ipairs(self.recent) do if t == title then return true end end
    return false
end

local function remember(self, title)
    table.insert(self.recent, title)
    while #self.recent > RECENT_MAX do table.remove(self.recent, 1) end
end

-- One request lists a whole category with image sizes.
function Gallery:pool(cat)
    local p = self.pools[cat]
    if p and os.time() - (p.fetched or 0) < POOL_MAX_AGE then return p.items end
    local url = COMMONS_API .. "?action=query&format=json&formatversion=2"
        .. "&generator=categorymembers&gcmtype=file&gcmlimit=500&prop=imageinfo&iiprop=size%7Cmime"
        .. "&gcmtitle=" .. Data.urlencode("Category:" .. cat)
    local res, err = Data.getJSON(url)
    if not res then return nil, err end
    local items = {}
    local pages = res.query and res.query.pages
    for __, pg in ipairs(type(pages) == "table" and pages or {}) do
        local ii = type(pg.imageinfo) == "table" and pg.imageinfo[1]
        if ii and (ii.mime == "image/jpeg" or ii.mime == "image/png" or ii.mime == "image/tiff")
                and tonumber(ii.width) and tonumber(ii.height) and ii.height > 0 then
            table.insert(items, { pg.title, ii.width, ii.height })
        end
    end
    self.pools[cat] = { fetched = os.time(), items = items }
    return items
end

-- Returns a candidate { title, w, h, kind, famous } or nil, err.
function Gallery:choose(mix)
    local kind
    if mix == "landscapes" or mix == "paintings" then
        kind = mix == "landscapes" and "photo" or "painting"
    else
        kind = self.last_kind == "photo" and "painting" or "photo"
    end

    if kind == "painting" and math.random() < FAMOUS_SHARE then
        for __ = 1, 10 do
            local a = ART[math.random(#ART)]
            local title = "File:" .. a[4]
            if not isRecent(self, title) then
                return { title = title, kind = kind, famous = a }
            end
        end
    end

    local cats = kind == "photo" and LANDSCAPE_CATS or PAINTING_CATS
    local last_err
    for ___ = 1, 3 do
        local cat = cats[math.random(#cats)]
        -- Prefer lists we already have: a new one is a big request.
        if not self.pools[cat] and math.random() < 0.7 then
            local cached = {}
            for __, c in ipairs(cats) do if self.pools[c] then table.insert(cached, c) end end
            if #cached > 0 then cat = cached[math.random(#cached)] end
        end
        local items, err = self:pool(cat)
        if not items then
            last_err = err
            if tostring(err):find("429") then break end
        else
            local ok = {}
            for __, it in ipairs(items) do
                local r = it[2] / it[3]
                local shape_ok = kind == "photo" and (r >= 1.2 and r <= 2.0) or (r >= 0.45 and r <= 2.4)
                if shape_ok and not isRecent(self, it[1]) then table.insert(ok, it) end
            end
            if #ok > 0 then
                local it = ok[math.random(#ok)]
                return { title = it[1], w = it[2], h = it[3], kind = kind }
            end
        end
    end
    return nil, last_err or "no pictures found"
end

-------------------------------------------------------------------------------
-- Caption text
-------------------------------------------------------------------------------

local ABBREVIATIONS = { st = true, mt = true, mr = true, mrs = true, dr = true, ca = true, c = true, approx = true, ["no"] = true }

-- Split text into sentences without breaking on "St." or initials.
local function sentences(text)
    local out, start = {}, 1
    local i = 1
    while true do
        local s, e = text:find("[%.!?][\"'”’%)]*%s+", i)
        if not s then break end
        local word = text:sub(1, s - 1):gsub("[\"'”’%)%]]+$", ""):match("(%w+)$") or ""
        s = e - #text:sub(s, e):match("%s+$") -- keep closing quotes with the sentence
        local nxt = text:sub(e + 1, e + 1)
        if nxt:match("[%u%d\"“]") and #word > 1 and not ABBREVIATIONS[word:lower()] then
            table.insert(out, (text:sub(start, s):gsub("^%s+", "")))
            start = e + 1
        end
        i = e + 1
    end
    local rest = text:sub(start):gsub("^%s+", "")
    if rest ~= "" then table.insert(out, rest) end
    return out
end

-- A fact from a Wikipedia extract: skip the defining first sentence when there's more.
local function factFrom(extract, max_len, keep_first)
    local ss = sentences((extract:gsub("%s*\n+%s*", " ")))
    if #ss == 0 then return nil end
    local from = (#ss > 1 and not keep_first) and 2 or 1
    local fact = ""
    for k = from, #ss do
        local candidate = fact == "" and ss[k] or (fact .. " " .. ss[k])
        if #candidate > max_len then
            if fact == "" then fact = candidate end
            break
        end
        fact = candidate
    end
    if #fact > max_len then
        fact = fact:sub(1, max_len):gsub("[\128-\191]*$", ""):gsub("%s+%S*$", "") .. "…"
    end
    return fact
end

-- "Laguna Colorada, Bolivia, 2016-02-02, DD 71-73 PAN" -> "Laguna Colorada, Bolivia"
local function cleanName(name)
    name = name:gsub("^File:", ""):gsub("%.%w+$", ""):gsub("_", " ")
    name = name:gsub("%s*%([^)]*%d[^)]*%)", "") -- "(2163 m)", "(1853)"
    local parts = {}
    for part in (name .. ","):gmatch("([^,]+),") do
        part = part:gsub("^%s+", ""):gsub("%s+$", "")
        if part ~= "" and not part:find("%d") then table.insert(parts, part) end
    end
    local out = #parts > 0 and table.concat(parts, ", ") or nil
    if not out then
        -- "Rain Vortex Night Jewel Changi Feb 2020 R1" -> "Rain Vortex Night Jewel Changi"
        out = name:match("^(.-)%s+%S*%d") or name
        local months = { jan=1, feb=1, mar=1, apr=1, may=1, jun=1, jul=1, aug=1, sep=1, sept=1, oct=1, nov=1, dec=1,
            january=1, february=1, march=1, april=1, june=1, july=1, august=1, september=1, october=1, november=1, december=1 }
        while true do
            local head, last = out:match("^(.-)%s+(%a+)$")
            if not (head and months[last:lower()]) then break end
            out = head
        end
    end
    out = out:gsub("%(%s*%)", ""):gsub("%s+", " "):gsub("^%s+", ""):gsub("%s+$", "")
    return out
end

-- Painting file names: "Artist - Other artist - Title - Google Art Project" -> "Title"
local function paintingName(file_title, artist)
    local name = file_title:gsub("^File:", ""):gsub("%.%w+$", ""):gsub("_", " ")
    local surname = artist and artist:match("(%S+)$")
    local best
    for part in (name .. " - "):gmatch("(.-)%s+%-%s+") do
        part = part:gsub("^%s+", ""):gsub("%s+$", "")
        local junk = part == "" or part:find("Google") or part:find("^%d") or part:find("Wikimedia")
            or (surname and part:find(surname, 1, true)) or (artist and part == artist)
        if not junk and (not best or #part > #best) then best = part end
    end
    return cleanName(best or name)
end

-- "between 1600 and 1610date QS:P571,..." -> "between 1600 and 1610"
local function cleanDate(s)
    if not s then return nil end
    s = s:gsub("%s*date%s*QS.*$", ""):gsub("date$", ""):gsub("%s+$", "")
    if #s > 28 then s = s:match("c%.%s*%d%d%d%d") or s:match("%d%d%d%d") or s:sub(1, 28) end
    return s ~= "" and s or nil
end

-- First readable chunk of an HTML metadata field, trimmed.
local function plain(html, max_len)
    if type(html) ~= "string" or html == "" then return nil end
    local s = Data.stripHTML(html)
    s = s:gsub("%s*%(.-%)%s*$", "")
    if max_len and #s > max_len then
        s = s:sub(1, max_len):gsub("[\128-\191]*$", ""):gsub("%s+%S*$", "") .. "…"
    end
    return s ~= "" and s or nil
end

local function artistName(html)
    if type(html) ~= "string" then return nil end
    -- Creator templates put the name first; keep the first link's or bdi's text.
    local first = html:match("<bdi>(.-)</bdi>") or html:match("<a[^>]*>(.-)</a>") or html
    local name = Data.stripHTML(first)
    name = name:gsub("%s*%(.*$", ""):gsub("%s+$", "")
    if #name > 60 then name = name:sub(1, 60):gsub("%s+%S*$", "") end
    return name ~= "" and name or nil
end

-- Titles in other languages come as several blocks; keep the English one.
local function englishTitle(html)
    if type(html) ~= "string" or html == "" then return nil end
    local en = html:match('lang="en"[^>]*>(.-)</div>')
    local t = Data.stripHTML(en or html)
    t = t:gsub("^%a+:%s+", "") -- a leading "Norwegian: "
    t = t:gsub("%s+/%s+.*$", "") -- "Title / other title"
    t = t:gsub("^%s+", ""):gsub("%s+$", "")
    if #t > 90 then t = t:sub(1, 90):gsub("[\128-\191]*$", ""):gsub("%s+%S*$", "") .. "…" end
    return t ~= "" and t or nil
end

-- Look up several Wikipedia articles in one request.
-- Returns a list of { title, description, extract, place } in the order asked.
local function wikiPages(titles)
    if #titles == 0 then return {} end
    local url = "https://en.wikipedia.org/w/api.php?action=query&format=json&formatversion=2&redirects=1"
        .. "&prop=coordinates%7Cextracts%7Cdescription%7Cpageprops&ppprop=disambiguation"
        .. "&exintro=1&explaintext=1&exlimit=max"
        .. "&titles=" .. Data.urlencode(table.concat(titles, "|"))
    local res = Data.getJSON(url)
    local q = type(res) == "table" and res.query or {}
    local map = {}
    for __, key in ipairs({ "normalized", "redirects" }) do
        for ___, r in ipairs(type(q[key]) == "table" and q[key] or {}) do map[r.from] = r.to end
    end
    local by_title = {}
    for __, pg in ipairs(type(q.pages) == "table" and q.pages or {}) do
        if not pg.missing and not (pg.pageprops and pg.pageprops.disambiguation)
                and type(pg.extract) == "string" and pg.extract ~= "" then
            by_title[pg.title] = {
                title = pg.title,
                description = type(pg.description) == "string" and pg.description or nil,
                extract = pg.extract,
                place = type(pg.coordinates) == "table" and #pg.coordinates > 0,
            }
        end
    end
    local out, seen = {}, {}
    for __, t in ipairs(titles) do
        local final = map[map[t] or t] or map[t] or t
        local pg = by_title[final]
        if pg and not seen[pg.title] then
            seen[pg.title] = true
            table.insert(out, pg)
        end
    end
    return out
end

local function capitalise(s)
    return s and (s:sub(1, 1):upper() .. s:sub(2)) or nil
end

-------------------------------------------------------------------------------
-- Fetching one picture
-------------------------------------------------------------------------------

--- Download one more picture into the queue. screen_w/h are the landscape screen size.
function Gallery:fetchOne(mix, screen_w, screen_h)
    if os.time() < self.backoff_until then return nil, "waiting (too many requests)" end
    local function fail(err)
        if tostring(err):find("429") then self.backoff_until = os.time() + BACKOFF end
        self:save()
        return nil, err
    end

    local pick, err = self:choose(mix)
    if not pick then return fail(err) end
    remember(self, pick.title)

    -- Cover the screen with photos of a similar shape; fit everything else.
    local cover = false
    local tw, th = screen_w, screen_h
    if pick.kind == "photo" and pick.w then
        local r, sr = pick.w / pick.h, screen_w / screen_h
        if r / sr <= 1.35 and sr / r <= 1.35 then
            cover = true
            tw, th = math.max(screen_w, math.ceil(screen_h * r)), nil
        end
    end

    local url = COMMONS_API .. "?action=query&format=json&formatversion=2&redirects=1"
        .. "&prop=imageinfo&iiprop=url%7Cextmetadata&iiextmetadatalanguage=en"
        .. "&iiextmetadatafilter=ObjectName%7CImageDescription%7CArtist%7CDateTimeOriginal%7CLicenseShortName"
        .. "&iiurlwidth=" .. math.floor(tw) .. (th and ("&iiurlheight=" .. math.floor(th)) or "")
        .. "&titles=" .. Data.urlencode(pick.title)
    local res, err2 = Data.getJSON(url)
    if not res then return fail(err2) end
    local pg = res.query and res.query.pages and res.query.pages[1]
    local ii = pg and type(pg.imageinfo) == "table" and pg.imageinfo[1]
    if not ii or type(ii.thumburl) ~= "string" then return fail("image not found") end
    local meta = type(ii.extmetadata) == "table" and ii.extmetadata or {}
    local function field(k) return type(meta[k]) == "table" and meta[k].value or nil end

    local desc_html = field("ImageDescription") or ""
    local item = { kind = pick.kind, cover = cover, w = tonumber(ii.thumbwidth), h = tonumber(ii.thumbheight),
        source = "https://commons.wikimedia.org/wiki/" .. pick.title:gsub(" ", "_") }
    local license = plain(field("LicenseShortName"), 30)
    local artist = artistName(field("Artist"))

    -- Candidate Wikipedia articles: the subject first, then everything the description links to.
    local candidates = {}
    local function add(t)
        if t and t ~= "" and #candidates < 12 then table.insert(candidates, t) end
    end
    if pick.famous then
        local a = pick.famous
        item.title, item.subtitle, item.credit = a[1], a[3] and (a[2] .. "  ·  " .. a[3]) or a[2], a[5]
        add(a[1]); add(a[2])
    elseif pick.kind == "painting" then
        item.title = englishTitle(field("ObjectName")) or paintingName(pick.title, artist)
        local date = cleanDate(plain(field("DateTimeOriginal"), 80))
        item.subtitle = artist and (date and (artist .. "  ·  " .. date) or artist) or date
        item.credit = license
        add(item.title); add(artist)
    else
        item.title = cleanName(englishTitle(field("ObjectName")) or pick.title)
        item.credit = artist and (license and T(_("Photo: %1  ·  %2"), artist, license) or T(_("Photo: %1"), artist)) or license
    end
    for link in desc_html:gmatch('href="[^"]-en%.wikipedia%.org/wiki/([^"#?]+)"') do
        local util = require("util")
        add((util.urlDecode and util.urlDecode(link) or link):gsub("_", " "))
    end

    local pages = wikiPages(candidates)
    local subject, about_subject
    if pick.kind == "photo" then
        -- The place: the first linked article with map coordinates.
        for __, page in ipairs(pages) do
            if page.place then subject = page break end
        end
        if subject then
            item.title = subject.title
            item.subtitle = capitalise(subject.description)
            about_subject = true
        else
            -- No place found: the photo's own description becomes the fact below,
            -- unless a linked article (a landform, a plant) has something to say.
            subject = pages[1]
        end
    else
        subject = pages[1]
        about_subject = subject and item.title and subject.title:lower() == item.title:lower()
    end
    if subject then
        -- About the subject itself: skip its first, defining sentence. About something
        -- related (the artist, a landform): keep it, since it says what it is about.
        item.fact = factFrom(subject.extract, 260, not about_subject)
    end
    if not item.fact and pick.kind == "photo" then
        local d = plain(desc_html, 200)
        if d and d ~= item.title and d ~= item.subtitle then item.fact = d end
    end

    self.counter = self.counter + 1
    item.path = string.format("%s/pic_%d.jpg", self.dir, self.counter)
    local ok, err3 = Data.httpGet(ii.thumburl, { Accept = "image/jpeg, image/*" }, item.path)
    if not ok then return fail(err3) end
    table.insert(self.queue, item)
    self.last_kind = pick.kind
    self:save()
    logger.info("Infodock: queued picture", item.title)
    return item
end

-- Exposed for tests.
Gallery._sentences = sentences
Gallery._factFrom = factFrom
Gallery._cleanName = cleanName
Gallery._paintingName = paintingName
Gallery._cleanDate = cleanDate
Gallery._englishTitle = englishTitle

return Gallery
