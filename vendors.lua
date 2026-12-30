-- =====================================================================
-- vendors.lua - GardenHelper module (v2.63.0): //gh sell away from the
-- Mog Garden. Finds the closest shop NPC in the zone, goes to it, opens
-- its shop by packet and sells (inv.lua does the selling).
--
--   Which NPCs are shops: SHOPS below (zone, name, spot) plus every shop
--   you open by hand - learned into data/vendors.lua, shared by every
--   character on this PC. Guild shops are left out (they buy differently).
--   Getting there: up to vendor_straight_yalms in a straight line, else
--   AutoAttack's "aa nav" (it walks around walls); without AutoAttack a
--   straight walk. A shop that does not open = the next closest one, up
--   to vendor_max_tries.
--   No shop NPC in the zone (or none opened): the sale waits for the
--   next shop you open yourself, as before.
-- Kinds: s = shop, r = regional merchant (closed when another nation has
-- the region: tried later), o = outpost vendor (small menu first).
-- =====================================================================
return function(gh)

local config, state = gh.config, gh.state
local log, debug_log, error_log = gh.log, gh.debug_log, gh.error_log
local M = {bad = {}, seen = nil}
local DATA_FILE = windower.addon_path .. 'data/vendors.lua'

-- Menus with one known answer that opens a shop: [menu id] = option.
local MENU_OPTION = {
    [9601] = 1,       -- Curio Vendor Moogle: Medicines
    [32756] = 1,      -- outpost vendors
}

local SHOPS = {   -- [zone] = "kind:name:x:y|..."
    -- Bibiki Bay
    [4] = "s:Pohka Chichiyowahl:-416:-430",
    -- Oldton Movalpolos
    [11] = "o:Bartabaq:-262:-49",
    -- Lufaise Meadows
    [24] = "o:Jersey:-549:-54",
    -- Tavnazian Safehold
    [26] = "s:Caiphimonride:-25:21|s:Komalata:-73:64|s:Mazuro-Oozuro:-89:9|s:Melleupaux:-32:0|s:Migran:29:14|s:Misseulieu:32:-3|s:Nilerouche:-83:72",
    -- Al Zahbi
    [48] = "s:Allard:75:55|s:Chayaya:76:24|s:Zafif:54:23",
    -- Aht Urhgan Whitegate
    [50] = "s:Bajahb:77:-88|s:Dwago:22:114|s:Fayeewah:81:-140|s:Gavrie:-115:15|s:Khaf Jhifanm:-22:-117|s:Malfud:-97:15|s:Mazween:-74:78|s:Yafaaf:77:-140",
    -- Nashmau
    [53] = "s:Chichiroon:-10:39|s:Jajaroon:-14:29|s:Mamaroon:32:25|s:Pipiroon:3:48|s:Poporoon:-3:34|s:Wata Khamazom:11:-67|s:Yoyoroon:-17:72",
    -- Chocobo Circuit
    [70] = "s:Palson:-373:-537|s:Reinwald:-266:-537",
    -- Bastok Markets [S]
    [87] = "s:Blingbrix:-185:-25|s:Silke:-44:-134",
    -- Windurst Waters [S]
    [94] = "s:Ezura-Romazura:-71:-161|s:Pelftrix:154:-20",
    -- Fort Karugo-Narugo [S]
    [96] = "s:Spondulix:-63:-5",
    -- West Ronfaure
    [100] = "o:Harvetour:-451:-213",
    -- Valkurm Dunes
    [103] = "o:Medicine Axe:142:107",
    -- Jugner Forest
    [104] = "o:Mionie:53:-14",
    -- North Gustaberg
    [106] = "o:Kuleo:-590:59",
    -- Pashhow Marshlands
    [109] = "o:Tahmasp:465:414",
    -- Beaucedine Glacier
    [111] = "o:Gueriette:-27:-119",
    -- Xarcabard
    [112] = "o:Pelogrant:210:-200",
    -- Cape Teriggan
    [113] = "o:Bright Moon:-187:-61",
    -- Eastern Altepa Desert
    [114] = "o:Sowande:-259:-250",
    -- West Sarutabaruta
    [115] = "o:Mahien-Uhien:-11:311",
    -- Buburimu Peninsula
    [118] = "o:Lobho Ukipturi:-485:48",
    -- Meriphataud Mountains
    [119] = "o:Mushosho:-289:416",
    -- The Sanctuary of Zi'Tah
    [121] = "o:Kasim:-48:-149",
    -- Yuhtunga Jungle
    [123] = "o:Robino-Mobino:-246:-404",
    -- Yhoator Jungle
    [124] = "o:Mugha Dovajaiho:204:-81",
    -- Qufim Island
    [126] = "o:Jiwon:-249:298",
    -- The Eldieme Necropolis [S]
    [175] = "s:Layton:383:4",
    -- Ship bound for Selbina
    [220] = "s:Maera:-1:-9",
    -- Ship bound for Mhaura
    [221] = "s:Chhaya:-1:-9",
    -- Ship bound for Selbina
    [227] = "s:Maera:-1:-9",
    -- Ship bound for Mhaura
    [228] = "s:Chhaya:-1:-9",
    -- Southern San d'Oria
    [230] = "r:Apairemant:73:0|s:Ashene:69:62|s:Aveline:-139:49|s:Benaige:-141:50|s:Capucine:-145:-12|s:Carautia:68:39|r:Corua:-64:-9|s:Ferdoulemiont:11:-96|s:Lusiane:-141:15|r:Machielle:-73:-1|s:Miogique:68:37|s:Ostalie:-143:-12|r:Phamelise:64:-8|r:Pourette:33:-13|s:Shilah:93:117|s:Thadiene:69:64|s:Valeriano:-22:-12|s:Victoire:68:38",
    -- Northern San d'Oria
    [231] = "r:Antonian:4:49|s:Arachagnon:-141:272|s:Arlenne:-188:204|r:Attarena:122:3|s:Boncort:-156:49|r:Eugballion:-62:54|r:Millechuca:80:30|r:Palguevion:-138:155|s:Tavourine:-186:208|r:Vichuel:-142:220",
    -- Port San d'Oria
    [232] = "s:Albinie:-12:22|r:Bonmaurieut:-22:-121|s:Coullave:-95:-127|s:Croumangue:-65:-32|s:Curio Vendor Moogle:52:-114|r:Deguerendars:-63:-43|r:Fiva:-52:20|r:Milva:-27:-2|r:Nimia:-46:-63|r:Patolle:-58:-84|s:Regine:68:-74|r:Vendavoq:-11:-101",
    -- Bastok Mines
    [234] = "r:Aulavia:-49:-38|s:Boytz:-28:-7|s:Deegis:-25:13|r:Emaliveulaux:-64:40|r:Faustin:62:-96|r:Galdeo:-138:29|s:Gelzerio:-15:-7|s:Griselda:-26:52|r:Mille:-58:39|s:Neigepance:47:-102|s:Proud Beard:94:-77|r:Rodellieux:-19:-1|r:Tibelda:-126:25|s:Zemedars:-25:4",
    -- Bastok Markets
    [235] = "s:Brunhilde:-306:-152|s:Carmelide:-152:-70|s:Charging Chocobo:-302:-157|s:Harmodios:-80:-135|s:Hortense:-83:-132|s:Mjoll:-319:-178|s:Olwyn:-322:-169|s:Peritrage:-287:-143|s:Raghd:-149:-75|s:Sororo:-220:52|s:Teerth:-205:-57|s:Zaira:-217:49|s:Zhikkom:-289:-135",
    -- Port Bastok
    [236] = "r:Bagnobrok:16:22|r:Belka:-129:-14|s:Curio Vendor Moogle:82:-241|s:Denvihr:-49:-11|r:Dhen Tevryukoh:36:2|r:Evelyn:58:-10|s:Galvin:-143:-21|s:Melloa:-167:3|s:Numa:-135:-17|r:Rosswald:49:-3|s:Sawyer:-160:16|s:Sugandhi:-50:2|s:Valeriano:96:-62|r:Vattian:-82:26|r:Zoby Quhyo:61:-17",
    -- Metalworks
    [237] = "s:Nogga:-28:26|s:Olaf:-22:31|r:Takiyah:48:19|s:Tomasa:-13:-21|s:Vicious Eye:-106:-29",
    -- Windurst Waters
    [238] = "r:Ahyeekih:6:19|r:Baehu-Faehu:-31:216|s:Chomo Jinjahl:-105:74|s:Ensasa:18:67|r:Fomina:-206:-176|s:Hilkomu-Makimu:-93:-146|r:Jourille:111:48|r:Maqu Molpih:-48:-183|s:Ness Rugetomal:-76:-7|s:Orez-Ebrez:-68:-146|r:Otete:39:-186|r:Prestapiq:-12:127|s:Shohrun-Tuhrun:-87:-142|s:Taajiji:-67:28|s:Upih Khachla:18:69",
    -- Port Windurst
    [240] = "r:Alizabe:-153:138|s:Aroro:19:76|s:Curio Vendor Moogle:214:217|s:Drozga:7:106|s:Guruna-Maguruna:18:4|s:Hohbiba-Mubiba:17:37|s:Kucha Malkobhi:-86:109|s:Kumama:19:4|s:Kususu:18:77|r:Lebondur:-80:145|r:Posso Ruhbini:-134:109|s:Ryan:9:107|r:Sattsuh Ahkanpari:208:215|r:Sheia Pohrichamaha:-224:224|s:Taniko-Maniko:18:36|s:Uli Pehkowa:236:105|r:Zoreen:202:115",
    -- Windurst Woods
    [241] = "r:Bin Stejihna:-57:47|s:Manyny:19:-156|s:Meriri:-76:-128|r:Millerovieunet:65:-105|s:Mono Nchaa:18:-156|r:Nhobi Zalkia:-31:52|r:Nya Labiccio:-6:-87|s:Quesse:132:-133|s:Retto-Marutto:-6:-133|r:Taraihi-Perunhi:100:-60|s:Valeriano:15:-50|s:Wije Tiren:52:52",
    -- Ru'Lude Gardens
    [243] = "s:Dabih Jajalioh:-65:-35",
    -- Upper Jeuno
    [244] = "s:Afdeen:1:22|s:Antonia:-34:76|s:Areebah:-39:138|s:Champalpieu:-37:134|s:Coumuna:-37:75|s:Deadly Minnow:-2:36|s:Glyke:-103:94|s:Khe Chalahko:-4:34|s:Leillaine:-52:7|s:Mejuone:-57:105|s:Theraisie:-44:138",
    -- Lower Jeuno
    [245] = "s:Adelflete:-36:-120|s:Chenokih:-23:-96|s:Chetak:-20:-92|s:Creepstix:-46:-118|s:Hasim:-27:-89|s:Matoaka:-37:-122|s:Morefie:-38:-124|s:Pawkrix:-27:-144|s:Rhimonne:-84:-195|s:Stinknix:-51:-117|s:Susu:-29:-92|s:Taza:-28:-90|s:Yoskolo:-21:-56",
    -- Port Jeuno
    [246] = "s:Challoux:-18:2|s:Gekko:-67:-5|s:Kindlix:-19:23|s:Leyla:-67:-1|s:Pyropox:-18:25",
    -- Rabao
    [247] = "s:Brave Ox:-43:70|s:Brave Wolf:-10:82|s:Generoit:-15:82|s:Scamplix:-39:71|s:Shiny Teeth:-34:103",
    -- Selbina
    [248] = "s:Chutarmire:-5:7|s:Dohdjuma:-59:-29|s:Falgima:6:5|s:Herminia:56:9|s:Quelpia:6:7|s:Torapiont:64:13",
    -- Mhaura
    [249] = "s:Celestina:-38:76|s:Graine:17:69|s:Pikini-Mikini:-47:35|s:Runito-Monito:14:89|s:Tya Padolih:-50:32",
    -- Kazham
    [250] = "s:Ghemi Sinterilo:-21:-2|s:Khifo Ryuhkowa:27:-103|s:Mamerie:-56:-94|s:Nuh Celodehki:51:-32|s:Pahya Lolohoiv:57:-52|s:Tahn Posbei:5:-104|s:Tatapp:70:-129|s:Toji Mumosulah:51:-51",
    -- Norg
    [252] = "s:Solby-Maholby:-30:-34",
    -- Western Adoulin
    [256] = "s:Ansegusele:74:-127|s:Defliaa:44:-114|s:Eukalline:41:122|s:Flapano:70:-14|s:Hujette:35:-56|s:Ishvad:44:126|s:Kanil:154:-5|s:Ledericus:37:118|s:Minnifi Delqabba:77:-126|s:Preterig:6:-54|s:Tevigogo:-152:-36|s:Theophylacte:154:-33",
}

-- ---- shops learned by hand (data/vendors.lua) ----
-- [zone] = {[name] = {x, y, menu, option}} (menu / option 0 = none)
local function seen()
    if M.seen then return M.seen end
    M.seen = {}
    local chunk = loadfile(DATA_FILE)
    if chunk then
        local ok, t = pcall(chunk)
        if ok and type(t) == 'table' then M.seen = t end
    end
    return M.seen
end

local function save_seen()
    local f = io.open(DATA_FILE, 'w')
    if not f then return end
    f:write('-- GardenHelper: shop NPCs you opened by hand - [zone] = {[name] = {x, y, menu, option}}. Learned automatically.\nreturn {\n')
    local zones = {}
    for z in pairs(M.seen) do table.insert(zones, z) end
    table.sort(zones)
    for _, z in ipairs(zones) do
        local names = {}
        for n in pairs(M.seen[z]) do table.insert(names, n) end
        table.sort(names)
        for i, n in ipairs(names) do
            local v = M.seen[z][n]
            names[i] = string.format('[%q] = {%d, %d, %d, %d}', n, v[1], v[2], v[3] or 0, v[4] or 0)
        end
        f:write('    [' .. z .. '] = {' .. table.concat(names, ', ') .. '},\n')
    end
    f:write('}\n')
    f:close()
end

local function u16(d, i) return d:byte(i) + d:byte(i + 1) * 256 end
local function u32(d, i) return u16(d, i) + u16(d, i + 2) * 65536 end
local function round(n) return math.floor((n or 0) + 0.5) end

local talk = nil   -- the last NPC talked to: {id, at, menu, options = {}}
windower.register_event('outgoing chunk', function(id, d, _, injected)
    if injected then return end   -- only what you do by hand
    if id == 0x01A and #d >= 12 and u16(d, 11) == 0 then
        talk = {id = u32(d, 5), at = os.clock(), options = {}}
    elseif id == 0x05B and talk and #d >= 20 and u32(d, 5) == talk.id then
        talk.menu = u16(d, 19)
        table.insert(talk.options, {u32(d, 9), u16(d, 15)})
        talk.at = os.clock()
    end
end)

windower.register_event('incoming chunk', function(id)
    if id ~= 0x03C or not talk then return end
    local t = talk
    talk = nil
    if os.clock() - t.at > 20 or #t.options > 1 or (t.options[1] and t.options[1][2] ~= 0) then return end
    local mob = windower.ffxi.get_mob_by_id(t.id)
    local info = windower.ffxi.get_info()
    if not mob or not mob.name or not info or info.mog_house or info.zone == gh.MOG_GARDEN_ZONE_ID then return end
    M.bad[info.zone .. mob.name] = nil
    local s = seen()
    s[info.zone] = s[info.zone] or {}
    local old = s[info.zone][mob.name]
    local new = {round(mob.x), round(mob.y), t.menu or 0, t.options[1] and t.options[1][1] or 0}
    if old and old[3] == new[3] and old[4] == new[4] then return end
    s[info.zone][mob.name] = new
    save_seen()
end)

-- ---- where ----
local function me() return windower.ffxi.get_mob_by_target('me') end

-- The loaded NPC called name (closest one), or nil.
local function live(name)
    local best
    for _, m in pairs(windower.ffxi.get_mob_array() or {}) do
        if type(m) == 'table' and m.name == name and m.valid_target ~= false and m.distance and m.index and m.index ~= 0
            and (not best or m.distance < best.distance) then best = m end
    end
    return best
end

local function yalms(c)
    local m = live(c.name)
    if m then return math.sqrt(m.distance), m end
    local p = me()
    if not p or not p.x then return 999 end
    return math.sqrt((c.x - p.x) ^ 2 + (c.y - p.y) ^ 2)
end

-- Shop NPCs of this zone, closest first.
function M.closest()
    local info = windower.ffxi.get_info()
    if not info or info.mog_house then return {} end
    local out, have = {}, {}
    local function add(name, x, y, kind, menu, option)
        if have[name] then
            if menu then have[name].menu, have[name].option = menu, option end
            return
        end
        local bad = M.bad[info.zone .. name]
        if bad and os.time() - bad < 600 then return end
        local c = {name = name, x = x, y = y, kind = kind, menu = menu, option = option}
        local d, mob = yalms(c)
        -- NPCs load within ~50 yalms: close to its spot and not there = gone
        if not mob and d < 35 then return end
        c.dist = d
        c.rank = d + (kind == 'r' and 25 or 0)
        have[name] = c
        table.insert(out, c)
    end
    for kind, name, x, y in (SHOPS[info.zone] or ''):gmatch('(%l):([^:|]+):(%-?%d+):(%-?%d+)') do
        add(name, tonumber(x), tonumber(y), kind)
    end
    for name, v in pairs(seen()[info.zone] or {}) do
        add(name, v[1], v[2], 's', (v[3] or 0) ~= 0 and v[3] or nil, v[4])
    end
    table.sort(out, function(a, b) return a.rank < b.rank end)
    return out
end

-- ---- getting there ----
local REACH = 5

local function nav(c)
    local d, mob = yalms(c)
    local zone = windower.ffxi.get_info().zone
    local cmd = string.format('aa nav #n%d:%d:%d:%s', zone, round(mob and mob.x or c.x), round(mob and mob.y or c.y), c.name)
    windower.send_command(cmd)
    state.expecting_zone = true   -- aa may use a Home Point inside a big zone
    local limit = tonumber(config.vendor_nav_seconds) or 120
    local t0, last, still, moved, resent = os.clock(), nil, 0, false, false
    while state.running and os.clock() - t0 < limit do
        coroutine.sleep(0.5)
        local m
        d, m = yalms(c)
        if d <= REACH - 0.5 then break end
        if not m and d < 25 then break end   -- close to its spot: it isn't there
        local p = me()
        if p and p.x then
            if last and math.abs(p.x - last.x) + math.abs(p.y - last.y) < 0.3 then
                still = still + 0.5
            else
                if last then moved = true end
                still = 0
            end
            last = {x = p.x, y = p.y}
        end
        if still >= 6 then
            if not moved or resent then break end   -- AutoAttack not loaded, or stuck for good
            resent, still = true, 0
            windower.send_command(cmd)
        end
    end
    state.expecting_zone = false
    if moved then windower.send_command('aa nav cancel') end
    windower.ffxi.run(false)
    coroutine.sleep(0.4)
    return yalms(c) <= REACH + 0.5
end

local function approach(c)
    local d, mob = yalms(c)
    if mob and d <= REACH then return true end
    local straight = tonumber(config.vendor_straight_yalms) or 12
    local function walk()
        local _, m = yalms(c)
        gh.walk_to_xy(m and m.x or c.x, m and m.y or c.y, c.name, {tolerance = 3,
            stop_check = function() return (yalms(c)) <= REACH - 1 end})
        return state.running and (yalms(c)) <= REACH + 0.5
    end
    if mob and d <= straight and walk() then return true end
    if not state.running then return false end
    log('Going to ' .. c.name .. ' (' .. round(d) .. ' yalms)...')
    if nav(c) then return true end
    if not state.running then return false end
    d, mob = yalms(c)
    return mob ~= nil and d <= 50 and walk()
end

-- ---- opening the shop ----
-- true = open (inv.lua saw the item list), or false + why.
local function open_shop(INV, c)
    local _, mob = yalms(c)
    if not mob then return false, 'not here' end
    if not state.fast or not state.fast.talk then return false, 'fast.lua is not loaded' end
    INV.sell_arm()
    local s = state.fast.talk(mob.id, c.name, 0x40000000)
    if s.kind == 'menu' or s.kind == 'event' then
        local option = c.menu == s.menu and c.option or MENU_OPTION[s.menu]
        if not option then
            state.fast.close(s)
            return false, 'it answered with a menu GardenHelper does not know (' .. tostring(s.menu) .. ') - open its shop once by hand to teach it'
        end
        state.fast.choose(s, option, false)
    elseif s.kind == 'out_of_range' then
        return false, 'too far away'
    end
    local waited = 0
    while not state.shop_open and waited < 2.5 and state.running do
        coroutine.sleep(0.1)
        waited = waited + 0.1
    end
    if state.shop_open then return true end
    return false, 'its shop did not open'
end

local function close_shop()
    for _ = 1, 3 do
        gh.press_key('escape')
        coroutine.sleep(0.4)
        local info = windower.ffxi.get_info()
        if not info or not info.menu_open then break end
    end
    if state.fast and state.fast.free_player then state.fast.free_player() end
end

-- //gh sell away from the garden (state.running is set by the caller).
-- 'DONE', 'FAILED', or 'READY' (waiting for a shop you open).
function M.sell(INV)
    local units, err = INV.sell_prepare()
    if units == nil then
        error_log('Sell: ' .. tostring(err))
        return 'FAILED'
    end
    if units == 0 then
        log('Sell: nothing to sell in main inventory (item table action "sell" / "save" above min_save).')
        return 'DONE'
    end
    local p = windower.ffxi.get_player()
    if p and p.status == 1 then
        error_log('Sell: you are fighting - not walking to a vendor.')
        INV.vendor_arm()
        return 'READY'
    end
    local tries = tonumber(config.vendor_max_tries) or 3
    local list = M.closest()
    if #list == 0 then log('Sell: no shop NPC known in ' .. gh.zone_name(windower.ffxi.get_info().zone) .. '.') end
    for i = 1, math.min(tries, #list) do
        local c = M.closest()[1]   -- asked again: you may have moved
        if not c or not state.running then break end
        log('Closest vendor: ' .. c.name .. ' (' .. round(c.dist) .. ' yalms).')
        local why = 'could not get to it'
        if approach(c) then
            local ok
            ok, why = open_shop(INV, c)
            if ok then
                local sold, serr = INV.sell_at_shop()
                close_shop()
                if not sold then
                    error_log('Sell: ' .. tostring(serr))
                    return 'FAILED'
                end
                if state.running then INV.drop_now() end
                return 'DONE'
            end
            INV.sell_disarm()
        end
        if not state.running then break end
        M.bad[windower.ffxi.get_info().zone .. c.name] = os.time()
        error_log(c.name .. ': ' .. why .. '.')
    end
    INV.sell_disarm()
    if not state.running then return 'FAILED' end   -- //gh stop
    INV.vendor_arm()
    return 'READY'
end

return M
end
