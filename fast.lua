-- =====================================================================
-- fast.lua - GardenHelper module (v2.35.0): "fast mode" - the garden's
-- menus answered with packets instead of key presses.
--
-- Built from Mark's retail capture (Fishvf, 2026-11-30,
-- data/event_packets.log). Every interaction works the same way:
--   1. talk (outgoing 0x01A, category 0) or trade an item (0x036);
--   2. the game answers with its menu (incoming 0x034 / 0x032) - held
--      back from the client, so no menu or text appears;
--   3. the answer goes back as outgoing 0x05B (menu id, option, the
--      "automated" flag), exactly as the client sends it;
--   4. results come as 0x02A message 39163 (one per item obtained),
--      0x05C (event update) and 0x052 (event release).
-- Anything unexpected (no answer, out of range, an unknown state, a
-- refusal) ends the event cleanly and hands the step back to the normal
-- key-press code, which is still all there.
--
-- What the capture showed (menu ids are read from each packet, not
-- assumed):
--   Furrow talk (menus 1012-1014): params p0 = rank, p1 = seed item id
--     (low 16 bits) + fertilizer item id (high 16), p3 = seconds left,
--     p4 = sprouts left, p7 = 1 empty / 2 growing / 4 ready.
--     Harvest = option 18 automated, then option 18 to end. Exit = 0.
--   Plant: trade the seed -> menu 1006-1008 -> option 16 (yes).
--   Fertilize a furrow: trade -> menu 1009-1011 -> option 17 (yes).
--     Refused ("There is no need...") = 0x02A message, no menu.
--   Vein (option 1) / Grove (option 0): talk -> p0 rank, p1 fertilizer,
--     p2 times left. Each dig = that option automated -> items + 0x05C
--     (p3 = times left). Keep digging while every other 0x05C value is 0
--     (otherwise the node moved / the fertilizer ran out), then the same
--     option not automated ends it. Nothing left = 0x052 type 0 at once.
--   Pond / Net: talk -> option 0 (not automated) = the whole catch.
--   Flotsam: talk -> 0x032 -> option 1 automated -> items -> option 1.
--     Already taken = 0x052 type 0 at once.
--   Node fertilizer: trade -> its menu -> option 0.
--   Green Thumb Moogle: menu 1016, option 255 = the Buy/Sell shop.
--   Crystals: trade -> menu 1093 -> option 0 automated -> option 0.
--   Mog Dinghy: garden menu 1015 / Port menu 896, option 1.
--   Arrival: the client sends 0x01A category 20 once the zone is drawn;
--     inventory follows (0x020 ... 0x01D); the garden's arrival event
--     (menu 1000) ends with 0x052. Ready ~20s after zoning, not 45s.
--
-- //gh fast on|off|status, //gh fast <step> on|off (saved in data/fast.lua)
-- Steps: arrival, furrow, vein, grove, pond, net, flotsam, nodefert,
-- sell, crystals, dinghy.
-- =====================================================================
return function(gh)

local config, state = gh.config, gh.state
local log, debug_log, error_log = gh.log, gh.debug_log, gh.error_log
local res = require('resources')

local M = {version = '1.9.0'}
local STEPS = {'arrival', 'furrow', 'vein', 'grove', 'pond', 'net', 'flotsam', 'nodefert', 'sell', 'crystals', 'dinghy', 'books', 'gtmexit'}
local FLAG_FILE = windower.addon_path .. 'data/fast.lua'
local MSG_OBTAINED = 39163

-- ---- settings (data/fast.lua) ----
M.settings = {on = true, steps = {}}
do
    local chunk = loadfile(FLAG_FILE)
    if chunk then
        local ok, t = pcall(chunk)
        if ok and type(t) == 'table' then
            M.settings.on = t.on ~= false
            M.settings.steps = type(t.steps) == 'table' and t.steps or {}
        end
    end
end
local function save_settings()
    local f = io.open(FLAG_FILE, 'w')
    if not f then return end
    local parts = {}
    for _, k in ipairs(STEPS) do
        if M.settings.steps[k] == false then table.insert(parts, k .. ' = false') end
    end
    f:write('-- GardenHelper fast mode switches (//gh fast ...)\nreturn {on = ' .. tostring(M.settings.on) ..
        ', steps = {' .. table.concat(parts, ', ') .. '}}\n')
    f:close()
end

function M.enabled(step)
    if config.fast_mode == false or not M.settings.on then return false end
    return M.settings.steps[step] ~= false
end

-- ---- little helpers ----
local function u16(d, i) return d:byte(i) + d:byte(i + 1) * 256 end
local function u32(d, i) return d:byte(i) + d:byte(i + 1) * 256 + d:byte(i + 2) * 65536 + d:byte(i + 3) * 16777216 end
local function le16(n) n = n % 65536 return string.char(n % 256, math.floor(n / 256)) end
local function le32(n) n = n % 4294967296 return le16(n % 65536) .. le16(math.floor(n / 65536)) end
local function params_of(d, from)   -- 8 u32 starting at byte `from` (1-based)
    local p = {}
    for i = 0, 7 do p[i] = u32(d, from + i * 4) end
    return p
end

local function item_name(id, long)
    local it = ITEMS[id]
    if not it then return 'item ' .. tostring(id) end
    return (long and it.enl) or it.en
end
local function with_article(name)
    return (name:match('^[AEIOUaeiou]') and 'an ' or 'a ') .. name
end

function M.free_slots()
    local bag = windower.ffxi.get_items(0)
    if type(bag) ~= 'table' then return 0 end
    local max, used = tonumber(bag.max) or 0, 0
    for i = 1, max do
        local it = bag[i]
        if type(it) == 'table' and it.id and it.id ~= 0 then used = used + 1 end
    end
    return math.max(max - used, 0)
end

local function min_free(kind)
    local t = config.fast_min_free_slots or {}
    return tonumber(t[kind]) or 4
end

-- Main-inventory slot (status 0) holding item_name, or nil.
local function inventory_slot(item_name_wanted)
    local r = ITEMS:with('en', item_name_wanted) or ITEMS:with('enl', item_name_wanted:lower())
    if not r then return nil end
    local bag = windower.ffxi.get_items(0)
    if type(bag) ~= 'table' then return nil end
    for i = 1, tonumber(bag.max) or 0 do
        local it = bag[i]
        if type(it) == 'table' and it.id == r.id and (it.status or 0) == 0 and (it.count or 0) > 0 then
            return i, r.id
        end
    end
    return nil, r.id
end

-- A line in the //gh capture log (capture.lua), when it is on.
local function note(text)
    if state.cap_note then state.cap_note('FAST', text) end
end

local function reply_seconds() return tonumber(config.fast_reply_seconds) or 3 end

-- ---- event sessions ----
-- One at a time. A session watches one NPC: its menu is held back from
-- the client; updates, releases and messages are collected.
M.sess = nil

local function release_client()
    windower.packets.inject_incoming(0x052, string.char(0x52, 0x04, 0, 0, 0, 0, 0, 0))
    coroutine.sleep(0.3)
    windower.packets.inject_incoming(0x052, string.char(0x52, 0x04, 0, 0, 1, 0, 0, 0))
end

-- v1.9.0 (vendors.lua): never leave the player stuck "in an event" after
-- a menu was answered for the client.
function M.free_player()
    local waited = 0
    while waited < 1.5 do
        local p = windower.ffxi.get_player()
        if not p or p.status ~= 4 then return end
        coroutine.sleep(0.25)
        waited = waited + 0.25
    end
    release_client()
end

local function inject_choice(s, option, automated)
    note(string.format('%s: menu %s option %d%s', tostring(s.label), tostring(s.menu), option, automated and ' (automated)' or ''))
    local pkt = string.char(0x5B, 0x0A, 0, 0) .. le32(s.npc_id) .. le32(option) ..
        le16(s.npc_index) .. le16(automated and 1 or 0) .. le16(s.zone) .. le16(s.menu)
    windower.packets.inject_outgoing(0x5B, pkt)
end

local function wait_until(fn, seconds)
    local waited = 0
    while not fn() and waited < seconds do
        coroutine.sleep(0.1)
        waited = waited + 0.1
    end
    return fn()
end

-- Ends an open session: option (not automated), wait for the release.
function M.close(s, option)
    s = s or M.sess
    if not s then return end
    if s.open then
        local rel = s.releases
        inject_choice(s, option or s.exit_option or 0, false)
        wait_until(function() return s.releases > rel end, reply_seconds())
        s.open = false
    end
    if M.sess == s then M.sess = nil end
    -- v1.1.0: the server's own status update usually follows; only
    -- release the client if it is still flagged "in an event" after 1s.
    -- v1.4.0: 0.3s (was 1s - Smithvf: every close cost ~1.3s, ~40 closes a run)
    wait_until(function() local p = windower.ffxi.get_player() return not p or p.status ~= 4 end, tonumber(config.fast_release_wait_seconds) or 0.3)
    local p = windower.ffxi.get_player()
    if p and p.status == 4 then release_client() end
end

-- v1.1.0: before a step goes back to the key path after a fast talk -
-- let the game settle, and target the entity again (the keys need it).
function M.handback(entity)
    coroutine.sleep(tonumber(config.fast_handback_seconds) or 1.5)
    if entity and entity.id and gh.find_entity then
        gh.find_entity(entity.id, entity.name)
    end
end

function M.session_open()
    return M.sess ~= nil and M.sess.open == true
end

-- Ends whatever session is still open (its exit option).
function M.ensure_closed()
    if M.sess then
        if M.sess.open then debug_log('fast: closing the open ' .. tostring(M.sess.label) .. ' menu (option ' .. tostring(M.sess.exit_option or 0) .. ')') end
        M.close(M.sess)
    end
end

-- Starts a session on npc_id, runs action() (sends the talk / trade) and
-- waits for the answer. s.kind: 'menu' (0x034, s.params), 'event'
-- (0x032), 'none' (0x052 type 0 - nothing to do), 'message' (0x02A
-- only - refused, see s.msgs), 'out_of_range', 'timeout'.
local function open(npc_id, label, action, exit_option)
    M.ensure_closed()
    local s = {npc_id = npc_id, label = label, waiting = true, open = false, items = {}, msgs = {}, updates = {},
        releases = 0, exit_option = exit_option or 0, started = os.clock()}
    M.sess = s
    local range0 = state.out_of_range_count or 0
    note('-> ' .. tostring(label))
    action()
    local refused_at
    wait_until(function()
        if not s.waiting then return true end
        -- v1.9.0: a plain shop NPC answers with its shop, no menu
        if state.shop_open then s.kind = 'shop' return true end
        if (state.out_of_range_count or 0) ~= range0 then s.kind = 'out_of_range' return true end
        if #s.msgs > 0 and not refused_at then refused_at = os.clock() end
        if refused_at and os.clock() - refused_at > 0.5 then s.kind = 'message' return true end
        return not state.running
    end, reply_seconds())
    s.waiting = false
    if not s.kind then s.kind = 'timeout' end
    if not s.open and M.sess == s then M.sess = nil end
    if s.open then
        -- watchdog: never leave the server waiting on a menu
        coroutine.schedule(function()
            if M.sess == s and s.open then
                error_log('fast: the ' .. tostring(label) .. ' menu was still open after 30s - closing it.')
                M.close(s)
            end
        end, 30)
    end
    debug_log('fast: ' .. tostring(label) .. ' answered ' .. s.kind .. (s.menu and (' (menu ' .. s.menu .. ')') or ''))
    note(tostring(label) .. ' answered ' .. s.kind .. (s.menu and (' (menu ' .. s.menu .. ', held from the client)') or ''))
    return s
end

local function talk_action(mob)
    return function()
        local pkt = string.char(0x1A, 0x0E, 0, 0) .. le32(mob.id) .. le16(mob.index) .. le16(0) .. le32(0) .. string.rep('\0', 12)
        windower.packets.inject_outgoing(0x1A, pkt)
    end
end

-- v1.3.0 (Mark: book trip - "check directly for a response from the
-- moogle"): talks to npc_id by packet every second until it answers with
-- its menu, which is LEFT to the client (the key steps carry on from the
-- greeting). The answer itself proves the zone is loaded. Returns true,
-- 'range' (out of range) or false (no answer within max_seconds).
function M.talk_passthrough(npc_id, label, max_seconds, hold)
    if not M.enabled('books') then return false end
    local deadline = os.clock() + (max_seconds or 60)
    while os.clock() < deadline do
        local z = M.zone_in
        local mob = windower.ffxi.get_mob_by_id(npc_id)
        if (not z or z.ready) and mob and mob.index and mob.index ~= 0 then
            M.ensure_closed()
            -- v1.6.0: hold = keep the menu from the client (packet-only check)
            local s = {npc_id = npc_id, label = label, waiting = true, open = false, items = {}, msgs = {}, updates = {},
                releases = 0, passthrough = not hold, started = os.clock(), exit_option = 0x40000000}
            M.sess = s
            local range0 = state.out_of_range_count or 0
            note('-> ' .. tostring(label) .. ' (menu left to the client)')
            talk_action(mob)()
            wait_until(function()
                if not s.waiting then return true end
                if (state.out_of_range_count or 0) ~= range0 then s.kind = 'out_of_range' return true end
                return false
            end, 1.5)
            if M.sess == s and not s.open then M.sess = nil end
            if s.kind == 'menu' or s.kind == 'event' then
                note(tostring(label) .. ' answered (menu ' .. tostring(s.menu) .. ') - zone loaded')
                return true
            elseif s.kind == 'out_of_range' then
                return 'range'
            end
        end
        coroutine.sleep(1)
    end
    return false
end

-- v1.6.0: the last menu npc_id sent, as a text key without value 2
-- (value 2 of the Skipper Moogle's menu is your gil). nil = none seen.
function M.menu_sig(npc_id)
    local m = M.last_menu and M.last_menu[npc_id]
    if not m then return nil end
    local p = m.params
    -- v1.8.0: menu + values 0 and 1 only - values 3-7 of the Skipper
    -- Moogle's menu change from one talk to the next (12/1 captures: two
    -- talks seconds apart differed), so the old key never matched.
    return string.format('%d:%08X:%08X', m.menu, p[0], p[1])
end

-- v1.8.0 (Mark's book purchases, Cookvf / Gearvf / Craftvf 12/1): inside
-- the held Skipper Moogle menu, buying book `option` (0-5) = an automated
-- choice; the server answers message 43749 (param 1 = the key item) and
-- an update. Returns the key item id, or false + the last update.
function M.skipper_buy(option)
    local s = M.sess
    if not s or not s.open then return nil end
    local m0, n0 = #s.msgs, #s.updates
    inject_choice(s, option, true)
    wait_until(function() return #s.updates > n0 end, reply_seconds())
    wait_until(function()
        for i = m0 + 1, #s.msgs do if s.msgs[i].id == 43749 then return true end end
        return false
    end, 0.3)
    for i = m0 + 1, #s.msgs do
        if s.msgs[i].id == 43749 then return s.msgs[i].p1, s.updates[#s.updates] end
    end
    return false, s.updates[#s.updates]
end

-- Talks to npc_id (must be loaded and within reach).
function M.talk(npc_id, label, exit_option)
    local mob = windower.ffxi.get_mob_by_id(npc_id)
    if not mob or not mob.index or mob.index == 0 then return {kind = 'missing', items = {}, msgs = {}} end
    return open(npc_id, label or mob.name, talk_action(mob), exit_option)
end

-- Trades `count` of item (name) to npc_id, as the client's /item does.
function M.trade(npc_id, item, count, label, exit_option)
    local mob = windower.ffxi.get_mob_by_id(npc_id)
    if not mob or not mob.index or mob.index == 0 then return {kind = 'missing', items = {}, msgs = {}} end
    local slot = inventory_slot(item)
    if not slot then return {kind = 'no_item', items = {}, msgs = {}} end
    return open(npc_id, label or mob.name, function()
        local pkt = string.char(0x36, 0x20, 0, 0) .. le32(mob.id) .. le32(count or 1)
        for _ = 2, 9 do pkt = pkt .. le32(0) end
        pkt = pkt .. le32(0) .. string.char(slot) .. string.rep('\0', 8) .. '\0' .. le16(mob.index) .. string.char(1, 0, 0, 0)
        windower.packets.inject_outgoing(0x36, pkt)
    end, exit_option)
end

-- Session for a trade the caller sends itself (crystals.lua).
function M.expect(npc_id, label, action, exit_option)
    return open(npc_id, label, action, exit_option)
end

-- One answer inside an open session. automated = a step that keeps the
-- menu open (waits for its 0x05C update); otherwise it ends the event.
-- Returns the update's params (automated) or true (ended), nil = no reply.
function M.choose(s, option, automated)
    if not s or not s.open then return nil end
    local n0, rel0 = #s.updates, s.releases
    inject_choice(s, option, automated)
    if automated then
        if not wait_until(function() return #s.updates > n0 or s.releases > rel0 end, reply_seconds()) then return nil end
        wait_until(function() return s.releases > rel0 end, 0.8)
        return s.updates[#s.updates] or {}
    end
    wait_until(function() return s.releases > rel0 end, reply_seconds())
    s.open = false
    if M.sess == s then M.sess = nil end
    return true
end

windower.register_event('incoming chunk', function(id, data)
    -- arrival tracking (all zones)
    if id == 0x00A then
        M.zone_in = {at = os.clock(), ready = false, inventory = false, last_packet = os.clock(), last_event = os.clock(),
            zone = #data >= 0x32 and u16(data, 0x30 + 1) or nil}
    elseif M.zone_in and (id == 0x020 or id == 0x01F or id == 0x01E or id == 0x032 or id == 0x034 or id == 0x05C) then
        M.zone_in.last_packet = os.clock()
    end
    if id == 0x01D and M.zone_in then M.zone_in.inventory = true M.zone_in.last_packet = os.clock() end
    if id == 0x032 or id == 0x033 or id == 0x034 then M.event_open = true end
    if M.zone_in and (id == 0x032 or id == 0x033 or id == 0x034 or id == 0x05C or id == 0x052) then
        M.zone_in.last_event = os.clock()
    end
    if id == 0x052 then M.event_open = false end

    -- v1.6.0: the last menu every NPC sent (books.lua compares the Skipper
    -- Moogle's with the last one confirmed "nothing in stock")
    if id == 0x034 and #data >= 0x2E then
        M.last_menu = M.last_menu or {}
        M.last_menu[u32(data, 5)] = {menu = u16(data, 0x2C + 1), params = params_of(data, 9)}
    end
    local s = M.sess
    if not s then return end
    if (id == 0x034 or id == 0x032) and s.waiting and #data >= 14 and u32(data, 5) == s.npc_id and s.passthrough then
        -- v1.3.0: answered, and left to the client (it shows the menu)
        s.kind = (id == 0x034) and 'menu' or 'event'
        s.menu = (id == 0x034) and u16(data, 0x2C + 1) or u16(data, 0x0C + 1)
        s.waiting = false
        return
    end
    if (id == 0x034 or id == 0x032) and s.waiting and #data >= 14 and u32(data, 5) == s.npc_id then
        if id == 0x034 then
            s.kind = 'menu'
            s.params = params_of(data, 9)
            s.npc_index, s.zone, s.menu = u16(data, 0x28 + 1), u16(data, 0x2A + 1), u16(data, 0x2C + 1)
        else
            s.kind = 'event'
            s.npc_index, s.zone, s.menu = u16(data, 0x08 + 1), u16(data, 0x0A + 1), u16(data, 0x0C + 1)
        end
        s.waiting, s.open = false, true
        M.event_open = false
        return true   -- held back: the client never opens the menu
    elseif id == 0x05C and s.open then
        table.insert(s.updates, params_of(data, 5))
    elseif id == 0x052 then
        s.releases = s.releases + 1
        if s.waiting and data:byte(5) == 0 then
            s.kind, s.waiting = 'none', false
        end
    elseif id == 0x02A and #data >= 28 and u32(data, 5) == s.npc_id then
        local msg = u16(data, 27)
        local p1 = u32(data, 9)
        if msg == MSG_OBTAINED then
            table.insert(s.items, p1)
        else
            table.insert(s.msgs, {id = msg, p1 = p1, p2 = u32(data, 13), p3 = u32(data, 17)})
        end
    end
end)

windower.register_event('outgoing chunk', function(id, data)
    -- category 20 = the client finished drawing the zone
    if id == 0x01A and M.zone_in and #data >= 12 and u16(data, 11) == 20 then
        M.zone_in.ready = true
        M.zone_in.ready_at = os.clock()
        M.zone_in.last_packet = os.clock()
    end
    -- v1.4.0: the Mog Garden's own arrival event (menu 1000, on yourself)
    -- ends with the client's non-automated choice - ~17-19s after zoning
    -- in, every time. Once it is over the garden is ready; the rest of the
    -- inventory (wardrobes, Mog House bags) can keep loading meanwhile.
    if id == 0x05B and M.zone_in and #data >= 20 and u16(data, 0x12 + 1) == 1000 and u16(data, 0x0E + 1) == 0 then
        M.zone_in.arrival_done = os.clock()
    end
end)

local function obtained_lines(s, lines)
    for _, id in ipairs(s.items) do
        table.insert(lines, 'Obtained: ' .. item_name(id, true) .. '.')
    end
    return lines
end

-- =====================================================================
-- Furrows
-- =====================================================================
local function time_text(secs)
    local mins = math.ceil((secs or 0) / 60)
    local h, m = math.floor(mins / 60), mins % 60
    local function plural(n, w) return n .. ' ' .. w .. (n == 1 and '' or 's') end
    if h > 0 and m > 0 then return plural(h, 'hour') .. ' and ' .. plural(m, 'minute') end
    if h > 0 then return plural(h, 'hour') end
    return plural(math.max(m, 1), 'minute')
end

-- Live state of a furrow from its talk menu, as the game's own lines (so
-- the existing parsing records it): returns lines, state. The menu stays
-- open (the caller harvests or exits); nil = use the key path.
function M.furrow_detect(furrow)
    if not M.enabled('furrow') or not furrow or not furrow.id then return nil end
    local s = M.talk(furrow.id, furrow.name, 0)
    if s.kind ~= 'menu' then
        if s.open then M.close(s) end
        debug_log('fast: ' .. furrow.name .. ' talk gave ' .. tostring(s.kind) .. ' - key path')
        return nil
    end
    local p = s.params
    local rank = p[0] % 65536
    local seed, fert = p[1] % 65536, math.floor(p[1] / 65536)
    local secs, sprouts, code = p[3], p[4], p[7]
    local st
    if seed == 0 then
        st = (fert == 0) and 'empty' or 'fertilized_empty'
    elseif code == 4 or (code ~= 2 and secs == 0) then
        st = 'ready'
    elseif code == 2 or secs > 0 then
        st = (fert ~= 0) and 'growing_fertilized' or 'growing_unfertilized'
    end
    if not st then
        error_log(string.format('fast: %s menu not understood (params %08X %08X %08X %08X %08X) - key path.', furrow.name, p[0], p[1], p[3], p[4], p[7]))
        M.close(s, 0)
        return nil
    end
    local seed_n = seed ~= 0 and item_name(seed, true) or nil
    local fert_n = fert ~= 0 and item_name(fert, true) or nil
    local lines = {}
    if st == 'empty' then
        lines[1] = 'This furrow is rank ' .. rank .. ', but is devoid of both seeds and fertilizer.'
    elseif st == 'fertilized_empty' then
        lines[1] = 'This furrow is rank ' .. rank .. ' and is using ' .. with_article(fert_n) .. ' as fertilizer, but is devoid of seeds.'
    else
        lines[1] = 'This furrow is rank ' .. rank .. ' and has ' .. with_article(seed_n) .. ' planted' ..
            (fert_n and (', and is using ' .. with_article(fert_n) .. ' as fertilizer.') or ', but is devoid of fertilizer.')
        if st == 'ready' then
            table.insert(lines, 'Your ' .. seed_n .. ' has matured!')
        else
            table.insert(lines, 'Your agrarian experience tells you that you will be able to harvest the ' .. seed_n ..
                ' you planted in about ' .. time_text(secs) .. ' (Earth time).')
            if sprouts >= 2 then
                table.insert(lines, 'You also conclude that the seed you planted should sprout about ' .. sprouts .. ' more times.')
            end
        end
    end
    s.furrow, s.furrow_state, s.sprouts, s.harvest_option = furrow, st, sprouts, 18
    debug_log(string.format('fast: %s = %s (rank %d, seed %d, fert %d, %ds left, sprouts %d, code %d)', furrow.name, st, rank, seed, fert, secs, sprouts, code))
    return lines, st
end

-- Harvests the furrow whose menu furrow_detect left open (state ready).
-- Returns lines like the key path's ("Obtained: ..."), or nil.
function M.furrow_harvest()
    local s = M.sess
    if not s or not s.open or s.furrow_state ~= 'ready' then return nil end
    if M.free_slots() < min_free('furrow') then
        M.close(s, 0)
        return {config.inventory_full_phrases[1] .. ' (fast: under ' .. min_free('furrow') .. ' free inventory slots)'}
    end
    local n0 = #s.items
    local upd = M.choose(s, s.harvest_option, true)
    if not upd then
        error_log('fast: ' .. s.furrow.name .. ': no answer to the harvest - closing.')
    end
    M.close(s, s.harvest_option)
    local lines = obtained_lines(s, {})
    if #s.items > n0 and (s.sprouts or 0) >= 2 then
        table.insert(lines, 'You also conclude that the seed you planted should sprout about ' .. s.sprouts .. ' more times.')
    end
    return lines
end

-- Uses (trades) an item on an NPC whose menu asks for a yes: furrow plant
-- (option 16) / fertilize (17), node fertilizer (0). Returns 'done',
-- lines; 'refused', lines (the game's chat text, e.g. "There is no need
-- to..."); or nil (key path).
function M.use_item(npc_id, item, yes_option, step)
    if not M.enabled(step) or not npc_id then return nil end
    state.captured_lines = {}
    state.capturing_text = true
    local s = M.trade(npc_id, item, 1, item, 0)
    if s.kind == 'menu' or s.kind == 'event' then
        M.choose(s, yes_option, false)
        state.capturing_text = false
        local target = windower.ffxi.get_mob_by_id(npc_id)
        return 'done', {'You have used ' .. with_article(item) .. ' on the ' .. (target and target.name or 'target') .. '. (fast)'}
    end
    -- the client prints the refusal itself; give it a moment
    if s.kind == 'message' then coroutine.sleep(0.3) end
    state.capturing_text = false
    if s.kind == 'message' then
        local lines = {}
        for _, l in ipairs(state.captured_lines or {}) do table.insert(lines, l) end
        if #lines == 0 then lines[1] = 'The game refused it (message ' .. tostring(s.msgs[1] and s.msgs[1].id) .. ').' end
        return 'refused', lines
    end
    debug_log('fast: using ' .. item .. ' gave ' .. tostring(s.kind) .. ' - key path')
    return nil
end

-- =====================================================================
-- Vein / Grove (ranked nodes)
-- =====================================================================
local DIG_OPTION = {vein = 1, grove = 0}
local RANK_TEXT = {vein = 'This mineral vein is rank %d.', grove = 'This grove of trees is rank %d.'}

local function only_times_left(p)
    for i = 0, 7 do
        if i ~= 3 and p[i] ~= 0 then return false end
    end
    return true
end

-- Picks the variant at this rank to talk to next. moved = the node went
-- to its other spot (0x05C value 2 = 1, or the "it moved" menu): wait for
-- the OTHER variant to show (up to fast_node_move_wait_seconds). Not
-- moved (e.g. the fertilizer ran out): the same one again.
local function next_variant(rank_entry, current, moved)
    local deadline = os.clock() + (moved and (tonumber(config.fast_node_move_wait_seconds) or 15) or 4)
    coroutine.sleep(moved and 1.0 or 0.5)
    while state.running and os.clock() < deadline do
        if not moved and current and gh.entity_present(current.id) then return current end
        for _, v in ipairs(rank_entry.variants) do
            if (not current or v.id ~= current.id) then
                -- v1.3.0 (Woodvf): the new spot answers a talk well before it
                -- counts as targetable (that wait cost 15s per move) - loaded
                -- is enough; a talk that comes too early is retried.
                local m = windower.ffxi.get_mob_by_id(v.id)
                if gh.entity_present(v.id) or (moved and m and m.index and m.index ~= 0) then return v end
            end
        end
        coroutine.sleep(0.25)
    end
    if moved then
        -- it moved but the other spot never showed as targetable: try it anyway
        for _, v in ipairs(rank_entry.variants) do
            if (not current or v.id ~= current.id) then return v end
        end
    end
    if current and gh.entity_present(current.id) then return current end
    for _, v in ipairs(rank_entry.variants) do
        if gh.entity_present(v.id) then return v end
    end
    return nil
end

-- The whole harvest of a ranked node (variant already reached). Returns
-- {stopped, any_success, game_rank} or nil (nothing done - key path).
function M.ranked(prefix, rank_entry, variant)
    if not M.enabled(prefix) or not DIG_OPTION[prefix] then return nil end
    if M.free_slots() < min_free('dig') then return nil end
    local option = DIG_OPTION[prefix]
    local r = {stopped = false, any_success = false, game_rank = nil}
    local v = variant
    local digs_total = 0
    local just_moved, none_retries = false, 0
    -- talks, not digs (a node can move after every dig: 2 talks per move)
    for attempt = 1, math.max(config.node_max_attempts or 20, 40) do
        if not state.running or not v then break end
        local label = v.key or prefix
        if not gh.ensure_in_interact_range(v.id, label, nil) then
            error_log('fast: could not get within reach of ' .. label .. ' - stopping this pass.')
            break
        end
        local s = M.talk(v.id, label, option)
        local wait_retry = false
        if s.kind == 'none' and just_moved and none_retries < 8 then
            -- v1.3.0: right after a move the new spot can answer "nothing"
            -- until it has really appeared - try again in a second.
            none_retries = none_retries + 1
            wait_retry = true
            debug_log('fast: ' .. label .. ' not there yet after the move - trying again (' .. none_retries .. '/8)')
        elseif s.kind == 'none' then
            r.stopped = true
            break
        elseif s.kind ~= 'menu' then
            if s.open then M.close(s) end
            if attempt == 1 and not r.any_success then return nil end
            error_log('fast: ' .. label .. ' answered ' .. tostring(s.kind) .. ' - stopping this pass.')
            break
        end
        -- v1.1.0 (Fishvfi run): talking to the spot the node just LEFT gives
        -- a different menu (vein 1062, grove 1037) whose values are the
        -- last update's (value 2 = 0, value 3 = times left). Close it and
        -- go to the other variant.
        if wait_retry then
            coroutine.sleep(1)
        elseif s.params[2] == 0 and s.params[3] > 0 then
            debug_log(string.format('fast: %s answered its "moved" menu %d (%d left) - going to the other spot', label, s.menu or 0, s.params[3]))
            M.close(s, 0)
            just_moved = true
            v = next_variant(rank_entry, v, true)
        else
        just_moved, none_retries = false, 0   -- v1.2.0: no goto - Windower's Lua (5.1) doesn't have it
        if not r.game_rank then r.game_rank = s.params[0] % 65536 end
        local left = s.params[2]
        if digs_total == 0 then
            log(string.format(RANK_TEXT[prefix], s.params[0] % 65536) .. ' Times left: ' .. left .. '.')
        end
        local digs, full, moved = 0, false, false
        while state.running and left > 0 do
            if M.free_slots() < min_free('dig') then full = true break end
            local p = M.choose(s, option, true)
            if not p then break end
            digs = digs + 1
            r.any_success = true
            left = p[3] or 0
            if not only_times_left(p) then   -- moved (value 1 = 1) / fertilizer used up
                moved = (p[1] or 0) ~= 0
                break
            end
            coroutine.sleep(tonumber(config.fast_dig_interval_seconds) or 0.8)
        end
        M.close(s, option)
        digs_total = digs_total + digs
        debug_log(string.format('fast: %s - %d dig(s), %d left, items so far this talk: %d', label, digs, left, #s.items))
        if full then
            log('Inventory is nearly full (under ' .. min_free('dig') .. ' free slots) - stopping this harvest (not marking it done).', 167)
            state.inventory_full_hit = true
            return r
        end
        if left <= 0 then
            r.stopped = true
            break
        end
        if moved then debug_log('fast: ' .. label .. ' moved to its other spot') end
        just_moved = moved
        v = next_variant(rank_entry, v, moved)
        end
    end
    log(string.format('%s: %d dig(s) by packet%s.', prefix, digs_total, r.stopped and ' - nothing left today' or ''))
    return r
end

-- =====================================================================
-- Pond / Net
-- =====================================================================
local SIMPLE_RANK = {pond = 'The net that sits in the middle of this pond is rank %d.', net = 'This net is rank %d.'}

-- Lines for harvest_simple (rank + "Obtained:"), or nil (key path).
function M.simple(prefix, entity)
    if not M.enabled(prefix) or not entity then return nil end
    if M.free_slots() < min_free(prefix) then
        debug_log('fast: ' .. prefix .. ' - under ' .. min_free(prefix) .. ' free slots, key path')
        return nil
    end
    state.captured_lines = {}
    state.capturing_text = true
    local s = M.talk(entity.id, entity.name, 0)
    if s.kind == 'none' then
        -- v1.1.0: nothing to take (0x052 type 0) - the game prints why
        -- ("It seems too light to have anything caught in it."); use that.
        wait_until(function() return #(state.captured_lines or {}) > 0 end, 1.0)
        state.capturing_text = false
        local lines = {}
        for _, l in ipairs(state.captured_lines or {}) do table.insert(lines, l) end
        if #lines == 0 then lines[1] = config[prefix .. '_already_done_phrase'] or 'It seems too light to have anything caught in it.' end
        return lines
    end
    state.capturing_text = false
    if s.kind ~= 'menu' then
        if s.open then M.close(s) end
        debug_log('fast: ' .. entity.name .. ' answered ' .. tostring(s.kind) .. ' - key path')
        M.handback(entity)
        return nil
    end
    local rank = s.params[0] % 65536
    M.choose(s, 0, false)
    wait_until(function() return #s.items > 0 end, 1.0)
    coroutine.sleep(0.3)
    if #s.items == 0 then
        debug_log('fast: ' .. entity.name .. ' gave nothing - key path to read why')
        M.handback(entity)
        return nil
    end
    return obtained_lines(s, {string.format(SIMPLE_RANK[prefix] or 'rank %d', rank)})
end

-- =====================================================================
-- Flotsam
-- =====================================================================
-- Returns handled, obtained_any. handled = false: key path.
function M.flotsam(entity)
    if not M.enabled('flotsam') or not entity then return false end
    local obtained_any = false
    for round = 1, (config.flotsam_max_rounds or 3) do
        if not state.running then return true, obtained_any end
        if M.free_slots() < min_free('flotsam') then
            if round == 1 then return false end
            break
        end
        local s = M.talk(entity.id, entity.name, 1)
        if s.kind == 'none' then
            log(round == 1 and 'Flotsam: nothing there - already harvested today (recording as done).' or 'Flotsam: no more items - cleared for today (recording as done).')
            gh.set_module_done('flotsam', true)
            return true, obtained_any
        elseif s.kind ~= 'event' and s.kind ~= 'menu' then
            if s.open then M.close(s) end
            if round == 1 then return false end
            break
        end
        local n0, m0 = #s.items, #s.msgs
        M.choose(s, 1, true)
        -- v1.2.0 (Fishvfi capture, the key path's Up, Enter): "You cannot
        -- obtain the <item>." = 0x02A 39153 (param 1 = the item). Dispose of
        -- it = option 2 automated (0x02A 40182 "You dispose of..."), then 2.
        local refused
        for i = m0 + 1, #s.msgs do
            if s.msgs[i].id == 39153 then refused = s.msgs[i] end
        end
        if refused then
            log('Flotsam: cannot obtain ' .. item_name(refused.p1) .. ' (a Rare/Ex copy is held) - disposing of it.')
            M.choose(s, 2, true)
            M.close(s, 2)
            local disposed = false
            for i = m0 + 1, #s.msgs do
                if s.msgs[i].id == 40182 then disposed = true end
            end
            if #s.items > n0 then obtained_any = true end
            if not disposed then
                log('Flotsam: no "You dispose of" answer - handing over to the key path.')
                M.handback(entity)
                return false
            end
            log('Flotsam: ' .. item_name(refused.p1) .. ' disposed of.')
            m0 = #s.msgs
        else
            M.close(s, 1)
        end
        if #s.msgs > m0 then
            -- v1.1.0: e.g. message 39153 "You cannot obtain the <item>." (a
            -- Rare/Ex copy is held). The key path talks again and disposes
            -- of it (Up, Enter) - not captured as packets yet.
            if #s.items > n0 then obtained_any = true end
            log('Flotsam: something could not be received (message ' .. tostring(s.msgs[m0 + 1].id) .. ') - handing over to the key path to discard it.')
            M.handback(entity)
            return false
        end
        if refused then
            -- disposed: try it again (campaigns can give more)
        elseif #s.items > n0 then
            obtained_any = true
            local names = {}
            for i = n0 + 1, #s.items do table.insert(names, item_name(s.items[i])) end
            log('Flotsam: obtained ' .. table.concat(names, ', ') .. (round > 1 and (' (round ' .. round .. ')') or '') .. '.')
        else
            -- e.g. "cannot obtain" (Rare/Ex already held) - the key path discards it
            debug_log('fast: Flotsam gave no item - key path')
            M.handback(entity)
            return false
        end
        coroutine.sleep(0.5)
    end
    gh.set_module_done('flotsam', true)
    return true, obtained_any
end

-- =====================================================================
-- Green Thumb Moogle shop, crystals, dinghy
-- =====================================================================
-- Opens the moogle's Buy/Sell shop (menu 1016, option 255). Returns
-- 'open', 'other' (he answered with something else - let the key path
-- clear it) or nil (no answer - key path).
-- v1.7.0 (Mark: Seedsvf, Cookvf, Genpopvf still sailed out by the Mog
-- Dinghy): the first talk after each zone-in answers with menu 2029, not
-- his menu 1016 (every character, 12/1 captures). That one is ended with
-- option 0 and he is talked to again (up to fast_moogle_other_retries, 2)
-- - the second talk always gave 1016.
local function talk_moogle(moogle_id)
    local tries = tonumber(config.fast_moogle_other_retries) or 2
    local s
    for i = 0, tries do
        s = M.talk(moogle_id, 'Green Thumb Moogle', 0)
        if s.kind ~= 'menu' and s.kind ~= 'event' then return s end
        if s.kind == 'menu' and s.menu == (config.fast_moogle_menu or 1016) then return s end
        if i < tries then
            note('Green Thumb Moogle: menu ' .. tostring(s.menu) .. ' first (not his menu) - ending it and talking again')
            debug_log('fast: Green Thumb Moogle answered menu ' .. tostring(s.menu) .. ' first - ending it (option 0) and talking again')
            if s.open then M.close(s, 0) end
            coroutine.sleep(0.3)
        end
    end
    return s
end

function M.moogle_shop(moogle_id)
    if not M.enabled('sell') then return nil end
    local s = talk_moogle(moogle_id)
    if s.kind == 'menu' and s.menu == (config.fast_moogle_menu or 1016) then
        -- v1.1.0: the client's option is 0x0FFE00FF ("FF 00 FE 0F"), not 255
        -- (the packets library only shows the low 16 bits) - 255 alone
        -- closes the menu without opening the shop.
        M.choose(s, tonumber(config.fast_moogle_shop_option) or 0x0FFE00FF, false)
        return 'open'
    end
    if s.open then M.close(s) end
    if s.kind == 'none' or s.kind == 'timeout' or s.kind == 'missing' then return nil end
    return 'other'
end

-- v1.5.0 (Mark's capture, Smithvf 2026-12-01 00:59): leave the garden
-- through the Green Thumb Moogle - menu 1016, "Whence I came." = option
-- 0x0FFB00FF ("FF 00 FB 0F", not automated; the shop is 0x0FFE00FF).
-- Lands in the Port you came from. true = sent (the zone change follows).
function M.moogle_exit(moogle_id)
    if not M.enabled('gtmexit') then return false end
    local s = talk_moogle(moogle_id)
    if s.kind == 'menu' and s.menu == (config.fast_moogle_menu or 1016) then
        M.choose(s, tonumber(config.fast_moogle_exit_option) or 0x0FFB00FF, false)
        return true
    end
    if s.open then M.close(s) end
    return false
end

-- Crystal trade: do_trade() sends the trade; answers the moogle's menu.
-- Returns true (stored), false (no menu), nil (out of range).
function M.crystal_trade(npc, do_trade)
    if not M.enabled('crystals') then return nil end
    local s = M.expect(npc.id, 'Ephemeral Moogle', do_trade, 0)
    if s.kind == 'out_of_range' then return nil end
    if s.kind ~= 'menu' and s.kind ~= 'event' then return false end
    M.choose(s, 0, true)
    M.close(s, 0)
    return true
end

-- Mog Dinghy: talk + option (1 = "Whence I came." in the garden,
-- "Move to a Mog Garden" in a Port). true = sent.
function M.dinghy(dinghy_id, option)
    if not M.enabled('dinghy') then return false end
    local s = M.talk(dinghy_id, 'Mog Dinghy', 0)
    if s.kind ~= 'menu' and s.kind ~= 'event' then
        if s.open then M.close(s) end
        return false
    end
    M.choose(s, option or 1, false)
    return true
end

-- =====================================================================
-- Arrival
-- =====================================================================
-- Waits until the zone is really loaded: the client has drawn it (0x01A
-- category 20), the inventory list has arrived (0x01D, or no inventory
-- packet for a while), no event is running (the garden's arrival event),
-- mob_id (if given) is loaded, and nothing has come in for
-- fast_arrival_quiet_seconds. true = ready; false after max_seconds or
-- when the zone-in wasn't seen (addon loaded later) - use the old wait.
function M.wait_zone_ready(max_seconds, mob_id)
    if not M.enabled('arrival') then return false end
    local z = M.zone_in
    if not z then return false end
    local quiet = tonumber(config.fast_arrival_quiet_seconds) or 1.5
    local deadline = os.clock() + (max_seconds or 45)
    while os.clock() < deadline do
        local p = windower.ffxi.get_player()
        local now = os.clock()
        local inv_ok = z.inventory or (now - z.last_packet > 3)
        local mob_ok = true
        if mob_id then
            local m = windower.ffxi.get_mob_by_id(mob_id)
            mob_ok = m ~= nil and m.valid_target ~= false
        end
        local arrival_ok = z.arrival_done and z.inventory and now - z.last_event >= 1.0
        if mob_ok and p and p.status ~= 4 and not M.event_open and arrival_ok then
            debug_log(string.format('fast: garden arrival event over - zone ready %.1fs after zoning in', now - z.at))
            return true, now - z.at
        end
        if z.ready and inv_ok and p and p.status ~= 4 and not M.event_open and mob_ok and now - z.last_packet >= quiet then
            debug_log(string.format('fast: zone ready %.1fs after zoning in', now - z.at))
            return true, now - z.at
        end
        coroutine.sleep(0.25)
    end
    return false
end

-- ---- //gh fast ----
function M.command(sub, value)
    if sub == 'on' or sub == 'off' then
        M.settings.on = (sub == 'on')
        save_settings()
    elseif sub then
        local found
        for _, k in ipairs(STEPS) do if k == sub then found = true end end
        if not found then
            error_log('fast: unknown step "' .. sub .. '" - steps: ' .. table.concat(STEPS, ', '))
            return
        end
        if value == 'on' or value == 'off' then
            M.settings.steps[sub] = (value == 'on') and nil or false
            save_settings()
        end
    end
    local parts = {}
    for _, k in ipairs(STEPS) do table.insert(parts, k .. (M.settings.steps[k] == false and ' off' or ' on')) end
    log('Fast mode (packets instead of menu keys) is ' .. ((config.fast_mode ~= false and M.settings.on) and 'ON' or 'OFF') ..
        ' - ' .. table.concat(parts, ', ') .. '. //gh fast on|off, //gh fast <step> on|off.')
end

state.fast = M
return M

end
