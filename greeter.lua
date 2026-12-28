-- =====================================================================
-- greeter.lua - GardenHelper module (v2.54.0): login campaign prizes
-- from the Greeter Moogle.
--
-- //gh buy shank1 (Mark, 2026-12-18: "navigate to the greeter moogle for
-- the nation they are in, buy the Savory Shank, return to the Mog Garden,
-- and then mail the Savory Shank to Shadowhammer"):
--   Mog Garden -> "Whence I came." (the Port the character came from =
--   the city it is already in) -> the Greeter Moogle there -> buy the
--   prize (by packet, the menu answers learned from one hand purchase)
--   -> back on the Port's Mog Dinghy -> //gh mailitem to mail_to.
--   Greeter Moogles: Port San d'Oria, Port Bastok, Windurst Walls. From
--   Port Windurst, AutoAttack's aa nav does the Home Point warp to
--   Windurst Walls and back (Mark's choice) - AutoAttack must be loaded.
--   Ends with "BuyResult: DONE / SKIP / FAILED / BUSY ..." (MuleLogger's
--   //ml buy shank1 waits for it).
--
-- Learning: the Greeter Moogle's prizes are a talk menu (no shop list).
--   Buy the prize from any Greeter Moogle BY HAND once with GardenHelper
--   loaded: the menu answers you send and the item that arrives are saved
--   in data/greeter.lua (every character on this PC uses them). The
--   prizes change with each login campaign, so the answers are tied to the
--   campaign the moogle named in its greeting ("... for the December 2026
--   login campaign ...") and are not replayed in another one.
--
-- Config (GardenHelper.lua config, all optional):
--   greeter_buys = {shank1 = {item = 'Savory Shank', mail_to = 'Shadowhammer'}}
--   greeter_via  = {[232] = {{x = .., y = ..}, ...}} waypoints per zone for
--                  the walk to the Greeter Moogle (//gh pos shows where you are)
-- =====================================================================
return function(gh)

local config, state = gh.config, gh.state
local log, debug_log, error_log = gh.log, gh.debug_log, gh.error_log
local res = require('resources')

local M = {version = '1.0.0'}
local NAME = 'Greeter Moogle'
local DATA_FILE = windower.addon_path .. 'data/greeter.lua'
local GARDEN = gh.MOG_GARDEN_ZONE_ID
local PORT_WINDURST, WINDURST_WALLS = 240, 239
-- where each Greeter Moogle stands (AutoAttack's NPC list)
local SPOTS = {[232] = {x = 62, y = -127}, [236] = {x = 40, y = -242}, [239] = {x = -203, y = -139}}
local DEFAULT_BUYS = {shank1 = {item = 'Savory Shank', mail_to = 'Shadowhammer'}}
local MONTHS = {january = 1, february = 2, march = 3, april = 4, may = 5, june = 6, july = 7, august = 8,
    september = 9, october = 10, november = 11, december = 12}
local BAGS = {'inventory', 'safe', 'safe2', 'storage', 'locker', 'satchel', 'sack', 'case',
    'wardrobe', 'wardrobe2', 'wardrobe3', 'wardrobe4', 'wardrobe5', 'wardrobe6', 'wardrobe7', 'wardrobe8'}

local function u16(d, i) return d:byte(i) + d:byte(i + 1) * 256 end
local function u32(d, i) return d:byte(i) + d:byte(i + 1) * 256 + d:byte(i + 2) * 65536 + d:byte(i + 3) * 16777216 end
local function my_name() local p = windower.ffxi.get_player() return p and p.name or nil end
local function zone_now() local i = windower.ffxi.get_info() return i and i.zone or 0 end

-- ---- data/greeter.lua: {items = {[id] = {steps, price, camp, at, by}}} ----
local function load_data()
    local f = loadfile(DATA_FILE)
    local ok, t = false, nil
    if f then ok, t = pcall(f) end
    if not ok or type(t) ~= 'table' then t = {} end
    t.items = type(t.items) == 'table' and t.items or {}
    return t
end
local function save_data(t)
    local f = io.open(DATA_FILE, 'w')
    if not f then error_log('Greeter: could not write data/greeter.lua.') return end
    f:write('-- GardenHelper greeter.lua: Greeter Moogle prizes learned from a hand purchase (menu answers).\n')
    f:write('-- steps = "option:automated,...", camp = the login campaign they were learned in.\nreturn {\n    items = {\n')
    local ids = {}
    for id in pairs(t.items) do ids[#ids + 1] = id end
    table.sort(ids)
    for _, id in ipairs(ids) do
        local e = t.items[id]
        f:write(string.format('        [%d] = {steps = %q, price = %d, camp = %q, at = %q, by = %q},   -- %s\n', id,
            e.steps or '', tonumber(e.price) or 0, e.camp or '', e.at or '', e.by or '', ITEMS[id] and ITEMS[id].en or '?'))
    end
    f:write('    },\n}\n')
    f:close()
end

-- ---- what the Greeter Moogle said (hand talks only: GardenHelper's own
-- talks are held from the client, so their words never show) ----
M.camp = nil      -- {name = 'December 2026', t}
M.price = nil     -- {item = 'savory shank', price = 1000, t}
windower.register_event('incoming text', function(original)
    if type(original) ~= 'string' or not original:find(NAME, 1, true) then return end
    local t = original:gsub('[%c\127-\255]', ' ')
    local camp = t:match('for the (%a+ %d%d%d%d) login campaign')
    if camp and MONTHS[camp:match('^(%a+)'):lower()] then M.camp = {name = camp, t = os.clock()} end
    local item, price = t:match(NAME .. ' : (.-) costs (%d+) points')
    if item then
        item = item:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', ''):lower()
        M.price = {item = item, price = tonumber(price), t = os.clock()}
    end
end)
-- the campaign now: what the moogle said last (this session), else this month
local function camp_now()
    if M.camp then return M.camp.name, true end
    return os.date('%B %Y'), false
end

-- ---- item counts ----
local function inv_counts()
    local t = {}
    local b = windower.ffxi.get_items(0)
    if type(b) ~= 'table' then return t end
    for i = 1, (tonumber(b.max) or 80) do
        local x = b[i]
        if type(x) == 'table' and (x.id or 0) > 0 and x.id ~= 65535 then t[x.id] = (t[x.id] or 0) + (x.count or 0) end
    end
    return t
end
local function count_everywhere(id)
    local all = windower.ffxi.get_items()
    if type(all) ~= 'table' then return 0 end
    local n = 0
    for _, bag in ipairs(BAGS) do
        local b = all[bag]
        if type(b) == 'table' then
            for i = 1, (tonumber(b.max) or 80) do
                local x = b[i]
                if type(x) == 'table' and x.id == id then n = n + (x.count or 0) end
            end
        end
    end
    return n
end

-- ---- learning a hand purchase ----
-- A talk to a Greeter Moogle that GardenHelper didn't send: every menu
-- answer is kept; an item that turns up within 4s of an answer = the
-- answers since the last item are how to buy it.
local L = nil
local function ours(npc_id)
    local s = state.fast and state.fast.sess
    return s and s.npc_id == npc_id
end
local function check_learn(sess, upto)
    if L ~= sess or #sess.steps > upto then return end   -- a later answer checks instead
    local now = inv_counts()
    for id, c in pairs(now) do
        if c > (sess.inv[id] or 0) then
            local parts = {}
            for i = sess.last + 1, upto do parts[#parts + 1] = sess.steps[i].opt .. ':' .. (sess.steps[i].auto and 1 or 0) end
            if #parts > 0 then
                local data = load_data()
                local nm = ITEMS[id] and ITEMS[id].en or ('item ' .. id)
                local price = 0
                if M.price and os.clock() - M.price.t < 120 and M.price.item == nm:lower() then price = M.price.price end
                data.items[id] = {steps = table.concat(parts, ','), price = price, camp = (camp_now()),
                    at = os.date('%Y-%m-%d %H:%M'), by = (my_name() or '?'):lower()}
                save_data(data)
                log('Greeter: learned ' .. nm .. ' (' .. data.items[id].camp .. ' login campaign' ..
                    (price > 0 and (', ' .. price .. ' points') or '') .. ') - every character on this PC can buy it now.')
            end
        end
    end
    sess.inv, sess.last = now, upto
end
windower.register_event('incoming chunk', function(id, data, modified, injected)
    if injected or id ~= 0x034 or #data < 0x2E then return end
    local npc = u32(data, 5)
    if ours(npc) then return end
    local mob = windower.ffxi.get_mob_by_id(npc)
    if not (mob and mob.name == NAME) then return end
    L = {npc_id = npc, steps = {}, inv = inv_counts(), last = 0}
end)
windower.register_event('outgoing chunk', function(id, data, modified, injected)
    if id ~= 0x05B or injected or not L or #data < 20 then return end
    if u32(data, 5) ~= L.npc_id or ours(L.npc_id) then return end
    local sess = L
    sess.steps[#sess.steps + 1] = {opt = u32(data, 9), auto = u16(data, 15) ~= 0}
    local upto = #sess.steps
    coroutine.schedule(function() check_learn(sess, upto) end, 4)
end)

-- ---- travel ----
local function aa(cmd) windower.send_command('aa ' .. cmd) end

local function wait_zone(before, secs)
    state.expecting_zone = true
    local z = gh.wait_for_zone_change(before, secs)
    state.expecting_zone = false
    return z
end

-- Mog Garden -> the Port it came from ("Whence I came."), as the book
-- trip: the Green Thumb Moogle first, else the Mog Dinghy.
local function leave_garden()
    gh.clear_cursor_state()
    local fast = state.fast
    if fast and fast.moogle_exit and fast.enabled('gtmexit') then
        local gtm = gh.ENTITIES['GreenThumb']
        if gtm and gh.navigate_to_entity('GreenThumb', gtm.id, 'Green Thumb Moogle')
            and gh.ensure_in_interact_range(gtm.id, 'Green Thumb Moogle', nil) then
            log('Greeter: leaving through the Green Thumb Moogle ("Whence I came.")...')
            local before = state.zone_change_count
            state.expecting_zone = true
            if fast.moogle_exit(gtm.id) then
                local z = wait_zone(before, config.zone_change_wait_seconds)
                if z then return z end
            end
            state.expecting_zone = false
            debug_log('Greeter: no way out through the Green Thumb Moogle - using the Mog Dinghy.')
        end
    end
    if not state.running then return nil end
    local dinghy = gh.ENTITIES['GardenDinghy']
    if not dinghy or not gh.position_at_node('GardenDinghy', dinghy.id, dinghy.name, 'Mog Dinghy') then
        error_log('Greeter: could not reach the Mog Garden\'s Mog Dinghy.')
        return nil
    end
    log('Greeter: sailing to the Port ("Whence I came.")...')
    local before = state.zone_change_count
    state.expecting_zone = true
    gh.range_retry(dinghy.id, dinghy.name, function()
        if fast and fast.dinghy and fast.dinghy(dinghy.id, 1) then return true end
        gh.press_key('enter', config.menu_open_wait_seconds)
        gh.press_key('down')
        gh.press_key('enter', 0.5)
        return true
    end)
    return wait_zone(before, config.zone_change_wait_seconds)
end

local function loaded_wait(mob_id)
    if state.fast and state.fast.wait_zone_ready then state.fast.wait_zone_ready(tonumber(config.port_arrival_max_seconds) or 60, mob_id) end
end

-- Windurst: AutoAttack's aa nav (Home Point warps), then nav's guidance off.
local function nav_to(code, zone, label)
    -- v2.56.0 (Craftvf 12/21): right after the purchase the game still had
    -- the player "in an event" for a moment, and AA's nav stops walking
    -- when the status isn't idle ("stopped walking to the Home Point #2 --
    -- walk there and AA warps"). Wait for idle first (up to 8s).
    local waited = 0
    while waited < 8 do
        local p = windower.ffxi.get_player()
        if not p or p.status == 0 then break end
        coroutine.sleep(0.25)
        waited = waited + 0.25
    end
    coroutine.sleep(0.5)
    log('Greeter: AutoAttack aa nav to ' .. label .. '...')
    local before = state.zone_change_count
    aa('nav ' .. code)
    -- v2.56.0 (Mark: "fully automated"): AA's nav can stop walking and wait
    -- for you ("walk there and AA warps"). Standing still for 6s with no
    -- zone change = start the nav again, up to 3 times.
    local limit = tonumber(config.greeter_nav_seconds) or 150
    state.expecting_zone = true
    local t0 = os.clock()
    local last, still, resends = nil, 0, 0
    while os.clock() - t0 < limit and state.running and state.zone_change_count == before do
        coroutine.sleep(1)
        local m = windower.ffxi.get_mob_by_target('me')
        local p = windower.ffxi.get_player()
        if m and m.x then
            if last and math.abs(m.x - last.x) + math.abs(m.y - last.y) < 0.3 then still = still + 1 else still = 0 end
            last = {x = m.x, y = m.y}
        end
        if still >= 6 and resends < 3 and p and p.status == 0 and state.zone_change_count == before then
            resends = resends + 1
            still = 0
            log('Greeter: not moving toward ' .. label .. ' - starting aa nav again (' .. resends .. '/3)...')
            aa('nav cancel')
            coroutine.sleep(0.5)
            aa('nav ' .. code)
        end
    end
    local z = wait_zone(before, 30)
    if z ~= zone then
        error_log('Greeter: aa nav did not bring you to ' .. label .. ' (' .. (z and ('landed in ' .. gh.zone_name(z)) or 'no zone change') ..
            ') - is AutoAttack loaded, and are the Home Points there unlocked on this character?')
        aa('nav cancel')
        return false
    end
    loaded_wait()
    coroutine.sleep(1)
    aa('nav cancel')
    coroutine.sleep(0.5)
    return true
end

-- v2.57.0 (Mark: "teach the nav points from the Mog Dinghy in Port San
-- d'Oria to the Greeter Moogle"; Woodvf 12/21 stuck at X 58.4, Y -108.8):
-- waypoints recorded in game with //gh buy via add, per zone, in
-- data/greeter_via.lua (shared by every character on this PC). Walked in
-- order to the Greeter Moogle, and backwards to the Mog Dinghy.
local VIA_FILE = windower.addon_path .. 'data/greeter_via.lua'
local function via_load()
    local chunk = loadfile(VIA_FILE)
    local ok, t = false, nil
    if chunk then ok, t = pcall(chunk) end
    return (ok and type(t) == 'table') and t or {}
end
local function via_save(t)
    local zones = {}
    for z in pairs(t) do table.insert(zones, z) end
    table.sort(zones)
    local out = {'-- GardenHelper: walking waypoints to the Greeter Moogle, per zone (//gh buy via add). Port Mog Dinghy -> Greeter Moogle order.', 'return {'}
    for _, z in ipairs(zones) do
        local pts = {}
        for _, wp in ipairs(t[z]) do table.insert(pts, string.format('{x = %.1f, y = %.1f}', wp.x, wp.y)) end
        table.insert(out, string.format('    [%d] = {%s},   -- %s', z, table.concat(pts, ', '), gh.zone_name(z)))
    end
    table.insert(out, '}')
    local f = io.open(VIA_FILE, 'w')
    if f then f:write(table.concat(out, '\n') .. '\n') f:close() end
end
local function via_for(zone)
    local v = via_load()[zone]
    if type(v) == 'table' and #v > 0 then return v end
    return type(config.greeter_via) == 'table' and config.greeter_via[zone] or nil
end

-- v2.58.0 (Mark): the walk starts at the waypoint closest to where you
-- stand (not always #1). Returns that index, or 1.
local function nearest_via(via)
    local m = windower.ffxi.get_mob_by_target('me')
    if not m or not m.x then return 1 end
    local best, bd = 1, nil
    for i, wp in ipairs(via) do
        if wp.x and wp.y then
            local d = (wp.x - m.x) ^ 2 + (wp.y - m.y) ^ 2
            if not bd or d < bd then best, bd = i, d end
        end
    end
    return best
end

local function greeter_mob()
    local m = windower.ffxi.get_mob_by_name(NAME)
    if m and m.valid_target ~= false and (m.id or 0) > 0 then return m end
    return nil
end

local function walk_to_greeter(zone)
    local spot = SPOTS[zone]
    local function close_enough()
        local m = greeter_mob()
        return m and m.distance and math.sqrt(m.distance) <= 4
    end
    local via = via_for(zone)
    if type(via) == 'table' and #via > 0 then
        local first = nearest_via(via)
        if #via > first then log('Greeter: walking the recorded route to the Greeter Moogle (waypoints ' .. first .. '-' .. #via .. ')...') end
        for i = first, #via do
            local wp = via[i]
            if close_enough() or not state.running then break end
            -- v2.59.0: run through the points without stopping
            if wp.x and wp.y then gh.walk_to_xy(wp.x, wp.y, NAME .. ' waypoint ' .. i, {timeout = 30, tolerance = 2, pass_through = true, quiet = true}) end
        end
        if close_enough() then windower.ffxi.run(false) coroutine.sleep(0.2) end
    end
    if not close_enough() and state.running then
        gh.walk_to_xy(spot.x, spot.y, NAME, {tolerance = 3, timeout = tonumber(config.greeter_walk_seconds) or 45, stop_check = close_enough})
    end
    local m = greeter_mob()
    if not m then return nil end
    if not close_enough() then
        gh.walk_to_xy(m.x, m.y, NAME, {tolerance = 1.5, timeout = 20, stop_check = close_enough})
    end
    return close_enough() and greeter_mob() or nil
end

-- One purchase by packet: talk (menu held), the learned answers, wait for the item.
local function buy_once(mob, entry, item_id)
    local fast = state.fast
    if not (fast and fast.talk and fast.choose) then return false, 'fast.lua is not loaded' end
    local before = count_everywhere(item_id)
    local s = fast.talk(mob.id, NAME, 0x40000000)
    if s.kind == 'out_of_range' then
        gh.walk_to_xy(mob.x, mob.y, NAME, {tolerance = 1.0, timeout = 10})
        s = fast.talk(mob.id, NAME, 0x40000000)
    end
    if s.kind ~= 'menu' and s.kind ~= 'event' then return false, 'the Greeter Moogle did not answer (' .. tostring(s.kind) .. ')' end
    for step in tostring(entry.steps):gmatch('[^,]+') do
        local opt, auto = step:match('^(%d+):(%d)$')
        if not opt then break end
        if not fast.session_open() then break end
        if fast.choose(s, tonumber(opt), auto == '1') == nil then
            debug_log('Greeter: no answer to option ' .. opt)
            break
        end
    end
    if fast.session_open() then fast.close(s) end
    local waited = 0
    while count_everywhere(item_id) <= before and waited < 6 do
        coroutine.sleep(0.25)
        waited = waited + 0.25
    end
    if count_everywhere(item_id) > before then return true end
    return false, 'nothing came (fewer login points than the price, or this campaign\'s limit reached?)'
end

-- v2.55.0: Windower's resources give an item's flags as a set of names
-- ({Rare = true, ...}); the raw file has a number. Either works here.
local function item_has_flag(r, name, bit)
    local f = r and r.flags
    if type(f) == 'table' then
        if f[name] then return true end
        if type(f.contains) == 'function' then
            local ok, yes = pcall(f.contains, f, name)
            return ok and yes or false
        end
        return false
    end
    f = tonumber(f) or 0
    return math.floor(f / bit) % 2 == 1
end

-- //gh buy <key>. Returns status ('DONE'/'SKIP'/'FAILED'), text.
local function run(key)
    local buys = type(config.greeter_buys) == 'table' and config.greeter_buys or DEFAULT_BUYS
    local b = buys[key] or DEFAULT_BUYS[key]
    if not b then return 'FAILED', 'unknown buy "' .. tostring(key) .. '" (known: shank1)' end
    local r = ITEMS:with('en', b.item) or ITEMS:with('enl', tostring(b.item):lower())
    if not r then return 'FAILED', 'no item called "' .. tostring(b.item) .. '"' end
    local item_id, iname = r.id, r.en
    local me = (my_name() or ''):lower()
    local mail_to = tostring(b.mail_to or ''):lower()
    local entry = load_data().items[item_id]
    local have = count_everywhere(item_id)
    local rare = item_has_flag(r, 'Rare', 0x8000)   -- v2.55.0: flags is a set (Genpopvf 12/20: arithmetic on a table)

    local start = zone_now()
    local bought = false
    if have > 0 and rare then
        log('Greeter: ' .. my_name() .. ' already has ' .. iname .. ' (Rare - one at a time) - not buying, only mailing it.')
    elseif not entry then
        return 'FAILED', 'GardenHelper has not learned ' .. iname .. ' yet - buy one from a Greeter Moogle by hand once (GardenHelper loaded)'
    else
        local now, heard = camp_now()
        if entry.camp ~= '' and entry.camp ~= now then
            if heard then
                return 'FAILED', iname .. ' was learned in the ' .. entry.camp .. ' login campaign, this is the ' .. now .. ' one - buy one by hand once so GardenHelper relearns it'
            end
            return 'FAILED', iname .. ' was learned in the ' .. entry.camp .. ' login campaign - talk to a Greeter Moogle once (open its menu, close it) so GardenHelper hears which campaign is on'
        end
        -- out to the city
        local zone = start
        if zone == GARDEN then
            zone = leave_garden()
            if not zone then return 'FAILED', 'could not leave the Mog Garden' end
            local _, mh = gh.current_zone()
            if mh then return 'FAILED', '"Whence I came" led to the Mog House, not a Port - the Greeter Moogles are in Port San d\'Oria / Port Bastok / Windurst Walls' end
        end
        local city = zone
        if zone == PORT_WINDURST then
            loaded_wait()
            if not nav_to('#n239:-203:-139:Greeter Moogle', WINDURST_WALLS, 'the Greeter Moogle in Windurst Walls') then
                if state.running then gh.enter_garden_from_port(PORT_WINDURST) end
                return 'FAILED', 'aa nav to Windurst Walls failed'
            end
            city = WINDURST_WALLS
        elseif SPOTS[zone] then
            loaded_wait()
        else
            return 'FAILED', 'in ' .. gh.zone_name(zone) .. ' - no Greeter Moogle here (Port San d\'Oria / Port Bastok / Windurst Walls)'
        end
        if not state.running then return 'FAILED', 'stopped' end
        local mob = walk_to_greeter(city)
        local why = nil
        if not mob then
            local px, py = nil, nil
            local me_m = windower.ffxi.get_mob_by_target('me')
            if me_m then px, py = me_m.x, me_m.y end
            why = 'could not reach the Greeter Moogle (stuck at X ' .. string.format('%.1f', px or 0) .. ', Y ' .. string.format('%.1f', py or 0) ..
                ' - add a waypoint in config.greeter_via[' .. city .. '])'
        else
            log('Greeter: buying ' .. iname .. ' from the Greeter Moogle in ' .. gh.zone_name(city) .. '...')
            local ok, err = buy_once(mob, entry, item_id)
            if ok then
                bought = true
                log('Greeter: bought ' .. iname .. '.')
            else
                why = err
            end
        end
        -- back to the Mog Garden
        if state.running then
            if city == WINDURST_WALLS then
                if nav_to('#n240:-197:70:Mog Dinghy', PORT_WINDURST, 'the Mog Dinghy in Port Windurst') then
                    gh.enter_garden_from_port(PORT_WINDURST)
                end
            else
                -- v2.57.0: the recorded waypoints backwards, toward the Mog Dinghy
                local via = via_for(city)
                if type(via) == 'table' and #via > 0 then
                    local first = nearest_via(via)
                    if first > 1 then log('Greeter: walking the recorded route back to the Mog Dinghy (waypoints ' .. first .. '-1)...') end
                    for i = first, 1, -1 do
                        if not state.running then break end
                        local wp = via[i]
                        if wp.x and wp.y then gh.walk_to_xy(wp.x, wp.y, 'Mog Dinghy waypoint ' .. i, {timeout = 30, tolerance = 2, pass_through = i > 1, quiet = true}) end
                    end
                    windower.ffxi.run(false)
                end
                gh.enter_garden_from_port(city)
            end
        end
        if not bought then return 'FAILED', why or 'stopped' end
    end

    -- mail it
    if mail_to == '' or mail_to == me then
        return 'DONE', (bought and 'bought=1' or 'bought=0') .. ' mailed=none'
    end
    if zone_now() ~= GARDEN then
        return 'FAILED', (bought and 'bought=1 ' or '') .. 'not back in the Mog Garden - mail it by hand (//gh mailitem ' .. iname .. ' ' .. mail_to .. ':1)'
    end
    local n = count_everywhere(item_id)
    if n == 0 then return 'FAILED', 'no ' .. iname .. ' to mail' end
    local args = {'mailitem'}
    for w in iname:gmatch('%S+') do args[#args + 1] = w end
    args[#args + 1] = mail_to .. ':' .. n
    local ok = gh.inv_command(args)
    if not ok then return 'FAILED', (bought and 'bought=1 ' or '') .. 'mailing to ' .. mail_to .. ' failed (see the MailItemResult line)' end
    return 'DONE', (bought and 'bought=1' or 'bought=0') .. ' mailed=' .. mail_to .. ':' .. n
end

-- v2.56.0 (Mark, Seedsvf 12/20: "attempt to yield across metamethod/C-call
-- boundary"): pcall can't wrap a step that sleeps (Lua 5.1) - the buy
-- trip sleeps. This catches errors like pcall but runs f in its own
-- coroutine and passes every sleep (yield) on to Windower and back.
local function safe_call(f, ...)
    local co = coroutine.create(f)
    local res = {coroutine.resume(co, ...)}
    while coroutine.status(co) ~= 'dead' do
        res = {coroutine.resume(co, coroutine.yield(unpack(res, 2, table.maxn(res))))}
    end
    return unpack(res, 1, table.maxn(res))
end

function M.command(args)
    local key = tostring(args[2] or ''):lower()
    if key == '' or key == 'help' then
        log('//gh buy shank1 - to the Greeter Moogle of the city you came from, buy the Savory Shank (login points), back to the Mog Garden, mail it to Shadowhammer. Buy one by hand once first (GardenHelper learns the menu). //gh buy list = what is learned.')
        return
    end
    if key == 'via' then
        -- v2.57.0: //gh buy via add | undo | list | clear
        local sub = tostring(args[3] or 'list'):lower()
        local zone = zone_now()
        local t = via_load()
        if sub == 'add' then
            local m = windower.ffxi.get_mob_by_target('me')
            if not m or not m.x then error_log('Greeter: no position right now.') return end
            t[zone] = t[zone] or {}
            table.insert(t[zone], {x = m.x, y = m.y})
            via_save(t)
            log(string.format('Greeter: waypoint %d for %s saved (X %.1f, Y %.1f). Walk on and //gh buy via add at the next corner; stop next to the Greeter Moogle.', #t[zone], gh.zone_name(zone), m.x, m.y))
        elseif sub == 'undo' then
            if t[zone] and #t[zone] > 0 then table.remove(t[zone]) via_save(t) end
            log('Greeter: ' .. gh.zone_name(zone) .. ' now has ' .. (t[zone] and #t[zone] or 0) .. ' waypoint(s).')
        elseif sub == 'clear' then
            t[zone] = nil
            via_save(t)
            log('Greeter: waypoints for ' .. gh.zone_name(zone) .. ' cleared.')
        else
            local n = 0
            for z, pts in pairs(t) do
                n = n + 1
                local parts = {}
                for i, wp in ipairs(pts) do table.insert(parts, string.format('%d: %.1f,%.1f', i, wp.x, wp.y)) end
                log('Greeter: ' .. gh.zone_name(z) .. ' - ' .. table.concat(parts, ' | '))
            end
            if n == 0 then log('Greeter: no waypoints recorded. Stand at the Mog Dinghy landing, walk toward the Greeter Moogle and //gh buy via add at each corner.') end
        end
        return
    end
    if key == 'list' then
        local data, n = load_data(), 0
        for id, e in pairs(data.items) do
            n = n + 1
            log(string.format('Greeter: %s - %s login campaign%s, learned %s by %s.', ITEMS[id] and ITEMS[id].en or tostring(id),
                e.camp or '?', (tonumber(e.price) or 0) > 0 and (', ' .. e.price .. ' points') or '', e.at or '?', e.by or '?'))
        end
        if n == 0 then log('Greeter: nothing learned yet - buy a prize from a Greeter Moogle by hand once.') end
        return
    end
    local ok, status, text = safe_call(run, key)
    if not ok then status, text = 'FAILED', 'error: ' .. tostring(status) end
    if status ~= 'DONE' then error_log('Buy ' .. key .. ': ' .. tostring(text)) end
    log('BuyResult: ' .. status .. ' ' .. key .. ' ' .. tostring(text) .. ' camp=' .. ((camp_now()):gsub(' ', '_')))
end

return M
end
