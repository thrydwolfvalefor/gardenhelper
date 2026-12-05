-- =====================================================================
-- capture.lua - GardenHelper module (v2.34.0): event packet capture and
-- step timing - step 1 of "fast mode" (packets instead of menus).
--
-- //gh capture on|off|status - logs every packet the garden menus use,
--   plus the chat lines, GardenHelper's own lines and every key it
--   presses, to data/event_packets.log. Stays on through reloads and
--   character changes (data/capture.lua) until //gh capture off.
-- //gh capture mark <text> - writes a note into the log (e.g. "edge:
--   inventory full") so an unusual case is easy to find later.
-- Step timing (always on, capture or not): every //gh full logs how long
--   each step took (one chat line at the end) and appends it to
--   data/timing.log - the baseline to compare fast mode against.
--
-- Loaded by GardenHelper.lua (state.cap); returns the API below.
-- =====================================================================
return function(gh)

local config, state = gh.config, gh.state
local log, error_log = gh.log, gh.error_log

local M = {version = '1.2.0'}
local DATA_DIR = windower.addon_path .. 'data/'
local LOG_FILE = DATA_DIR .. 'event_packets.log'
local FLAG_FILE = DATA_DIR .. 'capture.lua'
local TIMING_FILE = DATA_DIR .. 'timing.log'

-- Packets the garden's talks, menus, trades, item uses, shops and
-- results go through. 0x020 / 0x01F (inventory) are logged short.
local OUT = {
    [0x01A] = 'action/talk', [0x036] = 'trade', [0x037] = 'use item', [0x05B] = 'menu choice',
    [0x05C] = 'event update', [0x083] = 'shop buy', [0x084] = 'shop appraise', [0x085] = 'shop sell',
    [0x032] = 'trade request', [0x033] = 'trade confirm',
    [0x04D] = 'delivery box',   -- v1.2.0 (mail timing)
}
local IN = {
    [0x032] = 'event start', [0x033] = 'event start (string)', [0x034] = 'event menu',
    [0x05C] = 'event update', [0x052] = 'event release', [0x02A] = 'message (special)',
    [0x036] = 'npc message', [0x027] = 'message (string)', [0x029] = 'action message',
    [0x02D] = 'message (kill/exp)', [0x053] = 'system message', [0x065] = 'reposition',
    [0x03C] = 'shop list', [0x03E] = 'shop open', [0x03D] = 'shop sold', [0x01F] = 'item assign',
    [0x020] = 'item update', [0x01E] = 'item count', [0x025] = 'item trade result', [0x058] = 'target lock',
    [0x038] = 'entity animation',
    [0x00A] = 'zone in', [0x01D] = 'inventory done',   -- v1.1.0 (fast arrival check)
    [0x04B] = 'delivery box',   -- v1.2.0 (mail timing)
}
local SHORT = {[0x01F] = true, [0x020] = true, [0x01E] = true}

M.on = false
local clock0 = os.clock()

local function stamp()
    return os.date('%Y-%m-%d %H:%M:%S') .. string.format(' +%9.3f', os.clock() - clock0)
end

local function write(line)
    local f = io.open(LOG_FILE, 'a')
    if f then f:write(line .. '\n') f:close() end
end

local function hex(data)
    return (data:gsub('.', function(c) return string.format('%02X ', c:byte()) end))
end

local function char_name()
    local p = windower.ffxi.get_player()
    return p and p.name or '?'
end

local function mob_name_by_index(index)
    index = tonumber(index)
    if not index or index == 0 then return nil end
    local m = windower.ffxi.get_mob_by_index(index)
    return m and m.name or nil
end

local function header(why)
    local info = windower.ffxi.get_info()
    write('')
    write('==== capture ' .. why .. ' ' .. os.date('%Y-%m-%d %H:%M:%S') .. ' (' .. char_name() .. ', zone ' ..
        tostring(info and info.zone or '?') .. ', GardenHelper v' .. tostring(_addon and _addon.version or '?') .. ') ====')
end

local function save_flag()
    if windower.dir_exists and not windower.dir_exists(DATA_DIR) and windower.create_dir then pcall(windower.create_dir, DATA_DIR) end
    local f = io.open(FLAG_FILE, 'w')
    if f then f:write('return {on = ' .. tostring(M.on) .. '}\n') f:close() end
end

local function load_flag()
    local chunk = loadfile(FLAG_FILE)
    if not chunk then return false end
    local ok, t = pcall(chunk)
    return ok and type(t) == 'table' and t.on == true
end

-- One packet line (+ raw hex) in the log.
local function write_packet(dir, id, data, injected, blocked)
    local label = (dir == 'outgoing' and OUT or IN)[id] or ''
    -- v1.1.0: GH = injected by an addon (fast mode), HELD = kept from the client
    local flag = (injected and 'GH ' or '') .. (blocked and 'HELD ' or '')
    local line = stamp() .. string.format('  %s 0x%03X %-18s %s', dir == 'outgoing' and 'OUT' or 'IN ', id, label, flag)
    local ok, packets = pcall(require, 'packets')
    local p
    if ok and packets then
        local ok2, parsed = pcall(packets.parse, dir, data)
        if ok2 and type(parsed) == 'table' then p = parsed end
    end
    if p then
        local parts = {}
        for k, v in pairs(p) do
            if type(k) == 'string' and k:sub(1, 1) ~= '_' then
                if type(v) == 'string' then v = hex(v) end
                table.insert(parts, k .. '=' .. tostring(v))
            end
        end
        table.sort(parts)
        line = line .. table.concat(parts, ', ')
        -- names, so the log reads without looking ids up
        local who = mob_name_by_index(p['Target Index'] or p['NPC Index'] or p['Actor Index'])
        if who then line = line .. '  [' .. who .. ']' end
        local item_id = tonumber(p['Item'])
        if item_id and item_id > 0 then
            local ok3, res = pcall(require, 'resources')
            local it = ok3 and res.items[item_id]
            if it then line = line .. '  {' .. it.en .. '}' end
        end
    end
    if id == 0x00A then line = stamp() .. '  IN  0x00A zone in' end
    if not SHORT[id] and id ~= 0x00A then line = line .. '\n      raw: ' .. hex(data) end
    write(line)
end

windower.register_event('outgoing chunk', function(id, data, modified, injected, blocked)
    if M.on and OUT[id] then pcall(write_packet, 'outgoing', id, data, injected, blocked) end
end)

windower.register_event('incoming chunk', function(id, data, modified, injected, blocked)
    if M.on and IN[id] then pcall(write_packet, 'incoming', id, data, injected, blocked) end
end)

-- Chat lines (color codes stripped). GardenHelper's own lines come in
-- through M.note('GH', ...) instead, so they are skipped here.
local function clean(text)
    text = tostring(text or '')
    text = text:gsub('[\30\31].', ''):gsub('\127.', ''):gsub('[%c]', ' ')
    return text
end

windower.register_event('incoming text', function(original, modified, original_mode)
    if not M.on then return end
    local text = clean(original)
    if text == '' or text:find('GardenHelper:', 1, true) then return end
    pcall(write, stamp() .. '  CHAT (' .. tostring(original_mode) .. ') ' .. text)
end)

-- GardenHelper's own lines, key presses, /item uses, step markers.
function M.note(kind, text)
    if not M.on then return end
    pcall(write, stamp() .. '  ' .. kind .. ' ' .. clean(text))
end

function M.set(on)
    if on and not M.on then
        M.on = true
        header('ON')
    elseif not on and M.on then
        header('OFF')
        M.on = false
    end
    save_flag()
end

function M.mark(text)
    if not M.on then
        error_log('Capture is off - //gh capture on first.')
        return
    end
    write(stamp() .. '  #### MARK: ' .. clean(text))
    log('Capture mark written: ' .. clean(text))
end

function M.status()
    local size
    local f = io.open(LOG_FILE, 'r')
    if f then size = f:seek('end') f:close() end
    log('Packet capture is ' .. (M.on and 'ON' or 'OFF') .. ' - data/event_packets.log' ..
        (size and string.format(' (%.1f MB)', size / 1048576) or ' (not created yet)') ..
        '. //gh capture on|off, //gh capture mark <note>.')
end

-- ---- Step timing (every //gh full) ----
local run = nil

function M.run_begin(label)
    run = {label = label or 'full', started = os.clock(), started_at = os.date('%Y-%m-%d %H:%M:%S'), steps = {}, open = {}}
    M.note('>>>>', 'RUN ' .. run.label .. ' start')
end

function M.step_begin(name)
    if not run then return end
    run.open[name] = os.clock()
    M.note('>>>', 'STEP ' .. name .. ' start')
end

function M.step_end(name)
    if not run or not run.open[name] then return end
    local secs = os.clock() - run.open[name]
    run.open[name] = nil
    -- the same step can run more than once (sell): add them up
    local found
    for _, s in ipairs(run.steps) do
        if s.name == name then s.secs, s.count, found = s.secs + secs, s.count + 1, true break end
    end
    if not found then table.insert(run.steps, {name = name, secs = secs, count = 1}) end
    M.note('<<<', string.format('STEP %s done in %.1fs', name, secs))
end

-- Runs fn(...) as step name; returns what fn returns.
-- (no pcall: the steps sleep/yield; an error just leaves the step open)
function M.step(name, fn, ...)
    M.step_begin(name)
    local r = {fn(...)}
    M.step_end(name)
    return unpack(r, 1, table.maxn(r))
end

function M.run_end(result)
    if not run then return end
    local total = os.clock() - run.started
    local parts = {}
    for _, s in ipairs(run.steps) do
        if s.secs >= 0.5 then
            table.insert(parts, string.format('%s %ds', s.name .. (s.count > 1 and ('x' .. s.count) or ''), math.floor(s.secs + 0.5)))
        end
    end
    local line = string.format('%s total %ds', run.label, math.floor(total + 0.5)) .. (#parts > 0 and (' - ' .. table.concat(parts, ', ')) or '')
    log('Timing: ' .. line .. (result and (' (' .. result .. ')') or ''))
    local f = io.open(TIMING_FILE, 'a')
    if f then
        f:write(run.started_at .. '  ' .. char_name() .. '  v' .. tostring(_addon and _addon.version or '?') ..
            '  ' .. line .. (result and (' (' .. result .. ')') or '') .. '\n')
        f:close()
    end
    M.note('<<<<', 'RUN ' .. run.label .. ' end - ' .. line)
    run = nil
end

-- On after a reload / character change if it was on before.
M.on = load_flag()
if M.on then
    coroutine.schedule(function() header('ON (reloaded)') end, 1)
end
windower.register_event('login', function()
    if M.on then coroutine.schedule(function() header('ON (login)') end, 5) end
end)

state.cap_note = M.note
return M

end
