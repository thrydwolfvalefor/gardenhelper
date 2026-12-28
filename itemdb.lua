-- =====================================================================
-- itemdb.lua - GardenHelper module (v2.60.0): item lookups without
-- Windower's res.items in memory.
--
-- Windower's res.items holds all ~23,800 items (English + Japanese names,
-- long names, flags...) as Lua tables: about 25 MB in EACH addon that
-- touches it, kept until the addon unloads. GardenHelper and MuleLogger
-- only ever need a handful of items at a time.
--
-- Here the items live on disk instead: data/items_lite.dat, one fixed-size
-- line per item id (id, name, long name, stack, flags, category, type), so
-- an id is one seek + one small read. Recently used items stay in a small
-- cache (cleared past CACHE_MAX). The file is built from Windower's
-- res/items.lua the first time (about a second, once) and again when that
-- file changes size (a Windower resources update).
--
-- Works like res.items for what GardenHelper / MuleLogger use:
--   ITEMS[id]                   -> {id, en, enl, name, stack, flags, category, type} or nil
--   ITEMS:with('en'|'enl'|'name'|'id', value) -> first match or nil
--   ITEMS.find(text)            -> by id, exact name, long name, or any case
-- flags is a set of names like Windower's ({['No Delivery'] = true, ...}),
-- plus .bits (the raw number) and 'Mail to Account' for 0x0010.
--
-- Loaded with loadfile by GardenHelper.lua and MuleLogger.lua (each gets
-- its own copy and cache - Windower addons don't share memory).
-- =====================================================================

local M = {}

local WPATH = (windower and windower.windower_path) or ''
M.RES_FILE = WPATH .. 'res/items.lua'
M.DAT_FILE = WPATH .. 'addons/GardenHelper/data/items_lite.dat'
local REC = 96              -- bytes per item line (longest is ~80)
local MAGIC = 'GHITEMDB1'
local CACHE_MAX = 400       -- items kept in memory before the cache is cleared
local GIL = {id = 65535, en = 'Gil', enl = 'gil', name = 'Gil', stack = 1, category = 'Gil', type = 0, flags = {bits = 0}}

local FLAG_NAMES = {
    [0x0001] = 'Wall-mounted', [0x0002] = 'Flag01', [0x0004] = 'Obtainable from Goblin Box',
    [0x0008] = 'Usable inside Mog Garden', [0x0010] = 'Can Send POL', [0x0020] = 'Inscribable',
    [0x0040] = 'No Auction', [0x0080] = 'Scroll', [0x0100] = 'Linkshell', [0x0200] = 'Usable',
    [0x0400] = 'NPC Tradeable', [0x0800] = 'Equippable', [0x1000] = 'No NPC Sale',
    [0x2000] = 'No Delivery', [0x4000] = 'No PC Trade', [0x8000] = 'Rare',
}

local cache, cache_n = {}, 0
local fh = nil              -- open read handle on the .dat file
local max_id = 0

local function file_size(path)
    local f = io.open(path, 'rb')
    if not f then return nil end
    local n = f:seek('end')
    f:close()
    return n
end

local function flag_set(bits)
    local s = {bits = bits}
    local b = 1
    while b <= 0x8000 do
        if math.floor(bits / b) % 2 == 1 then s[FLAG_NAMES[b]] = true end
        b = b * 2
    end
    if s['Can Send POL'] then s['Mail to Account'] = true end
    if s['No Auction'] and s['No NPC Sale'] and s['No PC Trade'] then s['Exclusive'] = true end
    return s
end

local function clean(v)
    return (tostring(v or ''):gsub('[\t\r\n]', ' '))
end

local function pad(line)
    if #line > REC - 1 then line = line:sub(1, REC - 1) end
    return line .. string.rep(' ', REC - 1 - #line) .. '\n'
end

-- Builds data/items_lite.dat from res/items.lua. The full table exists only
-- inside this function; it is dropped and collected before returning.
function M.build()
    if fh then fh:close() fh = nil end
    local size = file_size(M.RES_FILE)
    local chunk = size and loadfile(M.RES_FILE)
    if not chunk then return false, 'cannot read ' .. M.RES_FILE end
    local ok, t = pcall(chunk)
    chunk = nil
    if not ok or type(t) ~= 'table' then return false, 'res/items.lua did not load' end
    local top = 0
    for id in pairs(t) do
        if type(id) == 'number' and id < 65535 and id > top then top = id end
    end
    local tmp = M.DAT_FILE .. '.tmp'
    local f = io.open(tmp, 'wb')
    if not f then t = nil collectgarbage('collect') return false, 'cannot write ' .. tmp end
    f:write(pad(MAGIC .. '\t' .. size .. '\t' .. top))
    local buf, n = {}, 0
    for id = 1, top do
        local r = t[id]
        if type(r) == 'table' and r.en then
            buf[#buf + 1] = pad(table.concat({id, clean(r.en), clean(r.enl), tonumber(r.stack) or 1,
                tonumber(r.flags) or 0, clean(r.category), tonumber(r.type) or 0}, '\t'))
        else
            buf[#buf + 1] = pad('')
        end
        n = n + 1
        if n >= 1000 then f:write(table.concat(buf)) buf, n = {}, 0 end
    end
    f:write(table.concat(buf))
    f:close()
    t, buf = nil, nil
    os.remove(M.DAT_FILE)
    os.rename(tmp, M.DAT_FILE)
    collectgarbage('collect')
    return true
end

-- Opens the .dat file, building it when missing or out of date.
local function ensure()
    if fh then return true end
    local f = io.open(M.DAT_FILE, 'rb')
    local head = f and f:read(REC) or ''
    local magic, size, top = head:match('^(%S+)\t(%d+)\t(%d+)')
    if not f or magic ~= MAGIC or tonumber(size) ~= file_size(M.RES_FILE) then
        if f then f:close() end
        local ok, err = M.build()
        if not ok then
            if windower and windower.add_to_chat then windower.add_to_chat(167, 'itemdb: [ERROR] ' .. tostring(err)) end
            return false
        end
        f = io.open(M.DAT_FILE, 'rb')
        head = f and f:read(REC) or ''
        magic, size, top = head:match('^(%S+)\t(%d+)\t(%d+)')
        if not f or magic ~= MAGIC then return false end
    end
    fh = f
    max_id = tonumber(top) or 0
    return true
end

local function parse(line)
    local id, en, enl, stack, flags, cat, typ = line:match('^(%d+)\t([^\t]*)\t([^\t]*)\t(%d+)\t(%d+)\t([^\t]*)\t(%-?%d+)')
    if not id then return nil end
    return {id = tonumber(id), en = en, enl = enl, name = en, stack = tonumber(stack),
        flags = flag_set(tonumber(flags)), category = cat, type = tonumber(typ)}
end

local function remember(id, r)
    if cache_n >= CACHE_MAX then cache, cache_n = {}, 0 end
    cache[id] = r or false
    cache_n = cache_n + 1
end

function M.get(id)
    id = tonumber(id)
    if not id then return nil end
    if id == 65535 then return GIL end
    local c = cache[id]
    if c ~= nil then return c or nil end
    if not ensure() or id < 1 or id > max_id then return nil end
    fh:seek('set', id * REC)
    local r = parse(fh:read(REC) or '')
    remember(id, r)
    return r
end

-- Every record whose field (2 = en, 3 = enl) equals value; plain = exact
-- case, else any case. Reads the file in 96 KB pieces (no table kept).
local function scan(value, cols, any_case)
    if not ensure() then return nil end
    local want = any_case and value:lower() or value
    local needle = '\t' .. want .. '\t'
    fh:seek('set', REC)
    local base = REC
    local piece = REC * 1024
    while true do
        local data = fh:read(piece)
        if not data or data == '' then break end
        local hay = any_case and data:lower() or data
        local from = 1
        while true do
            local s = hay:find(needle, from, true)
            if not s then break end
            local rec_start = math.floor((s - 1) / REC) * REC + 1
            local line = data:sub(rec_start, rec_start + REC - 1)
            local r = parse(line)
            if r then
                local v = cols == 3 and r.enl or r.en
                if (any_case and v:lower() or v) == want then
                    remember(r.id, r)
                    return r
                end
            end
            from = rec_start + REC
        end
        base = base + #data
    end
    return nil
end

function M.with(_, field, value)
    if value == nil then return nil end
    if field == 'id' then return M.get(value) end
    value = tostring(value)
    if value == 'Gil' and field ~= 'enl' then return GIL end
    if field == 'enl' then return scan(value, 3, false) end
    return scan(value, 2, false)
end

-- //gh mailitem style lookup: id, exact name, long name, then any case.
function M.find(text)
    text = tostring(text or ''):gsub('^%s+', ''):gsub('%s+$', '')
    if text == '' then return nil end
    local id = tonumber(text)
    if id then return M.get(id) end
    return scan(text, 2, false) or scan(text, 3, false) or scan(text, 2, true) or scan(text, 3, true)
end

function M.clear()
    cache, cache_n = {}, 0
end

function M.close()
    if fh then fh:close() fh = nil end
    M.clear()
end

-- ITEMS[id] / ITEMS:with(...) like res.items.
return setmetatable(M, {__index = function(_, k)
    if type(k) == 'number' then return M.get(k) end
    return nil
end})
