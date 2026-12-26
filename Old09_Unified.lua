script_name('Old 09 Family HUD')
script_version('3.6.9')
script_properties('work-in-pause')

local json = require 'cjson'
local encoding = require 'encoding'
local hasEvents, events = pcall(require, 'lib.samp.events')
local directory = assert(thisScript().path:match('^(.*[\\/])'))
local configPath = directory .. 'Old09_Family_HUD.json'
local serverHost, serverPort = '185.169.134.67', 7777
local fonts = { 'Segoe UI', 'Tahoma', 'Verdana', 'Consolas' }
local defaults = {
    ['009F00']='Grove', ['B313E7']='Ballas', ['FFDE24']='Vagos', ['01FCFF']='Aztecas', ['2A9170']='Rifa',
    ['DDA701']='LCN', ['FF0000']='Yakuza', ['B4B5B7']='Russian Mafia',
    ['333333']='Mongols MC', ['F45000']='Warlocks MC', ['2C9197']='Pagans MC'
}
local settings = { font = 1, size = 8, x = 98, y = 66, visible = true, compact_layout = true, right_layout = true, auto_sync = true, members = {}, factions_by_color = {}, collapsed_factions = {} }
local online, connected = {}, false
local font, fontIndex, fontSize, layout
local dialog, dialogResponse
local previousDialog = 29208
local rosterRequest, rosterDialog
local nextSample, nextAutoSync = 0, 0
local autoInterval = 60000
local familyOnline, sendingRoster
local placement

local function fromGame(value) return encoding.UTF8:encode(value or '', 'CP1251') end
local function toGame(value) return encoding.UTF8:decode(value, 'CP1251') end
local function trim(value) return value:match('^%s*(.-)%s*$') end
local function clean(value) return trim(value:gsub('%{%x%x%x%x%x%x%x?%x?%}', ''):gsub('%c', ' ')) end
local function validNick(nick)
    return #nick >= 3 and #nick <= 24 and nick:match('^[A-Za-z0-9_%[%]()%$@%.=]+$') ~= nil
end
local function rgbKey(value)
    local hex = trim(value):match('^#?(%x%x%x%x%x%x)$')
    return hex and hex:upper()
end
local function clamp(value, fallback, min, max)
    if type(value) ~= 'number' or value ~= value then return fallback end
    return math.max(min, math.min(max, value))
end
local function bounded(value, fallback, min, max)
    return math.floor(clamp(value, fallback, min, max))
end
local function chat(value)
    sampAddChatMessage(toGame('[OLD 09] ' .. value), (settings.suite and settings.suite.red*65536+settings.suite.green*256+settings.suite.blue or 0xC084FC))
end

local function readJson(path)
    local file = io.open(path, 'rb')
    if not file then return nil end
    local text = file:read('*a'):gsub('^\239\187\191', '')
    file:close()
    local ok, value = pcall(json.decode, text)
    return ok and type(value) == 'table' and value or nil
end

local function loadSettings()
    local saved = readJson(configPath) or readJson(configPath .. '.bak')
    if not saved then saved = readJson(directory .. 'old09_roster.json') end
    if not saved then return end
    settings.font = bounded(saved.font, 1, 1, #fonts)
    settings.size = bounded(saved.size, 8, 8, 32)
    if saved.right_layout then
        settings.x = clamp(saved.x, 98, 0, 100)
    else
        settings.size = math.min(settings.size, 8)
    end
    settings.y = clamp(saved.y, 66, 0, 100)
    settings.visible = saved.visible ~= false
    settings.auto_sync = saved.auto_sync ~= false
    if not saved.compact_layout then
        if settings.y == 30 then settings.y = 66 end
    end
    local seen = {}
    if type(saved.members) == 'table' then
        for _, member in ipairs(saved.members) do
            if type(member) == 'table' and type(member.nick) == 'string' and validNick(member.nick) then
                local key = member.nick:lower()
                if not seen[key] then
                    local faction = type(member.faction) == 'string' and clean(member.faction) or ''
                    settings.members[#settings.members + 1] = { nick = member.nick, faction = faction }
                    seen[key] = true
                end
            end
        end
    end
    if type(saved.collapsed_factions) == 'table' then
        for key, name in pairs(saved.collapsed_factions) do
            if type(key) == 'string' and type(name) == 'string' and name ~= '' then
                settings.collapsed_factions[key] = clean(name)
            end
        end
    end
    if type(saved.factions_by_color) == 'table' then
        for key, faction in pairs(saved.factions_by_color) do
            local rgb = type(key) == 'string' and rgbKey(key)
            if rgb and type(faction) == 'string' and clean(faction) ~= '' then
                settings.factions_by_color[rgb] = clean(faction)
            end
        end
    end
end

local function saveSettings()
    local temp, backup = configPath .. '.tmp', configPath .. '.bak'
    local file = io.open(temp, 'wb')
    if not file then return false end
    local ok, content = pcall(json.encode, settings)
    local written = ok and file:write(content)
    if not file:close() or not written then os.remove(temp); return false end
    local old = io.open(configPath, 'rb')
    if old then
        old:close()
        os.remove(backup)
        if not os.rename(configPath, backup) then os.remove(temp); return false end
    end
    if os.rename(temp, configPath) then return true end
    if old then os.rename(backup, configPath) end
    os.remove(temp)
    return false
end

local function applyChange()
    nextSample = 0
    if saveSettings() then chat('Настройки сохранены.')
    else chat('Изменение действует до перезапуска. Записать настройки не удалось.') end
end

local function findMember(nick)
    local key = nick:lower()
    for index, member in ipairs(settings.members) do
        if member.nick:lower() == key then return index, member end
    end
end

local function setMember(nick, faction, keepExisting)
    local _, previous = findMember(nick)
    if previous then
        if faction ~= '' or not keepExisting then previous.faction = faction end
    else
        settings.members[#settings.members + 1] = { nick = nick, faction = faction }
    end
end

local function russianLower(value)
    return (value:lower():gsub('Ё', 'ё'):gsub('\208[\144-\175]', function(pair)
        local code = pair:byte(2)
        return code < 160 and string.char(208, code + 32) or string.char(209, code - 32)
    end))
end

local function playerColor(id)
    local value = sampGetPlayerColor(id)
    return type(value) == 'number' and value ~= 0 and string.format('%06X', value % 0x1000000) or nil
end

local suite = { count={}, players={}, me=-1 }
local function refresh()
    local host, port = sampGetCurrentServerAddress()
    connected = host == serverHost and tonumber(port) == serverPort and sampIsLocalPlayerSpawned()
    online = {}
    if not connected then familyOnline = nil; suite.expected=nil; suite.ids=nil; suite.loaded=nil; return end
    suite.count, suite.players, suite.me = {}, {}, -1
    local ids = {}
    for id = 0, 999 do
        if sampIsPlayerConnected(id) then
            local nick = sampGetPlayerNickname(id)
            if nick and nick ~= '' then ids[nick:lower()] = id
                local color = playerColor(id)
                local group = settings.factions_by_color[color] or defaults[color]
                if group then suite.count[group]=(suite.count[group] or 0)+1 end
                suite.players[id]={nick=nick,group=group}
            end
        end
    end
    local found, ownId = sampGetPlayerIdByCharHandle(PLAYER_PED)
    if found then
        suite.me=ownId
        local nick = sampGetPlayerNickname(ownId)
        if nick and nick ~= '' then ids[nick:lower()] = ownId end
    end
    for _, member in ipairs(settings.members) do
        local id = suite.ids and suite.ids[member.nick:lower()] or ids[member.nick:lower()]
        if id ~= nil and (not familyOnline or familyOnline[member.nick:lower()]) then
            local rgb = ids[member.nick:lower()]==id and playerColor(id) or nil
            local guess = settings.factions_by_color[rgb] or defaults[rgb]
            local faction = guess or member.faction
            local suffix = faction ~= '' and toGame('  -  ' .. faction) or ''
            local label = string.format('%s [%d]', member.nick, id)
            online[#online + 1] = {
                id=id, nick=member.nick, label = label, faction = faction, rgb = rgb,
                color = rgb and (0xFF000000 + tonumber(rgb, 16)) or 0xFFF2F5F8,
                text = label .. suffix
            }
        end
    end
    table.sort(online, function(a, b) return a.text:lower() < b.text:lower() end)
end

local function closePlacement()
    if not placement then return end
    placement = nil
    showCursor(false)
end

local function startPlacement()
    if not connected then return chat('Перемещение доступно после входа на Saint-Louis.') end
    if placement then return end
    placement = {}
    showCursor(true)
    chat('Наведи список на нужное место. ЛКМ — поставить, Esc — отменить.')
end

function onScriptTerminate(script)
    if script == thisScript() then closePlacement(); if suite.stop then suite.stop() end end
end

function onWindowMessage(message, key, param)
    if suite.bp and suite.bp.input then suite.bp.input(message, key, param) end
    if not placement then return end
    if message == 0x0100 and key == 27 then
        consumeWindowMessage(true, false)
        closePlacement()
    elseif message == 0x0008 then
        closePlacement()
    end
end
local function factionOrder(a, b)
    if a.key == '' then return false end
    if b.key == '' then return true end
    return a.key < b.key
end

local function groupOnlineFactions()
    local groups, byFaction = {}, {}
    for _, player in ipairs(online) do
        local key = russianLower(player.faction)
        local group = byFaction[key]
        if not group then
            group = { key = key, name = key ~= '' and player.faction or 'Фракция неизвестна', players = {} }
            byFaction[key] = group
            groups[#groups + 1] = group
        end
        group.players[#group.players + 1] = player
    end
    return groups
end

local function buildHudLayout(sw, sh)
    local height = math.max(9, renderGetFontDrawHeight(font)) + 1
    local title = toGame('OLD 09 FAMILY | #IMSUB | '..suite.label())
    local groups = groupOnlineFactions()
    table.sort(groups, factionOrder)

    local function arrange(limit)
        local columns = { {} }
        local column = columns[1]
        local function nextColumn()
            column = {}
            columns[#columns + 1] = column
        end
        for _, group in ipairs(groups) do
            local count = #group.players
            local collapsed = settings.collapsed_factions[group.key] ~= nil
            local heading = toGame(string.format('%s%s (%d)', collapsed and '[+] ' or '', group.name, count))
            local visiblePlayers = collapsed and 0 or count
            if #column + math.min(limit, visiblePlayers + 1) > limit then nextColumn() end
            column[#column + 1] = { text = heading, color = 0xFFFFDB9C }
            for index = 1, visiblePlayers do
                local player = group.players[index]
                if #column == limit then
                    nextColumn()
                    column[#column + 1] = { text = heading, color = 0xFFFFDB9C }
                end
                column[#column + 1] = { text = player.label, color = player.color }
            end
        end
        return columns
    end

    local function measure(columns)
        local width, rows = 0, 0
        for _, column in ipairs(columns) do
            column.width = 0
            for _, line in ipairs(column) do
                line.width = renderGetFontDrawTextLength(font, line.text)
                column.width = math.max(column.width, line.width)
            end
            width = width + column.width
            rows = math.max(rows, #column)
        end
        return width + (#columns - 1) * 16, rows
    end

    local columns = arrange(math.max(2, math.floor(sh * 0.50 / height) - 1))
    local width, rows = measure(columns)
    if width > sw - 16 then
        columns = arrange(math.max(2, math.floor((sh - 24) / height) - 1))
        width, rows = measure(columns)
    end
    local titleWidth = renderGetFontDrawTextLength(font, title)
    return {
        online = online, sw = sw, sh = sh, title = title, height = height, columns = columns,
        width = math.max(width, titleWidth), titleWidth = titleWidth, columnsWidth = width,
        bodyHeight = (1 + rows) * height
    }
end

local function drawHud()
    if not connected or isPauseMenuActive() or sampIsDialogActive() or sampIsScoreboardOpen() then
        closePlacement()
        return
    end
    if not settings.visible and not placement then return end
    if not font or fontIndex ~= settings.font or fontSize ~= settings.size then
        if font and font ~= 0 then renderReleaseFont(font) end
        font = renderCreateFont(fonts[settings.font], settings.size, 5)
        fontIndex, fontSize = settings.font, settings.size
        layout = nil
    end
    if not font or font == 0 then return end
    local sw, sh = getScreenResolution()
    if not layout or layout.online ~= online or layout.sw ~= sw or layout.sh ~= sh then
        layout = buildHudLayout(sw, sh)
    end
    local xRange = math.max(0, sw - layout.width - 16)
    local yRange = math.max(0, sh - layout.bodyHeight - 16)
    local x = math.floor(8 + xRange * settings.x / 100)
    local y = math.floor(8 + yRange * settings.y / 100)
    if placement then
        local mouseX, mouseY = getCursorPos()
        x = clamp(mouseX + 10, x, 8, 8 + xRange)
        y = clamp(mouseY + 10, y, 8, 8 + yRange)
        local held = isKeyDown(1)
        if held and placement.ready then
            placement.clicked = true
        elseif not held and placement.clicked then
            if xRange > 0 then settings.x = (x - 8) * 100 / xRange end
            if yRange > 0 then settings.y = (y - 8) * 100 / yRange end
            closePlacement()
            applyChange()
        elseif not held then
            placement.ready = true
        end
    end
    local titleX = x + math.floor((layout.width - layout.titleWidth) / 2)
    renderFontDrawText(font, layout.title, titleX, y, 0xFF000000+suite.rgb)
    local columnX = x + math.floor((layout.width - layout.columnsWidth) / 2)
    for _, column in ipairs(layout.columns) do
        for row, line in ipairs(column) do
            local lineX = columnX + math.floor((column.width - line.width) / 2)
            renderFontDrawText(font, line.text, lineX, y + row * layout.height, line.color)
        end
        columnX = columnX + column.width + 16
    end
end
local function show(style, title, body, response)
    if sampIsDialogActive() then chat('Закрой текущее окно и повтори /old09.'); return end
    previousDialog = previousDialog == 29224 and 29209 or previousDialog + 1
    dialog = previousDialog
    dialogResponse = response
    sampShowDialog(dialog, toGame(title), toGame(body), toGame('Выбрать'), toGame('Закрыть'), style)
end

local function editMember(text)
    local remove = text:match('^%s*%-%s*(%S+)%s*$')
    if remove and validNick(remove) then
        local index = findMember(remove)
        if not index then return chat('Этого ника нет в списке.') end
        table.remove(settings.members, index)
    else
        local nick, faction = text:match('^([^|]+)|([^|]*)$')
        nick, faction = trim(nick or text), clean(faction or '')
        if not validNick(nick) then return chat('Формат: Nick_Name | фракция. Удаление: - Nick_Name.') end
        setMember(nick, faction, false)
    end
    applyChange()
end

local function familyHeading(value)
    local label = russianLower(clean(value))
    return label:find('семь', 1, true) or label:find('семей', 1, true)
        or label:find('family', 1, true) or label:find('old 09', 1, true)
        or label:find('fmembers', 1, true)
end

local nicknameHeaders = {
    ['ник']=true, ['никнейм']=true, ['игрок']=true, ['имя']=true, ['имя игрока']=true,
    ['псевдоним']=true, ['ник игрока']=true, ['никнейм игрока']=true, ['nickname']=true, ['player']=true
}
local factionHeaders = { ['фракция']=true, ['организация']=true, faction=true, organization=true }

local function rosterRows(body, allowUnlabeled)
    local members, nickColumn, factionColumn = {}, nil, nil
    for line in (body .. '\n'):gmatch('(.-)\n') do
        local cells = {}
        for cell in (line .. '\t'):gmatch('(.-)\t') do cells[#cells + 1] = clean(cell) end
        local headerNick, headerFaction
        if #cells > 1 then
            for index, cell in ipairs(cells) do
                local label = russianLower(cell)
                if nicknameHeaders[label] then headerNick = index end
                if factionHeaders[label] then headerFaction = index end
            end
        end
        if headerNick then
            nickColumn, factionColumn = headerNick, headerFaction
        else
            local nick, faction
            if nickColumn then
                local cell = cells[nickColumn] or ''
                nick = cell:gsub('%s*[%[(]%d+[%])]$', '')
                faction = cells[factionColumn or 0] or ''
            end
            if (not nick or not validNick(nick)) and allowUnlabeled then
                -- RP names contain an underscore, unlike status labels, dates and numeric IDs.
                nick = clean(line):match('%f[%w_]([A-Za-z][A-Za-z0-9]*_[A-Za-z][A-Za-z0-9_]*)%f[^%w_]')
                faction = ''
            end
            if nick and validNick(nick) then
                members[#members + 1] = { nick = nick, faction = faction }
            end
        end
    end
    return members
end

local function commitRoster(members, source)
    familyOnline=nil; suite.ids=nil; suite.expected=nil; suite.loaded=nil
    local seen, total = {}, 0
    for _, member in ipairs(members) do
        local key = member.nick:lower()
        if not seen[key] then total = total + 1; seen[key] = true end
        setMember(member.nick, member.faction, true)
    end
    nextSample = 0
    local saved = saveSettings()
    local message = 'Состав семьи обновлён. Ников из /fmembers: ' .. total .. '.'
    if not saved then message = message .. ' Сохранить до следующего запуска не удалось.' end
    chat(message)
end

suite.status='Ожидаем /fmembers'
function suite.total()
 return suite.expected or #online
end
function suite.label()
 if not suite.expected then return #online..' по списку' end
 local n=suite.loaded or 0
 return suite.expected..' онлайн'..(n~=suite.expected and (' | загружено '..n..'/'..suite.expected) or '')
end
local function syncRoster(now)
 if not hasEvents or (not settings.auto_sync and not suite.force) or placement or suite.moving or rosterRequest
 or now<nextAutoSync or isPauseMenuActive() or sampIsDialogActive() or sampIsChatInputActive() or sampIsScoreboardOpen() then return end
 rosterDialog=nil
 nextAutoSync=now+autoInterval
 rosterRequest={auto=true,deadline=now+10000,members={},pages=0,explicit=suite.force}
 suite.force=nil
 suite.status='Запрос /fmembers...'
 sendingRoster=true
 sampSendChat('/fmembers')
 sendingRoster=nil
end

local function progress(req)
 local n=0
 for _ in pairs(req.members) do n=n+1 end
 return n
end
local function publish(req,done)
 local n=progress(req)
 local full=req.expected~=nil and n==req.expected
 local changed=false
 if full then familyOnline={};suite.ids={} end
 for k,m in pairs(req.members) do
  if familyOnline then familyOnline[k]=true end
  if suite.ids then suite.ids[k]=m.id end
  if not findMember(m.nick) then setMember(m.nick,'',true);changed=true end
 end
 if changed and not saveSettings() then chat('Не удалось сохранить список.') end
 nextSample=0
 suite.status=('%s   %d/%s   стр. %d   %s'):format(full and 'Загружено' or 'Неполный список',n,tostring(req.expected or '?'),req.pages,os.date('%H:%M:%S'))

 if req.explicit and done then chat(suite.status) end
 return full
end
local function readPage(req,id,style,title,body,now)
 local total=tonumber(title:match('в сети%s*:%s*(%d+)'))
 if not total or not title:find('состав семьи',1,true) or total>1000 then return end
 if total>0 and (style~=5 or not russianLower(body):find('псевдоним',1,true)) then return end
 if req.id and req.id~=id then return end
 req.id=id
 req.members=req.members or {}
 req.pages=(req.pages or 0)+1
 req.expected=total
 suite.expected=total
 layout=nil
 local before=progress(req)
 local nextLabel,rawIndex,visibleIndex=nil,-1,-1
 local raw,shown=-1,-1
 for line in (body..'\n'):gmatch('(.-)\n') do
  local label=clean(line:match('^[^\t]*') or '')
  if label~='' then
   if russianLower(label):find('следующая страница',1,true) then
    nextLabel,rawIndex,visibleIndex=label,raw,shown
   end
   local nick,pid=label:match('^([^%s]+)%s*%[(%d+)%]$')
   if nick and validNick(nick) and tonumber(pid)<1000 then
    req.members[nick:lower()]={nick=nick,faction='',id=tonumber(pid)}
   end
   shown=shown+1
  end
  raw=raw+1
 end
 local count=progress(req)
 suite.loaded=count
 suite.ids={}
 familyOnline={}
 for k,m in pairs(req.members) do
  familyOnline[k]=true
  suite.ids[k]=m.id
  if not findMember(m.nick) then setMember(m.nick,'',true);req.changed=true end
 end
 if req.changed then saveSettings();req.changed=nil end
 nextSample=0
 if suite.invalidate then suite.invalidate() end
 if total>0 and count==0 then suite.status='Не удалось разобрать /fmembers';return end
 if not req.auto then
  publish(req,false)
  rosterRequest=nil
  rosterDialog={id=id,title=title,req=req}
  if req.pages==1 and count<total then chat(('Считано %d из %d. Листайте дальше или закройте окно для автообновления.'):format(count,total)) end
  return true
 end
 req.deadline=now+10000
 local more=nextLabel and count<total and req.pages<30
 if more and count==before and not req.retryRow and visibleIndex~=rawIndex then
  req.retryRow=true
  req.reply={id=id,button=1,row=visibleIndex,text=toGame(nextLabel),at=now+350}

  return true
 end
 if count>before then req.retryRow=nil end
 if more and count==before then
  if req.fallback then more=false else req.fallback=true end
 end
 if more and req.fallback then
  req.real={at=now+300,id=id}
  suite.status=('Загрузка   %d/%d   стр. %d'):format(count,total,req.pages)
  return 'visible'
 end
 local index=req.fallback and visibleIndex or rawIndex
 req.reply={id=id,button=more and 1 or 0,row=more and index or -1,text=more and toGame(nextLabel) or '',at=now+350}
 req.done=not more
 suite.status=('Загрузка   %d/%d   стр. %d'):format(count,total,req.pages)

 return true
end
local function finishImport(now)
 local req=rosterRequest
 if not req then return end
 if now>=req.deadline then
  rosterRequest=nil
  if req.pages and req.pages>0 then publish(req,true)
  elseif req.lines and #req.lines>0 then
   local m=rosterRows(table.concat(req.lines,'\n'),true)
   if #m>0 then commitRoster(m,'chat') end
  else
   suite.status='Нет ответа /fmembers'
   if req.explicit then chat(suite.status) end
  end
  return
 end
 if req.real and now>=req.real.at then
  local r=req.real
  req.real=nil
  if not sampIsDialogActive() or sampGetCurrentDialogId()~=r.id or sampGetCurrentDialogType()~=5
    or not russianLower(clean(fromGame(sampGetDialogCaption()))):find('состав семьи',1,true) then
   rosterRequest=nil;publish(req,true);return
  end
  for j=0,sampGetListboxItemsCount()-1 do
   if russianLower(clean(fromGame(sampGetListboxItemText(j)))):find('следующая страница',1,true) then
    sampSetCurrentDialogListItem(j)
    if sampGetCurrentDialogListItem()==j then sampCloseCurrentDialogWithButton(1);return end
   end
  end
  rosterRequest=nil;publish(req,true);return
 end
 if req.auto and req.reply and now>=req.reply.at then
  local r=req.reply
  req.reply=nil
  if sampIsDialogActive() then
   rosterRequest=nil;publish(req,true);return
  end
  if req.done then rosterRequest=nil;publish(req,true) end
  sampSendDialogResponse(r.id,r.button,r.row,r.text)
 end
end

if hasEvents then
    function events.onSendCommand(command)
        if sendingRoster then return end
        if not connected then refresh(); if not connected then return end end
        local now = getGameTimer()
        if trim(command):lower() == '/fmembers' then
            rosterDialog = nil
            rosterRequest = { deadline = now + 9000, updated = now, lines = {} }
        elseif not rosterRequest or not rosterRequest.auto then
            rosterRequest, rosterDialog = nil, nil
        end
    end

    function events.onShowDialog(id, style, caption, _left, _right, text)
        local request = rosterRequest
        if not connected or not request or getGameTimer() >= request.deadline then return end
        if style ~= 0 and style ~= 2 and style ~= 4 and style ~= 5 then return end
        local body = fromGame(text)
        local title = russianLower(clean(fromGame(caption)))
        local result=readPage(request,id,style,title,body,getGameTimer())
        if result=='visible' then return end
        if result then
            if request.auto then return false end
            return
        end
        if request.auto then return end
        local family = familyHeading(title) or familyHeading(body:match('^[^\n]*') or '')
        if request.paging and not family and (request.dialogId ~= id or request.title ~= title) then return end
        local members = rosterRows(body, not not family)
        if #members > 0 then
            rosterRequest = nil
            rosterDialog = { id = id, title = title }
            commitRoster(members, 'dialog')
        end
    end

    function events.onSendDialogResponse(id, button)
        if not connected or not rosterDialog or rosterDialog.id ~= id then return end
        local activeRoster = rosterDialog
        rosterDialog = nil
        if activeRoster.req then
            local req=activeRoster.req
            if button==1 then
                req.deadline=getGameTimer()+5000
                rosterRequest=req
            elseif progress(req)~=req.expected and settings.auto_sync then nextAutoSync=getGameTimer()+2500 end
            return
        end
        if button ~= 1 then return end
        local now = getGameTimer()
        rosterRequest = {
            deadline = now + 5000, updated = now, lines = {},
            dialogId = id, title = activeRoster.title, paging = true
        }
    end
    function events.onServerMessage(_, text)
        if suite.familyAccess then suite.familyAccess.observe(clean(fromGame(text or '')),getGameTimer()) end
        local request = rosterRequest
        local now = getGameTimer()
        if not connected or not request or request.auto or now >= request.deadline then return end
        local body = fromGame(text)
        if #request.lines == 0 then
            local heading = russianLower(clean(body:match('^[^\n]*') or ''))
            if not familyHeading(heading) or not (heading:find('состав', 1, true)
                or heading:find('список', 1, true) or heading:find('участники', 1, true)
                or heading:find('члены', 1, true) or heading:find('members', 1, true)
                or heading:find('онлайн', 1, true)) then return end
        elseif not clean(body):match('^[#%d%s%[%]%.%-%)]*[A-Za-z][A-Za-z0-9]*_[A-Za-z]')
            and #rosterRows(body, false) == 0 and not body:find('\t', 1, true) then
            return
        end
        request.lines[#request.lines + 1] = body
        request.updated = now
    end
end

local function openFactionMenu()
    local groups = groupOnlineFactions()
    local present = {}
    for _, group in ipairs(groups) do present[group.key] = true end
    for key, name in pairs(settings.collapsed_factions) do
        if not present[key] then
            groups[#groups + 1] = { key = key, name = name, players = {} }
        end
    end
    table.sort(groups, factionOrder)

    if #groups == 0 then return chat('Сейчас на панели нет фракций.') end
    local rows = {}
    for index, group in ipairs(groups) do
        local state = settings.collapsed_factions[group.key] and '[+] ' or '[-] '
        rows[index] = string.format('%s%s (%d)', state, group.name, #group.players)
    end
    show(2, 'OLD 09 | Свернуть или развернуть', table.concat(rows, '\n'), function(index)
        local group = groups[index + 1]
        if not group then return end
        if settings.collapsed_factions[group.key] then
            settings.collapsed_factions[group.key] = nil
        else
            settings.collapsed_factions[group.key] = group.name
        end
        applyChange()
        openFactionMenu()
    end)
end

local function openMenu()
    local labels, actions = {}, {}
    local function add(label, action)
        labels[#labels + 1], actions[#actions + 1] = label, action
    end
    add('Панель: ' .. (settings.visible and 'включена' or 'скрыта'), function()
        settings.visible = not settings.visible; applyChange()
    end)
    add('Шрифт: ' .. fonts[settings.font], function()
        show(2, 'OLD 09 | Шрифт', table.concat(fonts, '\n'), function(index)
            if fonts[index + 1] then settings.font = index + 1; applyChange() end
        end)
    end)
    add('Размер: ' .. settings.size, function()
        show(1, 'OLD 09 | Размер', 'Введите размер шрифта от 8 до 32.', function(_, value)
            local size = tonumber(value)
            if not size or size % 1 ~= 0 or size < 8 or size > 32 then return chat('Введи целое число от 8 до 32.') end
            settings.size = size; applyChange()
        end)
    end)
    add('Переместить список мышью', startPlacement)

    add('Посмотреть онлайн и цвета', function()
        local rows = { suite.label() }
        for i = 1, math.min(28, #online) do
            local player = online[i]
            rows[#rows + 1] = fromGame(player.text) .. (player.rgb and '  #' .. player.rgb or '')
        end
        if #online > 28 then rows[#rows + 1] = 'Ещё в сети: ' .. (#online - 28) end
        show(0, 'OLD 09 | Онлайн', table.concat(rows, '\n'), function() end)
    end)
    add('Добавить свой цвет фракции', function()
        show(1, 'OLD 09 | Цвет', '11 цветов уже встроены. Добавить свой: #RRGGBB | фракция\nУбрать своё соответствие: #RRGGBB', function(_, value)
            local color, faction = value:match('^([^|]+)|([^|]+)$')
            local rgb = rgbKey(color or value)
            if not rgb then return chat('Формат: #RRGGBB | фракция.') end
            settings.factions_by_color[rgb] = faction and clean(faction) or nil
            applyChange()
        end)
    end)
    add('Автообновление /fmembers: ' .. (settings.auto_sync and 'включено' or 'выключено'), function()
        settings.auto_sync = not settings.auto_sync
        nextAutoSync = 0
        applyChange()
    end)
    add('Свернуть или развернуть фракции', openFactionMenu)
    add('Импорт состава через /fmembers', function()
        if hasEvents then chat('Введи /fmembers. Скрипт сохранит ники из ответа сервера автоматически.')
        else chat('Импорт недоступен. Проверь lib.samp.events в MoonLoader.') end
    end)
    show(2, 'OLD 09 FAMILY | #IMSUB', table.concat(labels, '\n'), function(index)
        if actions[index + 1] then actions[index + 1]() end
    end)
end

-- OLD 09 / suite 3.5
local function installSuite()
local ui, ffi = require 'mimgui', require 'ffi'
local V, C = ui.ImVec2, ui.ImVec4
local mint = C(.75,.52,.99,1)
local names={'Обзор','Семья','Фракции','Оружейная','Капт','Спавн','Экран','Мир'}
local arms={'Сейф семьи','Сейф ДНК','Склад','Докрафт'}
local weapons={'Deagle','AK-47','M4','Shotgun','Rifle'}
local wid={24,30,31,25,33}
local spawn={'Спавн','Дом','Дом на колёсах','Яхта','Семейный дом','Последнее место'}
local factions={'Grove','Ballas','Vagos','Aztecas','Rifa','LCN','Yakuza','Russian Mafia','Mongols MC','Warlocks MC','Pagans MC'}
local cfg={previewId=120,hitSound=false,killSound=false,painSound=false,hitVolume=80,killVolume=80,painVolume=80,bagHud=false,safeHud=false,carHud=false,armKeys=false,migrated3=false,red=192,green=132,blue=252,hud=true,ammo=true,stats=true,checker=false,damage=true,lines=false,onlyFight=true,
 x=2,y=55,size=10,range=80,width=2,profile=1,
 spawn=1,autoSpawn=false,hotkeys=false,delay=1500,interval=3,low=false,
 hour=12,minute=0,weather=1,alert=true,sound=false,compact=false,afterDeath=false,
 leader='',mode=1}
local limits={red={0,255},green={0,255},blue={0,255},x={0,100},y={0,100},size={8,18},range={10,200},width={1,5},
 profile={1,4},spawn={1,6},delay={1000,10000},interval={2,12},
 hour={0,23},minute={0,59},weather={0,22},mode={1,3}}
limits.previewId={1,311};limits.hitVolume={0,100};limits.painVolume={0,100};limits.killVolume={0,100}
cfg.shortcut=false;cfg.orgId=0;cfg.rankFilter=0;cfg.levelFilter=0;cfg.toRank=6
limits.orgId={0,50};limits.rankFilter={0,15};limits.levelFilter={0,100};limits.toRank={1,15}
for p=1,4 do
 cfg['cmd'..p]=({'/fsafe','/safe','/getgun',''})[p]
 for i,n in ipairs({40,0,70,0,10}) do
  local k='a'..p..i
  cfg[k]=({{40,0,70,0,10},{40,0,0,0,0},{2,0,3,0,1},{15,0,0,0,0}})[p][i]
  limits[k]={0,500}
 end
end
for i=1,10 do
 cfg['alias'..i]=({'fam','safe','time','help'})[i] or ''
 cfg['bind'..i]=({'/fmembers','/fsafe','/time','/help'})[i] or ''
end
local page, buffers, dirty = 1,{},nil
local round,latest,flash,notice = {},nil,0,''
local fps,frames,stamp,font2,fs,nextHud,rows = 0,0,0,nil,nil,0,{}
function suite.invalidate() nextHud=0 end
local nextAction,worldClock,worldWeather,clockBackup,serverWeather = 0,false,false,nil,nil
local filter,selected,minimum,maximum,onlyOnline='',nil,0,1000,true
local stream,active,dialogSeen,armUntil,lastNotice
local function reset()
 round={kills=0,deaths=0,given=0,taken=0,hits=0,streak=0,best=0}
end
reset()
local function alert(s)
 notice,flash=s,getGameTimer()+3500
 if cfg.sound and stream then setAudioStreamState(stream,0);setAudioStreamState(stream,1) end
end
local function changed()
 suite.rgb=cfg.red*65536+cfg.green*256+cfg.blue
 mint=C(cfg.red/255,cfg.green/255,cfg.blue/255,1)
 dirty=getGameTimer()+650
 nextHud=0
end
local function save()
 dirty=nil
 settings.suite=cfg
 if not saveSettings() then chat('Не удалось записать настройки. Изменения действуют до выхода.') end
end
local function restore()
 local old=readJson(configPath) or readJson(configPath..'.bak')
 local t=old and old.suite
 if type(t)=='table' then
  for k,v in pairs(cfg) do
   local x=t[k]
   if type(x)==type(v) then
    if limits[k] then cfg[k]=bounded(x,v,unpack(limits[k]))
    elseif type(x)=='boolean' or (#x<=192 and not x:find('%c')) then cfg[k]=x end
   end
  end
 end
 settings.suite=cfg
end
local here
local locations={
 [1]='Карьер',[3]='Заброшенный аэропорт',[4]='Угольная шахта',
 [5]='Центральная стройка ЛВ',[6]='Пилигрим Центр',[7]='Стройка Рокшор-Ист'
}
local function syncNow()
 if not hasEvents or not here() then return chat('Нужны вход на Saint-Louis и samp.events.') end
 if rosterRequest then return chat('Уже идёт запрос /fmembers.') end
 suite.force=true;nextAutoSync=0;suite.status='Запрос поставлен в очередь'
end
local function panel()
 cfg.hud=not cfg.hud;changed()
 chat(cfg.hud and 'Панель включена. /o9move — переместить.' or 'Панель скрыта. /o9panel — вернуть.')
end
local function moveEnd(cancel)
 local m=suite.moving
 if not m then return end
 if cancel then cfg.x,cfg.y,cfg.hud=m.x,m.y,m.hud end
 suite.moving=nil;showCursor(false);changed()
end
local function moveBegin()
 if not here() or placement then return end
 if suite.moving then return moveEnd(true) end
 suite.moving={x=cfg.x,y=cfg.y,hud=cfg.hud}
 cfg.hud=true;showCursor(true)
 chat('Ведите панель мышью. ЛКМ — поставить, Esc — отменить.')
end
local function tint(f)
 return C(.045+cfg.red*f/255,.04+cfg.green*f/255,.075+cfg.blue*f/255,1)
end
local function summary()
 return ('K/D  %d / %d    Серия  %d    Лучшая  %d'):format(round.kills,round.deaths,round.streak,round.best)
end
here=function()
 local ip,port=sampGetCurrentServerAddress()
 return ip==serverHost and tonumber(port)==serverPort and sampIsLocalPlayerSpawned()
end
local function expand(s,arg)
 local p=selected and suite.players[selected]
 if s:find('{id}',1,true) or s:find('{nick}',1,true) then
  if not p or p.nick~=suite.chosen or not sampIsPlayerConnected(selected) or sampGetPlayerNickname(selected)~=p.nick then
   return nil,'Сначала выберите игрока в разделе «Семья».'
  end
 end
 local map={id=selected,nick=p and p.nick,arg=arg or '',online=suite.total(),kills=round.kills,
  deaths=round.deaths}
 if suite.me>=0 then
  map.myId=suite.me;map.myName=sampGetPlayerNickname(suite.me)
  map.myPing=sampGetPlayerPing(suite.me);map.myLevel=sampGetPlayerScore(suite.me)
 end
 if s:find('{tar',1,true) and here() then
  local ok,ped=getCharPlayerIsTargeting(PLAYER_HANDLE)
  if ok and doesCharExist(ped) then
   local found,id=sampGetPlayerIdByCharHandle(ped)
   if found then map.tarId=id;map.tarName=sampGetPlayerNickname(id) end
  end
  if not map.tarId then return nil,'Нет игрока под прицелом.' end
 end
 map.date=os.date('%d.%m.%Y');map.time=os.date('%H:%M:%S')
 s=trim((s:gsub('{(%w+)}',function(k) return map[k] and tostring(map[k]) end)))
 if s=='' or s:find('[%c{}]') or #toGame(s)>128 then return nil,'Проверьте шаблон и длину (до 128 байт).' end
 return s
end
local function queue(fn)
 suite.open=false
 suite.pending={at=getGameTimer()+160,run=fn}
end
local function draft(s,arg,arm,target,expected)
 local value,err=expand(s,arg)
 if not value then return chat(err) end
 if not here() then return chat('Доступно после спавна на Saint-Louis.') end
 if getGameTimer()<nextAction or suite.pending then return chat('Подождите перед повтором.') end
 nextAction=getGameTimer()+cfg.delay
 queue(function()
  if not here() or sampIsChatInputActive() or sampIsDialogActive() or isPauseMenuActive() then return end
  if (s:find('{id}',1,true) or s:find('{nick}',1,true) or s:find('{tar',1,true)) and value~=expand(s,arg) then return chat('Данные изменились, повторите действие.') end
  if target then
   if not sampIsPlayerConnected(target) or sampGetPlayerNickname(target)~=expected then return chat('Игрок сменился. Проверьте ID.') end
   chat('Проверьте получателя: '..expected..' ['..target..']')
  end
  if arm then armUntil=getGameTimer()+45000 end
  sampSetChatInputEnabled(true)
  sampSetChatInputText(toGame(value))
 end)
end
local function bind(args)
 local key,rest=trim(fromGame(args or '')):match('^(%S+)%s*(.*)$')
 for i=1,10 do
  if key and key:lower()==cfg['alias'..i]:lower() then return draft(cfg['bind'..i],rest) end
 end
 chat('Формат /o9 имя аргумент. Список в /old09 > Капт.')
end
local function ammo(i) return math.max(0,getAmmoInCharWeapon(PLAYER_PED,wid[i])) end
local function need(i) return math.max(0,cfg['a'..cfg.profile..i]-ammo(i)) end
local function nextWeapon()
 for i=1,5 do if need(i)>0 then return i end end
end
local function revert()
 if worldClock and clockBackup then setTimeOfDay(unpack(clockBackup)) end
 if worldWeather then
  if serverWeather then forceWeatherNow(serverWeather) end
  releaseWeather()
 end
 worldClock,worldWeather=false,false
end
if hasEvents then
 function events.onSetPlayerTime(h,m) if worldClock then clockBackup={h,m} end end
 function events.onSetWorldTime(h) if worldClock then clockBackup={h,0} end end
 function events.onSetWeather(w) serverWeather=w end
 local function hit(id,n,give)
  if not connected or n<=0 or n>10000 then return end
  local key=give and 'given' or 'taken'
  round[key]=round[key]+n
  if give then round.hits=round.hits+1 end
  suite.fx(give and 'hit' or 'pain')
  latest={at=getGameTimer(),text=('%s %.1f   ID %d'):format(give and 'Нанесено' or 'Получено',n,id)}
  nextHud=0
 end
 function events.onSendGiveDamage(id,n) hit(id,n,true) end
 function events.onSendTakeDamage(id,n) hit(id,n,false) end
 function events.onPlayerDeathNotification(k,v)
  if not connected or suite.me<0 then return end
  if v==suite.me then
   round.deaths=round.deaths+1;round.streak=0
  elseif k==suite.me then
   suite.fx('kill')
   round.kills=round.kills+1;round.streak=round.streak+1
   round.best=math.max(round.best,round.streak)
  end
 end
 function events.onSendSpawn()
  if cfg.afterDeath then lastNotice=true end
 end
end


local function groupText()
 local counts={0,0,0}
 for i,f in ipairs(factions) do
  local j=i<=5 and 1 or i<=8 and 2 or 3
  counts[j]=counts[j]+(suite.count[f] or 0)
 end
 return ('Гетто %d   Мафии %d   МС %d'):format(unpack(counts))
end
local function drawLines(sw,sh)
 if not cfg.lines or cfg.low or (cfg.onlyFight and not suite.inWar()) then return end
 local x,y,z=getActiveCameraCoordinates()
 for _,p in ipairs(online) do
  if p.id~=suite.me and sampIsPlayerConnected(p.id) and sampGetPlayerNickname(p.id)==p.nick then
   local ok,ped=sampGetCharHandleBySampPlayerId(p.id)
   if ok and doesCharExist(ped) and isCharOnScreen(ped) then
    local a,b,c=getCharCoordinates(ped)
    if (a-x)^2+(b-y)^2+(c-z)^2<=cfg.range^2 and isLineOfSightClear(x,y,z,a,b,c,true,true,false,true,false) then
     local valid,u,v=convert3DCoordsToScreenEx(a,b,c,true,true)
     if valid then renderDrawLine(sw/2,sh,u,v,cfg.width,0x98000000+suite.rgb) end
    end
   end
  end
 end
end
local function overlay(now)
 if isPauseMenuActive() or sampIsScoreboardOpen() or suite.open or placement then return end
 local sw,sh=getScreenResolution()
 suite.zoneDraw(now)
 drawLines(sw,sh)
 if not cfg.hud then return end
 if fs~=cfg.size then
  if font2 and font2~=0 then renderReleaseFont(font2) end
  fs=cfg.size;font2=renderCreateFont('Segoe UI',fs,5)
 end
 if not font2 or font2==0 then return end
 if now>=nextHud then
  nextHud=now+(cfg.low and 550 or 160)
  rows={}
  local function line(s,col) rows[#rows+1]={toGame(s),col or 0xFFE6EFF5} end
  line(('OLD 09    /    %s    %d FPS'):format(suite.label(),fps),0xFF000000+suite.rgb)
  if not cfg.compact then
   line(('HP %d    Броня %d    Пинг %d'):format(getCharHealth(PLAYER_PED),getCharArmour(PLAYER_PED),suite.me>=0 and sampGetPlayerPing(suite.me) or 0))
  end
  if cfg.ammo then line(('DE %d   AK %d   M4 %d   SG %d   RF %d'):format(ammo(1),ammo(2),ammo(3),ammo(4),ammo(5))) end
  if cfg.checker then line(groupText()) end
  suite.moreRows(line,now)
  if cfg.stats then line(('K/D %d/%d    Урон %.0f / %.0f'):format(round.kills,round.deaths,round.given,round.taken)) end
  if cfg.damage and latest and now-latest.at<1800 then line(latest.text,0xFFFFCD7D) end
  if cfg.alert and now<flash then line(notice,0xFF000000+suite.rgb) end
 end
 local w,h=0,renderGetFontDrawHeight(font2)+3
 for _,r in ipairs(rows) do w=math.max(w,renderGetFontDrawTextLength(font2,r[1])) end
 w=w+24
 local height=h*#rows+13
 if suite.moving then
  local mx,my=getCursorPos()
  cfg.x=bounded(100*(mx-w/2)/math.max(1,sw-w),0,0,100)
  cfg.y=bounded(100*(my-height/2)/math.max(1,sh-height),0,0,100)
  if not isKeyDown(1) then suite.moving.ready=true
  elseif suite.moving.ready then moveEnd(false) end
 end
 local x,y=math.max(0,(sw-w)*cfg.x/100),math.max(0,(sh-height)*cfg.y/100)
 renderDrawBox(x,y,w,height,0xCC0C161E)
 renderDrawBox(x,y,3,height,0xFF000000+suite.rgb)
 for i,r in ipairs(rows) do renderFontDrawText(font2,r[1],x+12,y+6+(i-1)*h,r[2]) end
end
local function text(s) ui.TextUnformatted(tostring(s)) end
local function note(s) ui.TextWrapped('%s',s) end
local function title(s) ui.Spacing();ui.TextColored(mint,'%s',s);ui.Separator();ui.Spacing() end
local function button(label,w) return ui.Button(label,V(w or 0,27)) end
local function check(k,label)
 local v=ui.new.bool(cfg[k])
 if ui.Checkbox(label,v) then cfg[k]=v[0];changed() end
end
local function slider(k,label)
 local v=ui.new.int(cfg[k])
 ui.PushItemWidth(210)
 if ui.SliderInt(label,v,unpack(limits[k])) then cfg[k]=v[0];changed() end
 ui.PopItemWidth()
end
local function input(k,label,w)
 if not buffers[k] then
  buffers[k]=ui.new.char[193]()
  ffi.copy(buffers[k],cfg[k] or '')
 end
 ui.PushItemWidth(w or 280)
 if ui.InputText(label..'##'..k,buffers[k],193) then
  local value=ffi.string(buffers[k])
  if k=='filter' then filter=value else cfg[k]=value;changed() end
 end
 ui.PopItemWidth()
end
local function choice(k,list)
 for i,s in ipairs(list) do
  if i>1 then ui.SameLine() end
  if button((cfg[k]==i and '> ' or '')..s..'##'..k..i) then cfg[k]=i;changed() end
 end
end
local function toggleHud()
 settings.visible=not settings.visible;changed()
end
local views={}
views[1]=function()
 title(connected and 'SAINT-LOUIS   /   В ИГРЕ' or 'Ожидание спавна на Saint-Louis')
 text(('Семья   %s      В базе   %d      FPS   %d'):format(suite.label(),#settings.members,fps))
 text(suite.status)
 text(groupText())
 if not hasEvents then note('Нет lib.samp.events. Статистика и импорт недоступны.') end
 title('Сессия')
 text(summary())
 text(('Попадания  %d     Нанесено  %.1f     Получено  %.1f'):format(round.hits,round.given,round.taken))
 if button('Комплект',115) then page=4 end
 ui.SameLine()
 if button('Состав',115) then page=2 end
 title('Быстрый доступ')
 if button('Настройки прежнего HUD') then queue(openMenu) end
 ui.SameLine()
 if button(settings.visible and 'Скрыть семью' or 'Показать семью') then toggleHud() end
 check('hotkeys','Включить горячие клавиши')
end
views[2]=function()
 if button('Список и оформление') then queue(openMenu) end
 ui.SameLine()
 if button('Обновить все страницы') then syncNow() end
 ui.SameLine()
 if button('Сдвинуть список') then queue(startPlacement) end
 note(suite.status..'    /    '..suite.label())
 local auto=ui.new.bool(settings.auto_sync)
 if ui.Checkbox('Автообновление раз в минуту',auto) then settings.auto_sync=auto[0];changed();nextAutoSync=0 end
 input('filter','Поиск',196)
 ui.SameLine()
 if button(onlyOnline and 'Только онлайн' or 'Весь состав') then onlyOnline=not onlyOnline end
 ui.PushItemWidth(135)
 local lo,hi=ui.new.int(minimum),ui.new.int(maximum)
 if ui.SliderInt('От ур.',lo,0,100) then minimum=lo[0] end
 ui.SameLine()
 if ui.SliderInt('До ур.',hi,0,1000) then maximum=hi[0] end
 ui.PopItemWidth()
 input('leader','Команда с {id}',245)
 ui.SameLine()
 if button('В чат') then draft(cfg.leader) end
 title('Выбран   /   '..(selected and suite.players[selected] and suite.players[selected].nick or 'никто'))
 local seen={}
 for _,p in ipairs(online) do seen[p.nick:lower()]=true end
 local function matches(s) return russianLower(s):find(russianLower(filter),1,true) end
 ui.BeginChild('roster',V(0,0),false)
 for _,p in ipairs(online) do
  if matches(p.label..' '..p.faction) then
   local available=sampIsPlayerConnected(p.id) and sampGetPlayerNickname(p.id)==p.nick
   local lvl=available and sampGetPlayerScore(p.id) or 0
   if lvl>=minimum and lvl<=maximum and ui.Selectable(p.label..'    '..p.faction..'    ур. '..lvl,selected==p.id) then
    if available then selected=p.id;suite.chosen=p.nick end
   end
  end
 end
 if not onlyOnline and minimum==0 and maximum==1000 then
  for _,p in ipairs(settings.members) do
   if not seen[p.nick:lower()] and matches(p.nick..' '..p.faction) then text('—   '..p.nick..'    '..p.faction) end
  end
 end
 ui.EndChild()
end
views[3]=function()
 check('checker','Сводка на экране')
 note('Оценка по цветам ников в списке игроков. Невидимый или изменённый цвет может повлиять на результат.')
 for i,f in ipairs(factions) do
  if i==1 or i==6 or i==9 then title(i==1 and 'Банды' or i==6 and 'Мафии' or 'Байкеры') end
  text(('   %3d      %s'):format(suite.count[f] or 0,f))
 end
end
views[4]=function()
 choice('profile',arms)
 local p=cfg.profile
 if p==4 then
  title('Докрафт Deagle')
  slider('a41','Цель, патронов')
  if connected then text(('Сейчас %d     Не хватает %d'):format(ammo(1),need(1))) end
  if button('Подготовить /sellgun') then suite.craft() end
  note('Команда рассчитана на свой ID. Проверьте сумму и количество, затем подтвердите через Enter.')
  return
 end
 input('cmd'..p,'Команда',198)
 ui.SameLine()
 if button('Открыть') then suite.openArm(p) end
 check('armKeys','F10 — ДНК, F11 — склад, F12 — семейный сейф')
 title('Комплект    /    цель, в наличии и дефицит')
 for i,w in ipairs(weapons) do
  slider('a'..p..i,w)
  ui.SameLine(325)
  text(connected and ('%d   /   +%d'):format(ammo(i),need(i)) or '—')
 end
 if button('Подсказать на 45 сек.') then armUntil=getGameTimer()+45000;suite.open=false end
 check('afterDeath','Напомнить о комплекте после спавна')
 note('Заполните команду своего сейфа. В знакомом окне помощник выделит оружие и подставит недостающие патроны по названию. Проверяйте выбор и нажимайте Enter сами.')
end
local captureTab=false
views[5]=function()
 if button(captureTab and 'Мои бинды' or '> Мои бинды',145) then captureTab=false end
 ui.SameLine()
 if button(captureTab and '> Капт' or 'Капт',145) then captureTab=true end
 if captureTab then
  note('Кнопка подставляет команду в чат. Enter отправляет её один раз.')
 title('Мафии')
 for i=1,7 do
   local cmd='/mafiawar '..i
   if button(cmd,145) then draft(cmd) end
   ui.SameLine();text(locations[i] or 'Деревня в пустыне *')
   ui.SameLine()
   if button('Авто##mafia'..i,70) then suite.startCapture('mafia',i) end
 end
 note('* ID 2 отсутствовал в списке доступных стрел сервера.')
 title('Банды и байкеры')
 if button(suite.capture.mode=='capture' and 'Остановить авто /capture' or 'Авто /capture') then
  suite.startCapture('capture')
 end
 if suite.capture.mode and button('Остановить автозахват') then suite.stopCapture() end
 slider('mafiaDelay','Интервал мафий, мс')
 slider('captureDelay','Интервал банд и байкеров, мс')
 note('/mcapt 1–7 и /capt повторяют команды до остановки или не более 60 секунд.')
 return
 end
 note('/o9 имя аргумент   •   {arg} {nick} {id} {online} {kills} {deaths} {time}')
 note('{myId} {myName} {myPing} {myLevel} {tarId} {tarName} {date}')
 check('hotkeys','Alt + цифра')
 suite.aliasUI()
 for i=1,10 do
  text('Alt '..(i%10));ui.SameLine()
  input('alias'..i,'',72);ui.SameLine()
  input('bind'..i,'',242);ui.SameLine()
  if button('В чат##'..i,62) then draft(cfg['bind'..i]) end
 end
 note('Укажите уникальные имена. Не сохраняйте пароли и PIN в шаблонах.')
end
views[7]=function()
 check('hud','Панель OLD 09');ui.SameLine();check('compact','Компактно')
 if button('Переместить мышью   /o9move') then queue(moveBegin) end
 ui.SameLine();text('/o9panel — вкл. / выкл.')
 check('ammo','Патроны');ui.SameLine();check('stats','Статистика');ui.SameLine();check('damage','Урон')
 check('alert','Уведомления');ui.SameLine();check('sound','Звук напоминаний')
 slider('x','По горизонтали, %');slider('y','По вертикали, %');slider('size','Шрифт')
 if button('Линии мафий и семьи') then page=14 end
 title('Производительность')
 check('low','Экономия ресурсов — реже обновлять HUD и убрать линии')
 slider('interval','Сверять ID, сек.')
end
views[8]=function()
 title('Локальное время')
 slider('hour','Часы');slider('minute','Минуты')
 if button(worldClock and 'Вернуть время' or 'Зафиксировать время') and connected then
  if worldClock then setTimeOfDay(unpack(clockBackup));worldClock=false
  else clockBackup={getTimeOfDay()};worldClock=true end
 end
 title('Погода')
 slider('weather','Номер')
 if button('Применить погоду') and connected then worldWeather=true;forceWeatherNow(cfg.weather) end
 ui.SameLine()
 if button('Вернуть всё') then revert() end
 note('Только на вашем экране до выхода. Другие моды времени и погоды могут переопределять настройки.')
end
names[9]='Цвет'
views[9]=function()
 local c=ui.new.float[3](cfg.red/255,cfg.green/255,cfg.blue/255)
 ui.PushItemWidth(285)
 if ui.ColorEdit3('Палитра',c) then
  cfg.red,cfg.green,cfg.blue=math.floor(c[0]*255+.5),math.floor(c[1]*255+.5),math.floor(c[2]*255+.5)
  changed()
 end
 ui.PopItemWidth()
 slider('red','R  Красный');slider('green','G  Зелёный');slider('blue','B  Синий')
 title(('OLD 09       #%06X'):format(suite.rgb))
 if button('Фиолетовый по умолчанию') then cfg.red,cfg.green,cfg.blue=192,132,252;changed() end
 note('Цвет меню, заголовков HUD и линий сохраняется автоматически. Цвета фракций остаются игровыми.')
end
local frame=ui.OnFrame(function() return suite.open==true end,function()
 local sw,sh=getScreenResolution()
 local w,h=math.min(740,sw-14),math.min(530,sh-14)
 ui.SetNextWindowSize(V(w,h),ui.Cond.Always)
 ui.SetNextWindowPos(V(sw/2,sh/2),ui.Cond.Always,V(.5,.5))
 local colors={
  WindowBg=C(.048,.043,.075,.986),ChildBg=C(.078,.073,.115,1),
  Button=tint(.21),ButtonHovered=tint(.39),ButtonActive=tint(.45),
  FrameBg=tint(.12),CheckMark=mint,SliderGrab=mint,Header=tint(.30),
  SliderGrabActive=mint,FrameBgHovered=tint(.20),FrameBgActive=tint(.26),HeaderActive=tint(.38),
  HeaderHovered=tint(.34),Text=C(.94,.93,.99,1),Separator=tint(.23)}
 local n=0
 for k,v in pairs(colors) do ui.PushStyleColor(ui.Col[k],v);n=n+1 end
 ui.PushStyleVarFloat(ui.StyleVar.WindowRounding,12)
 ui.PushStyleVarFloat(ui.StyleVar.FrameRounding,5)
 ui.PushStyleVarVec2(ui.StyleVar.WindowPadding,V(15,14))
 if ui.Begin('OLD 09##control',nil,ui.WindowFlags.NoTitleBar+ui.WindowFlags.NoResize+ui.WindowFlags.NoSavedSettings) then
  ui.BeginChild('nav',V(162,0),true)
  ui.SetWindowFontScale(1.45)
  ui.TextColored(mint,'OLD 09')
  ui.SetWindowFontScale(1)
  text('FAMILY    /    3.5')
  ui.Spacing();ui.Separator();ui.Spacing()
  for i,s in ipairs(names) do
   if ui.Selectable(('  %02d    %s'):format(i,s),i==page,0,V(0,18)) then page=i end
  end
  ui.Spacing()
  if button('Закрыть   Esc',126) then suite.open=false end
  ui.SetCursorPosY(math.max(ui.GetCursorPosY()+4,ui.GetWindowHeight()-50))
  ui.SetWindowFontScale(.84)
  ui.TextColored(mint,'by Tag King')
  text('Family Old 09  /  #IMSUB')
  ui.SetWindowFontScale(1)
  ui.EndChild()
  ui.SameLine()
  ui.BeginChild('panel'..page,V(0,0),true)
  title(names[page]..'      /      OLD 09')
  views[page]()
  ui.EndChild()
 end
 ui.End()
 ui.PopStyleVar(3);ui.PopStyleColor(n)
end)
frame.LockPlayer=true
local function toggle()
 if placement then closePlacement() end
 suite.open=not suite.open
end
local function register(key,fn)
 if sampIsChatCommandDefined(key) then return chat('Команда /'..key..' уже занята.') end
 sampRegisterChatCommand(key,fn)
end
-- Evolve uses both native dialogs and selectable model previews.
local models={1257,3634,508,454,3603,11711}
local function isServer()
 local host,port=sampGetCurrentServerAddress()
 return host==serverHost and tonumber(port)==serverPort
end
local sp={info='Ожидаем выбор точки',seen={},cards={},ready=false}
local function spNote(s)
 sp.info=s

end
local function resetSp()
 sp.seen={};sp.cards={};sp.pick=nil;sp.untilAt=nil;sp.list=nil;sp.ready=false
end
local function norm(s)
 return russianLower(clean(fromGame(s or ''))):gsub('ё','е'):gsub('%s+',' '):gsub('^%s*[%[%(%d%.%)%]:%-]+%s*','')
end
local function rowIndex(s)
 if s:find('колес',1,true) and s:find('дом',1,true) then return 3 end
 if s:find('семей',1,true) or s:find('дом семьи',1,true) then return 5 end
 if s:find('последн',1,true) then return 6 end
 if s:find('яхт',1,true) then return 4 end
 if s:find('недвиж',1,true) or s:find('дома',1,true) or s=='дом' or s:find('свой дом',1,true) then return 2 end
 if s:find('спавн',1,true) or s:find('стандарт',1,true) or s:find('обычн',1,true) then return 1 end
end
local function spawnNow(i)
 if not models[i] then return chat('Формат /o9spawn 1–6') end
 if not isServer() then return chat('Выбор доступен на Saint-Louis.') end
 if suite.pending or sp.pick then return chat('Сначала завершите текущую операцию.') end
 queue(function()
  if not isServer() or sampIsDialogActive() or isPauseMenuActive() or sampIsChatInputActive() then return chat('Закройте диалог и повторите выбор.') end
  resetSp()
  sp.pick=i;sp.untilAt=getGameTimer()+8000
  spNote('Запрошено: '..spawn[i])
  if sampIsLocalPlayerSpawned() then sampSendChat('/changespawn') end
 end)
end
-- Launcher menu. The fourth and fifth visible slots use reversed server IDs.
local launcher={{128,1},{32,2},{16,3},{4,5},{8,4}}
function onReceivePacket(id,bs)
 if id~=251 or not suite.openArm or not isServer() or suite.open or sp.done and not sp.pick then return end
 local i=sp.pick or (cfg.autoSpawn and not sampIsLocalPlayerSpawned() and cfg.spawn)
 if not i or (sp.untilAt and getGameTimer()>=sp.untilAt) or not raknetBitStreamGetReadOffset then return end
 if raknetBitStreamGetNumberOfBytesUsed(bs)<6 then return end
 local pos=raknetBitStreamGetReadOffset(bs)
 raknetBitStreamSetReadOffset(bs,0)
 local head=raknetBitStreamReadInt8(bs)%256
 local menu=raknetBitStreamReadInt8(bs)%256
 raknetBitStreamIgnoreBits(bs,24)
 local flags=raknetBitStreamReadInt8(bs)%256
 raknetBitStreamSetReadOffset(bs,pos)
 if head~=251 or menu~=9 then return end
 local opt=launcher[i]
 resetSp();sp.done=true
 if not opt or math.floor(flags/opt[1])%2~=1 then
  spNote('Лаунчер не предложил точку «'..spawn[i]..'». Выберите вручную.');return
 end
 local out=raknetNewBitStream()
 if not out then return end
 local ok,ret=pcall(function()
  for _,v in ipairs({251,9,0,0,0,opt[2],0,0,0}) do raknetBitStreamWriteInt8(out,v) end
  return raknetSendBitStream(out)
 end)
 raknetDeleteBitStream(out)
 if not ok or ret==false then spNote('Не удалось передать выбор. Выберите вручную.');return end
 spNote('В лаунчер отправлен выбор «'..spawn[i]..'».')
 return false
end
local function spawnTick(now)
 if not isServer() then
  if sp.pick or next(sp.cards) then resetSp() end
  sp.done=nil;return
 end
 local alive=sampIsLocalPlayerSpawned()
 if alive and not sp.wasAlive then sp.done=nil end
 sp.wasAlive=alive
 if sp.untilAt and now>=sp.untilAt then
  spNote('Сервер не показал точку '..spawn[sp.pick]..'. Выберите вручную.')
  chat(sp.info);resetSp();return
 end
 local i=sp.pick or (cfg.autoSpawn and not alive and not sp.done and cfg.spawn)
 if not i or suite.open or isPauseMenuActive() or sampIsChatInputActive() then return end
 if sampIsDialogActive() then
  local style=sampGetCurrentDialogType()
  if sampIsDialogClientside() or (style~=2 and style~=4 and style~=5) then return end
  local t=norm(sampGetDialogCaption())
  if not (t:find('спавн',1,true) or t:find('появлен',1,true) or t:find('возрожд',1,true)) then return end
  local id=sampGetCurrentDialogId()
  if not sp.list or sp.list.id~=id then sp.list={id=id,at=now+180};return end
  if now<sp.list.at then return end
  for j=0,sampGetListboxItemsCount()-1 do
   if rowIndex(norm(sampGetListboxItemText(j)))==i then
    sampSetCurrentDialogListItem(j)
    if sampGetCurrentDialogListItem()~=j then return end
    resetSp();sp.done=true
    sampCloseCurrentDialogWithButton(1)
    spNote('Выбор в списке: '..spawn[i]);return
   end
  end
  sp.list.at=now+800;return
 end
 sp.list=nil
 local target=sp.cards[models[i]]
 if not target or now-target.at<(alive and 240 or 1500) or now-target.at>7500 then return end
 local count=0
 for _,v in pairs(sp.cards) do if now-v.at<7500 then count=count+1 end end
 if count<2 and not sp.pick then return end
 if not sampTextdrawIsExists(target.id) or sampTextdrawGetModelRotationZoomVehColor(target.id)~=models[i] then return end
 local buttonId=target.id+1
 if target.selectable and not (sp.seen[buttonId] and sp.seen[buttonId].click) then buttonId=target.id end
 if buttonId<0 or not sampTextdrawIsExists(buttonId) then return end
 if buttonId~=target.id and (not sp.seen[buttonId] or not sp.seen[buttonId].click or now-sp.seen[buttonId].at>8000) then
  if not sp.ready then return end
  if sp.cards[sp.seen[buttonId] and sp.seen[buttonId].model] then return end
 end
 resetSp();sp.done=true
 sampSendClickTextdraw(buttonId)
 spNote('Нажата карточка: '..spawn[i]..' / '..buttonId)
end
if hasEvents then
 function events.onShowTextDraw(id,d)
  if not d or not isServer() or not (sp.pick or (cfg.autoSpawn and not sampIsLocalPlayerSpawned())) then return end
  local obj={id=id,model=d.modelId,click=d.selectable==1 or d.selectable==true,at=getGameTimer()}
  sp.seen[id]=obj
  for _,m in ipairs(models) do
   if d.modelId==m then
    obj.selectable=obj.click;sp.cards[m]=obj
    break
   end
  end
 end
 function events.onToggleSelectTextDraw(enabled)
  sp.ready=enabled==true or enabled==1
  if not sp.ready and next(sp.cards) then resetSp() end
 end
 function events.onTextDrawHide(id)
  sp.seen[id]=nil
  for model,v in pairs(sp.cards) do if v.id==id then sp.cards[model]=nil end end
 end
 function events.onSendClickTextDraw(id)
  if id==65535 or next(sp.cards) then resetSp() end
 end
end
views[6]=function()
 check('autoSpawn','При входе выбирать отмеченную точку')
 title('Точка при входе')
 for i,s in ipairs(spawn) do
  if ui.Selectable(('/%d      %s'):format(i,s),cfg.spawn==i,0,V(0,23)) then cfg.spawn=i;changed() end
 end
 if button('Сменить сейчас   /changespawn') then spawnNow(cfg.spawn) end
 ui.SameLine()
 if button('Отменить запрос') then resetSp() end
 note('Команды /1–/6 меняют точку один раз. Если короткая команда занята, используйте /o9spawn 3.')
 title('Последнее действие')
 note(sp.info)
 note('Лаунчер поддерживает /1–/5. Для /6 нужна карточка или обычный список. Выбор не перемещает персонажа мгновенно.')
end
local function registerSpawn()
 for i=1,6 do
  local slot=i
  register(tostring(slot),function() spawnNow(slot) end)
 end
 register('o9spawn',function(s)
  local i=tonumber(s)
  if i and models[i] then spawnNow(i) else page=6;chat('/old09 > Спавн или /o9spawn 1–6') end
 end)
end

local inv={items={},safe={},status='Откройте /inventory или «Карманы»',pending=nil}
local function readInventory(caption,body)
 if not isServer() then return end
 local t=norm(caption)
 local bag=t:find('инвентар',1,true) or t:find('карман',1,true) or t:find('статистик',1,true)
 local safe=t:find('сейф',1,true) or t:find('оружейн',1,true)
 if not bag and not safe then return end
 local dest={}
 for line in (fromGame(body or '')..'\n'):gmatch('(.-)\n') do
  local s=russianLower(clean(line)):gsub('ё','е')
  if bag then
   for i,label in ipairs({'материал','наркотик','гриб','психохил','зеленая растительность'}) do
    local x=s:match(label..'[^%d]*(%d+)')
    if x then dest[i==5 and 2 or i]=tonumber(x) end
   end
  else
   local w=s:gsub('desert eagle','deagle'):gsub('[ %-]','')
   for i,name in ipairs({'deagle','ak47','m4','shotgun','rifle'}) do
    local n=w:match(name..'[^%d]*(%d+)/%d+')
    if n then dest[i]=tonumber(n) end
   end
  end
 end
 if not next(dest) then return end
 if bag then inv.items=dest;inv.status='Инвентарь   '..os.date('%H:%M:%S')
 else inv.safe=dest;inv.safeAt=os.date('%H:%M:%S') end
 nextHud=0
end
local function values(t,names)
 local r={}
 for i,s in ipairs(names) do r[i]=s..' '..(t[i] or '—') end
 return table.concat(r,'   ')
end
local itemNames={'Мат.','Нарк.','Грибы','Психохил'}
local gunNames={'DE','AK','M4','SG','RF'}
local function requestOnce(cmd,after)
 if not here() or suite.pending or rosterRequest or getGameTimer()<nextAction then
  return chat('Команда не отправлена. Дождитесь входа или завершения предыдущего запроса.')
 end
 nextAction=getGameTimer()+1000
 queue(function()
  if not here() or sampIsChatInputActive() or sampIsDialogActive() or isPauseMenuActive() then return chat('Запрос отменён из-за открытого окна.') end
  if after then after() end
  sampSendChat(toGame(cmd))
 end)
end
local function openArm(p)
 if p==4 then return suite.craft() end
 local cmd=trim(cfg['cmd'..p])
 if cmd=='' then page=4;cfg.profile=p;return chat('Укажите команду для этого профиля.') end
 if cmd~='/fsafe' and cmd~='/safe' and cmd~='/getgun' then return draft(cmd,nil,true) end
 requestOnce(cmd,function()
  cfg.profile=p;changed()
  armUntil=getGameTimer()+45000;dialogSeen=nil;inv.pending=nil
 end)
end
local function bagRequest()
 requestOnce(suite.me>=0 and '/inventory '..suite.me or '/inventory',function() inv.status='Ждём ответ /inventory';inv.asked=getGameTimer() end)
end
local function matchesWeapon(s,i)
 local w=s:gsub('desert eagle','deagle'):gsub('[ %-]','')
 return w:find(({'deagle','ak47','m4','shotgun','rifle'})[i],1,true)
end
local function armAssist(now)
 if not armUntil or now>armUntil then armUntil=nil;inv.pending=nil;return end
 if not sampIsDialogActive() then dialogSeen=nil;return end
 if sampIsDialogClientside() then return end
 local style=sampGetCurrentDialogType()
 if style~=1 and style~=2 and style~=4 and style~=5 then return end
 local t=norm(sampGetDialogCaption())
 if t:find('парол') or t:find('ключ') or t:find('пин') or t:find('pin') then return end
 local key=sampGetCurrentDialogId()..t
 if key==dialogSeen then return end
 if style==1 then
  if not (t:find('патрон') or t:find('количество боеприпас')) then return end
  local i
  for j=1,5 do if matchesWeapon(t,j) then i=j;break end end
  if not i and inv.pending and now-inv.pending.at<12000 then i=inv.pending.i end
  if i and need(i)>0 and sampGetCurrentDialogEditboxText()=='' then
   sampSetCurrentDialogEditboxText(tostring(need(i)));dialogSeen=key;inv.pending=nil
  end
  return
 end
 if not (t:find('сейф') or t:find('оруж') or t:find('склад')) then return end
 local list={}
 for j=0,sampGetListboxItemsCount()-1 do list[j]=norm(sampGetListboxItemText(j)) end
 for i=1,5 do
  if need(i)>0 then
   for j=0,sampGetListboxItemsCount()-1 do
    local s=list[j]
    if matchesWeapon(s,i) and not s:find('положить') and not s:find('продать') and not s:find('%f[%d]0/%d+') then
     if not t:find('положить') and not t:find('продать') then
      sampSetCurrentDialogListItem(j);inv.pending={i=i,at=now,row=j};dialogSeen=key
     end
     return
    end
   end
  end
 end
 for j=0,sampGetListboxItemsCount()-1 do
  local s=list[j]
  if s=='взять' or s:find('взять оружие') or s=='оружейный склад' then
   sampSetCurrentDialogListItem(j);dialogSeen=key;return
  end
 end
end
if hasEvents then
 local showOld,oldServer,replyOld=events.onShowDialog,events.onServerMessage,events.onSendDialogResponse
 function events.onShowDialog(id,style,caption,left,right,body)
  dialogSeen=nil
  if style==0 or style==2 or style==4 or style==5 then readInventory(caption,body) end
  return showOld(id,style,caption,left,right,body)
 end
 function events.onSendDialogResponse(id,buttonId,row,entry)
  if inv.pending and (buttonId~=1 or row~=inv.pending.row) then inv.pending=nil end
  return replyOld(id,buttonId,row,entry)
 end
 function events.onServerMessage(color,s)
  if isServer() then
   local line=norm(s)
   local a=line:match('^осталось материалов:%s*(%d+)') or line:match('^у вас (%d+)/%d+ материалов')
   local b=line:match('^остаток:%s*(%d+) грамм зеленой растительности')
   if a then inv.items[1]=tonumber(a) end
   if b then inv.items[2]=tonumber(b) end
  end
  return oldServer(color,s)
 end
end
function suite.moreRows(line,now)
 if cfg.bagHud and next(inv.items) then line(values(inv.items,itemNames)) end
 if cfg.safeHud and next(inv.safe) then line('Сейф   '..values(inv.safe,gunNames)) end
 if cfg.carHud and isCharInAnyCar(PLAYER_PED) then
  local car=storeCarCharIsInNoSave(PLAYER_PED)
  if car and doesVehicleExist(car) then line('Транспорт   '..getCarHealth(car)..' HP') end
 end
end
local function clearSession()
 inv.items={};inv.safe={};inv.safeAt=nil;inv.asked=nil;inv.pending=nil;inv.status='Нет свежих данных'
end
local function featureTick(now)
 if inv.asked and now-inv.asked>7000 then
  if inv.status=='Ждём ответ /inventory' then inv.status='Нет подходящего ответа. Проверьте /inventory вручную.' end
  inv.asked=nil
 end
 if not suite.factionKitBusy() then armAssist(now) end
end
names[10]='Ресурсы'
views[10]=function()
 title(inv.status)
 text(values(inv.items,itemNames))
 if button('Запросить /inventory') then bagRequest() end
 check('bagHud','Показывать ресурсы на экране')
 title('Сейф   /   '..(inv.safeAt or 'нет данных'))
 text(values(inv.safe,gunNames))
 if button('Семейный сейф') then openArm(1) end;ui.SameLine()
 if button('Сейф ДНК') then openArm(2) end;ui.SameLine()
 if button('Склад') then openArm(3) end
 check('safeHud','Последний остаток в сейфе')
 note('Данные читаются из открытых окон игры. Прочерк означает, что значение не получено.')
 title('Дополнительные показатели')
 check('carHud','Прочность текущего транспорта')
end
local function gotoPage(i) page=i;if not suite.open then chat('Откройте /old09 > '..names[i]) end end
local function openBag() gotoPage(10) end
local cmdStatus={}
local function command(key,fn,desc)
 local taken=sampIsChatCommandDefined(key)
 if not taken then sampRegisterChatCommand(key,fn) end
 cmdStatus[#cmdStatus+1]='/'..key..'   '..desc..(taken and '   [занята]' or '')
end
local function regFeatures()
 command('cho',function() gotoPage(3) end,'Онлайн по фракциям')
 command('getkills',function() chat(summary()) end,'Статистика сессии')
 command('o9bag',openBag,'Ресурсы')
 command('o9cmd',function() gotoPage(11) end,'Команды')
 command('o9safe',function() openArm(1) end,'Семейный сейф')
 command('o9dnk',function() openArm(2) end,'Сейф ДНК')
 command('o9store',function() openArm(3) end,'Оружейный склад')
 command('o9inv',bagRequest,'Инвентарь')
 command('o9time',function(s)
  local h,m=s:match('^(%d+):(%d+)$');h,m=tonumber(h),tonumber(m)
  if s=='off' then if worldClock then setTimeOfDay(unpack(clockBackup));worldClock=false end;return end
  if not here() or not h or h>23 or m>59 then return chat('/o9time 18:30 или /o9time off') end
  if not worldClock then clockBackup={getTimeOfDay()} end
  cfg.hour=h;cfg.minute=m;worldClock=true;changed();setTimeOfDay(h,m)
 end,'18:30 или off')
 command('o9weather',function(s)
  if s=='off' then if worldWeather then releaseWeather();worldWeather=false end;return end
  local w=tonumber(s)
  if not here() or not w or w%1~=0 or w<0 or w>22 then return chat('/o9weather 0–22 или off') end
  cfg.weather=w;worldWeather=true;changed();forceWeatherNow(w)
 end,'0–22 или off')
end
names[11]='Команды'
views[11]=function()
 note('/old09   Панель     /o9hud   Семья')
 note('/o9panel   Панель HP     /o9move   Переместить')
 note('/o9sync   Обновить состав     /o9spawn 1–6   Точка')
 title('Регистрация в клиенте')
 for _,s in ipairs(cmdStatus) do text(s) end
 title('Быстрые действия')
 note('F10 — ДНК, F11 — склад, F12 — семейный сейф. Включаются отдельно в оружейной. Alt + цифры настраиваются в биндере.')
 if button('Настройки биндов') then gotoPage(5) end
end

do
-- Evolve Mafia Lines 1.8 by sheredega, user-provided coordinates.
local borders={
 [1]={
  {433.5031,743.5056,5.893},
  {416.5483,751.2752,5.9544},
  {385.3122,761.4517,6.2238},
  {352.632,764.3365,6.2248},
  {327.3391,762.4012,6.2165},
  {327.3391,762.4012,11.58},
  {314.299,759.73,11.792},
  {291.597,808.923,15.818},
  {265.555,867.004,20.699},
  {241.645,921.632,25.516},
  {232.515,942.289,27.54},
  {216.622,972.796,28.386},
  {212.742,986.785,28.248},
  {231.576,994.004,28.479},
  {267.994,1007.34,29.226},
  {325.38,1020.53,29.15},
  {376.666,1031.315,27.208},
  {384.923,1033.306,29.544},
  {442.56,1047.676,28.992},
  {444.722,1038.563,28.297},
  {448.045,1026.094,28.297},
  {449.345,1020.358,30.484},
  {458.882,976.888,31.418},
  {438.25,966.981,31.676},
  {425.172,958.159,31.14},
  {416.239,945.913,28.838},
  {407.793,929.212,25.304},
  {403.398,905.136,21.927},
  {403.862,873.648,20.644},
  {410.905,848.031,19.705},
  {424.182,825.561,14.174},
  {459.004,795.036,9.252},
  {447.343,771.852,6.41},
  {433.5031,743.5056,5.893},
 },
 [3]={
  {377.8415,2433.3201,16.4844},
  {377.8415,2437.2761,16.4844},
  {377.8415,2445.0186,16.4844},
  {377.8415,2452.4487,16.4844},
  {377.8415,2462.6277,16.4844},
  {377.8415,2473.325,16.4844},
  {377.8415,2488.325,16.4844},
  {377.8415,2503.325,16.4844},
  {377.8415,2528.425,16.4844},
  {337.8415,2528.425,16.4844},
  {317.8415,2528.425,16.4844},
  {297.8415,2528.425,16.4844},
  {277.8415,2528.425,16.4844},
  {257.8415,2528.425,16.4844},
  {237.8415,2528.425,16.4844},
  {217.8415,2528.425,16.4844},
  {197.8415,2528.425,16.4844},
  {177.8415,2528.425,16.4844},
  {157.8415,2528.425,16.4844},
  {137.8415,2528.425,16.4844},
  {117.8415,2528.425,16.4844},
  {97.8415,2528.425,16.4844},
  {77.8415,2528.425,16.4844},
  {25.185,2528.425,16.4844},
  {25.185,2508.425,16.4844},
  {25.185,2488.425,16.4844},
  {25.185,2468.425,16.4844},
  {25.185,2448.425,16.4844},
  {25.185,2428.425,16.4844},
  {25.185,2408.425,16.4844},
  {25.185,2388.425,17.4844},
  {25.185,2368.425,18.4844},
  {25.185,2358.425,20},
  {25.185,2348.425,20.5429},
  {87.4935,2349.6045,17.4552},
  {131.1678,2351.342,16.7068},
  {156.7558,2352.4211,16.3239},
  {210.6032,2354.437,17.1302},
  {238.6013,2355.6199,16.7498},
  {291.672,2357.7083,16.5238},
  {338.326,2358.7124,15.187},
  {377.8415,2361.3408,25.5711},
  {377.8415,2377.9263,21.9927},
  {377.8415,2394.6624,16.4844},
  {377.8415,2413.3201,16.4844},
  {377.8415,2433.3201,16.4844},
 },
 [4]={
  {-1740.5605,-1661.7677,36.2669},
  {-1748.8273,-1665.4274,36.2714},
  {-1766.4485,-1675.8883,34.7597},
  {-1782.1888,-1687.5377,31.9707},
  {-1797.2588,-1699.8524,29.903},
  {-1812.1237,-1710.4294,29.1117},
  {-1856.4849,-1739.1055,29.1779},
  {-1881.7136,-1754.7506,29.2356},
  {-1906.2281,-1769.2833,29.4741},
  {-1918.3944,-1777.9166,30.1273},
  {-1931.089,-1788.0837,31.1691},
  {-1943.6625,-1799.3176,32.5334},
  {-1946.9335,-1795.9506,32.8897},
  {-1956.3748,-1790.0321,33.2219},
  {-1950.4111,-1761.2076,24.9352},
  {-1948.2877,-1675.2468,26.1741},
  {-1944.943,-1667.6029,25.8392},
  {-1943.7323,-1632.3048,25.9967},
  {-1914.0909,-1631.0404,25.2272},
  {-1912.3181,-1603.8901,25.5995},
  {-1913.0071,-1540.6603,25.9002},
  {-1911.3258,-1494.3988,21.5983},
  {-1906.7396,-1499.3909,21.6668},
  {-1899.5017,-1505.0645,21.75},
  {-1884.1749,-1516.2777,21.75},
  {-1844.3685,-1546.2926,21.75},
  {-1820.9479,-1564.6523,21.75},
  {-1806.3767,-1575.4534,21.75},
  {-1789.2322,-1583.2456,21.75},
  {-1760.6337,-1597.6904,21.75},
  {-1742.8527,-1656.7146,21.7688},
  {-1742.4752,-1656.7692,37.5811},
  {-1741.652,-1658.8728,36.6102},
  {-1740.5605,-1661.7677,36.2669},
 },
 [5]={
  {2517.0317,2005.8452,10.8203},
  {2517.0317,1940.8452,10.8203},
  {2517.0317,1890.8452,10.8203},
  {2517.0317,1862.8452,10.8203},
  {2517.0623,1783.1,10.8203},
  {2517.0623,1773.7229,10.8203},
  {2491.2722,1773.7229,10.8203},
  {2473.801,1773.7229,10.8203},
  {2456.152,1773.7229,10.8203},
  {2438.668,1773.7229,10.8203},
  {2419.9,1773.7229,10.8203},
  {2419.9,1783.1,10.8125},
  {2419.9,1783.1,11.8125},
  {2419.9,1783.5,11.8132},
  {2419.9,1783.5,10.8132},
  {2419.9,1789.8,10.8132},
  {2433.3,1789.8,10.8132},
  {2433.3,1796.5,10.8132},
  {2439.9,1796.5,10.8132},
  {2439.9,1803.2,10.8203},
  {2446.6,1803.2,10.8203},
  {2446.6,1809.8,10.8203},
  {2486.6,1809.8,10.8203},
  {2486.6,1823.18,10.8203},
  {2494.2119,1823.18,10.8203},
  {2494.2119,1829.95,10.8203},
  {2486.55,1829.95,10.8203},
  {2486.55,1843.26,10.8203},
  {2479.9,1843.26,10.8203},
  {2479.9,1856.6,10.8203},
  {2473.22,1856.6,10.8203},
  {2473.22,1863.25,10.8203},
  {2459.8848,1863.25,10.8222},
  {2459.8848,1869.95,10.8222},
  {2459.8848,1869.95,8.6697},
  {2446.6,1869.95,8.1563},
  {2446.6,1876.6,8.1563},
  {2439.8804,1876.6,8.1641},
  {2439.8804,1869.95,8.1641},
  {2419.792,1869.95,8.1307},
  {2419.792,1869.95,11.6563},
  {2419.792,1836.6,11.6563},
  {2413.2,1836.6,11.6563},
  {2413.2,1829.9,11.6563},
  {2406.5,1829.9,11.6563},
  {2406.5,1823.25,11.6563},
  {2399.9,1823.25,11.6563},
  {2399.9,1832.2,11.6563},
  {2371.95,1832.2,11.6563},
  {2371.95,1883.3,11.6563},
  {2371.95,1883.3,14.8},
  {2371.7,1883.3,14.8},
  {2371.7,1883.3,10.8203},
  {2362.65,1883.3,10.8203},
  {2362.65,1880.3,10.8203},
  {2337.75,1880.3,10.8203},
  {2337.75,1883.3,10.8203},
  {2337.4709,1883.3,10.6795},
  {2337.4709,1922.543,10.6719},
  {2337.4709,1952.6678,10.6719},
  {2337.4709,2001.3892,10.8203},
  {2337.4709,2023.5226,10.8203},
  {2368.0857,2023.5226,10.8203},
  {2392.8972,2023.5226,10.8203},
  {2392.8972,2001.3892,10.8203},
  {2367.7988,2001.3892,10.8203},
  {2367.7988,2001.3892,10.8203},
  {2367.7649,1985.7206,10.8281},
  {2370.6326,1982.8994,10.8203},
  {2408.2842,1982.9637,10.8203},
  {2408.4124,2004.3645,10.8203},
  {2428.3608,2004.3645,11.2648},
  {2433.0125,2004.7113,11.9381},
  {2454.104,2005.7122,10.8203},
  {2485.3347,2005.7123,10.8203},
  {2496.6868,2005.7123,11.9381},
  {2500.3589,2005.7567,10.8203},
  {2512.8394,2006.2916,10.8203},
  {2517.0317,2005.8452,10.8203},
 },
 [2]={
  {-487.5297,2163.1255,48.0969},
  {-484.3675,2165.7024,47.917},
  {-476.8463,2171.8357,47.4877},
  {-471.303,2177.4629,46.8229},
  {-470.6429,2184.9189,46.4865},
  {-470.5349,2194.9207,46.2181},
  {-475.7249,2201.5356,47.1068},
  {-482.8195,2208.8984,48.4619},
  {-488.0079,2217.5398,49.5511},
  {-488.112,2223.6665,49.7572},
  {-488.1552,2228.863,49.9258},
  {-489.8535,2236.1228,50.0021},
  {-492.4996,2245.3145,50.0074},
  {-494.7664,2256.3821,51.5313},
  {-495.6942,2265.6953,53.3101},
  {-498.0162,2271.7842,56.31},
  {-500.8201,2276.4836,59.3243},
  {-504.1785,2281.8787,62.8115},
  {-505.5282,2283.9822,64.179},
  {-505.4239,2285.4063,64.3418},
  {-504.4581,2286.2952,64.2797},
  {-500.5304,2290.4277,64.0252},
  {-494.5858,2298.5112,64.3405},
  {-489.4023,2305.7971,64.7392},
  {-482.8528,2312.8918,63.6399},
  {-476.4283,2318.8164,65.5649},
  {-470.8137,2323.4734,68.0005},
  {-466.7094,2327.2668,70.708},
  {-465.8162,2327.4768,70.9602},
  {-460.825,2324.3374,70.0083},
  {-455.1648,2318.7695,67.8298},
  {-450.1181,2317.1887,66.7524},
  {-440.609,2318.0371,66.0162},
  {-436.5607,2318.447,65.7374},
  {-426.8115,2317.7573,59.553},
  {-423.2818,2312.8767,54.4471},
  {-417.8271,2311.8882,50.0836},
  {-414.6191,2314.8955,49.7017},
  {-404.2956,2320.7078,47.4286},
  {-397.7255,2320.1821,42.9294},
  {-391.1599,2320.1865,39.0983},
  {-384.245,2319.6675,35.3621},
  {-379.2184,2319.1067,33.6878},
  {-367.553,2318.5793,33.6915},
  {-356.0885,2316.6218,36.5222},
  {-349.5545,2309.449,40.4985},
  {-343.1182,2302.3689,44.418},
  {-341.067,2294.8552,47.8572},
  {-339.7117,2284.7825,51.9972},
  {-335.2355,2277.1536,54.4416},
  {-329.9371,2269.043,57.0218},
  {-323.7013,2262.9683,58.0583},
  {-314.3908,2255.4756,58.777},
  {-302.6476,2248.3704,60.927},
  {-295.6709,2243.4937,61.8861},
  {-294.7297,2237.7168,59.7512},
  {-293.5323,2230.3699,57.3093},
  {-291.5664,2219.124,54.8039},
  {-290.3576,2210.8164,54.7589},
  {-289.1982,2202.8357,58.3442},
  {-288.3018,2196.6785,61.0377},
  {-297.4099,2192.0303,59.1221},
  {-305.9751,2184.7625,58.3105},
  {-310.1546,2181.3223,57.8909},
  {-313.8151,2171.3884,57.027},
  {-315.9184,2161.116,56.1915},
  {-312.1996,2141.8894,51.8329},
  {-346.3464,2137.3879,49.974},
  {-363.3376,2136.1326,57.727},
  {-368.9391,2140.6284,59.8518},
  {-378.6228,2140.6682,59.9288},
  {-388.4158,2133.6604,60.2335},
  {-395.5507,2128.7273,57.4081},
  {-403.9309,2128.9497,51.3497},
  {-414.5854,2129.5776,47},
  {-426.6154,2130.4492,45.9178},
  {-437.5507,2131.1936,46.2906},
  {-444.0714,2131.6406,47.3507},
  {-446.5881,2136.7134,47.575},
  {-451.392,2143.3989,48.315},
  {-458.2214,2149.7058,49.6828},
  {-465.7596,2156.1973,51.1855},
  {-469.6096,2159.6272,51.9547},
  {-475.251,2161.114,51.1807},
  {-483.0723,2162.1294,49.3001},
  {-487.5297,2163.1255,48.0969},
 },
 [6]={
  {2557.0486,1622.9124,10.8203},
  {2577.0486,1622.9124,10.8203},
  {2597.0486,1622.9124,10.8203},
  {2617.0486,1622.9124,10.8203},
  {2635.0486,1622.9124,10.8203},
  {2647.377,1622.9124,10.8203},
  {2647.377,1602.9124,10.8203},
  {2647.377,1582.9124,10.8203},
  {2647.377,1562.9124,9.8276},
  {2647.377,1542.9124,9.6983},
  {2647.377,1522.9124,10.0305},
  {2647.377,1502.9124,10.6545},
  {2647.377,1482.9124,10.8203},
  {2647.377,1463.5847,10.8557},
  {2629.377,1463.5847,10.8557},
  {2613.377,1463.5847,10.8557},
  {2601.9058,1463.5847,10.8203},
  {2601.9058,1459.912,10.8203},
  {2588.9058,1459.912,10.8203},
  {2568.8967,1459.912,10.8203},
  {2557.3787,1459.912,10.8203},
  {2557.3787,1443.7177,10.8203},
  {2537.3787,1443.7177,10.8203},
  {2537.3787,1463.2042,10.8203},
  {2517.3787,1463.2042,10.8203},
  {2497.2917,1463.2042,10.8203},
  {2477.2917,1463.2042,10.8203},
  {2457.2917,1463.2042,10.8203},
  {2437.2917,1463.2042,10.8203},
  {2437.2917,1443.7338,10.8203},
  {2417.6509,1443.7338,10.8203},
  {2417.6509,1463.5394,10.8203},
  {2397.6509,1463.5394,10.8203},
  {2377.2336,1463.5394,10.8203},
  {2377.2336,1483.5394,10.8203},
  {2377.2336,1503.5394,10.8203},
  {2377.2336,1523.5394,10.8203},
  {2377.2336,1544.2731,10.8203},
  {2397.2336,1544.2731,10.8203},
  {2416.4927,1544.2731,10.8203},
  {2416.4927,1564.2731,10.8203},
  {2416.4927,1584.2731,10.8203},
  {2416.4927,1602.2731,10.8203},
  {2396.2979,1602.2731,10.8203},
  {2376.2979,1602.2731,10.8203},
  {2357.2979,1602.2731,10.8203},
  {2357.7,1623.0925,10.8125},
  {2377.585,1622.8973,10.8203},
  {2377.6553,1634.9568,10.8203},
  {2381.2437,1634.9568,10.8203},
  {2381.2437,1642.3307,10.8203},
  {2401.5437,1642.3307,10.8203},
  {2421.5437,1642.3307,10.8203},
  {2441.5437,1642.3307,10.8203},
  {2461.5437,1642.3307,10.8203},
  {2481.5437,1642.3307,10.8203},
  {2493.3245,1642.3307,10.8203},
  {2493.3245,1634.9568,10.8203},
  {2497.0425,1634.9167,10.8203},
  {2497.2368,1622.9124,10.8203},
  {2517.2368,1622.9124,10.8203},
  {2537.6428,1622.9124,10.8203},
  {2537.7466,1642.3307,10.8203},
  {2557.0486,1642.3307,10.8203},
  {2557.0486,1622.9124,10.8203},
 },
 [7]={
  {2537.2876,842.8511,6.824},
  {2551.9155,848.4091,6.8188},
  {2557.2634,850.8836,6.816},
  {2565.448,854.8255,6.8152},
  {2579.3372,861.3795,6.8216},
  {2604.3818,876.5811,6.8195},
  {2626.9768,893.5685,6.8233},
  {2648.2249,912.6078,6.8229},
  {2667.1926,933.7818,6.824},
  {2673.9058,943.118,6.8059},
  {2677.0498,943.118,6.8884},
  {2681.2546,943.118,7.5141},
  {2690.4443,943.118,8.9637},
  {2702.1514,943.118,10.8203},
  {2721.1514,943.118,10.8203},
  {2741.1514,943.118,10.8203},
  {2761.1514,943.118,10.8203},
  {2761.1514,923.118,10.8203},
  {2761.1514,903.8044,10.8203},
  {2761.1514,883.8044,10.8203},
  {2761.1514,863.8044,10.8203},
  {2761.1514,843.8044,10.8203},
  {2761.1514,823.8044,10.8203},
  {2761.1514,803.8044,10.8203},
  {2761.1514,783.8044,10.8203},
  {2761.1514,763.2728,10.8203},
  {2740.8921,763.2728,10.8203},
  {2720.8921,763.2728,10.8203},
  {2700.8921,763.2728,10.8203},
  {2677.8401,763.2728,10.8203},
  {2657.8401,763.2728,10.8203},
  {2637.8401,763.2728,10.8203},
  {2617.8401,763.2728,10.8203},
  {2597.8401,763.2728,10.8203},
  {2577.8401,763.2728,10.8203},
  {2557.8401,763.2728,10.8203},
  {2537.4131,763.2728,10.8203},
  {2537.4131,783.3666,10.8203},
  {2537.22,803.2214,10.8203},
  {2537.0405,819.7953,10.8069},
  {2537.0398,830.0216,9.587},
  {2537.2876,842.8511,6.824},
  {2537.2876,842.5081,14.2968},
  {2538.5063,842.9786,14.2968},
  {2538.5063,842.9786,13.6418},
  {2556.2749,850.4658,13.6406},
  {2556.2749,850.4658,14.2968},
  {2557.2634,850.8836,14.2968},
  {2557.2634,850.8836,6.816},
 },
}

local anchors={{307,852.5},{-473,2181},{59,2385.9},{-1909.8,-1700.1},{2378,1893.8},{2473,1515.5},{2663,836.5}}
local zoneMap,flash,score,untilTime,scan={},{},nil,0,0
local external,nextCheck,recovered=nil,0,false
local keys={'quarryed','villaged','airported','mined','buildinged','pilgrimed','buildinged_2'}
cfg.avoidDouble=true
local function detectExternal(now)
 if now<nextCheck then return end
 nextCheck=now+2000;external=nil
 if not script or not script.find or not script.find('Evolve-MafiaLines') then return end
 local f=io.open(directory..'config\\evolve_mafialines.ini','r')
 if not f then return end
 local settings={}
 for row in f:lines() do
  local k,v=row:match('^%s*([%w_]+)%s*=%s*(%w+)')
  if k then settings[k]=v end
 end
 f:close()
 if settings.activated=='true' then external=settings end
end
local function usesExternal(i)
 return cfg.avoidDouble and external and external[keys[i]]~='false' and
  (external.onlyCapture=='false' or next(flash)~=nil or (score and not recovered))
end
local function label(i) return locations[i] or 'Деревня в пустыне' end
cfg.mafiaBorders=true;cfg.radarBorders=false;cfg.borderWidth=3;cfg.borderRange=230;cfg.borderLift=15
limits.borderWidth={1,7};limits.borderRange={50,450};limits.borderLift={0,200}
for i=1,7 do cfg['border'..i]=true end
local function clearWar()
 flash={};score=nil;untilTime=0
end
local function scoreboard(id,d)
 if not d or not d.position or not d.text then return end
 if d.text:find('~b~Kills:~w~ %d+~n~~r~Deaths:~w~ %d+') and math.floor(d.position.x)==159 and math.floor(d.position.y)==363 then
  score=id;recovered=false
 elseif score==id then score=nil end
end
if hasEvents then
 function events.onCreateGangZone(id,a)
  zoneMap[id]=nil;flash[id]=nil
  if not a then return end
  for i,p in ipairs(anchors) do
   if math.abs(a.x-p[1])<0.1 and math.abs(a.y-p[2])<0.1 then zoneMap[id]=i;break end
  end
 end
 function events.onGangZoneFlash(id)
  if zoneMap[id] then flash[id]=zoneMap[id] end
 end
 function events.onGangZoneStopFlash(id)
  if flash[id] then flash[id]=nil;untilTime=0 end
 end
 function events.onGangZoneDestroy(id) events.onGangZoneStopFlash(id);zoneMap[id]=nil end
 local show,hide,message=events.onShowTextDraw,events.onTextDrawHide,events.onServerMessage
 function events.onShowTextDraw(id,d)
  scoreboard(id,d)
  if show then return show(id,d) end
 end
 function events.onTextDrawHide(id)
  if id==score then score=nil;untilTime=0 end
  if hide then return hide(id) end
 end
 function events.onServerMessage(color,raw)
  local s=russianLower(clean(fromGame(raw or '')))
  if s:find('^война за бизнес окончена') or s:find('^война за бизнес завершена') then
   clearWar()
  elseif s:find('^война с ') or s:find('^ваша фракция уже в состоянии войны') or s:find('^началась война за бизнес') then
   untilTime=getGameTimer()+20*60*1000
  end
  if message then return message(color,raw) end
 end
end
function suite.zoneTick(now)
 detectExternal(now)
 if not isServer() or (sampGetGamestate and sampGetGamestate()~=3) then
  if next(zoneMap) or score or untilTime>0 then zoneMap={};clearWar() end
  scan=0;return
 end
 -- Recover a pre-existing scoreboard after MoonLoader reload, in small batches.
 if not cfg.mafiaBorders or score or scan>=2304 or not sampTextdrawGetString or not sampTextdrawGetPos then return end
 for id=scan,scan+31 do
  if sampTextdrawIsExists(id) then
   local s=sampTextdrawGetString(id)
   if s and s:find('~b~Kills:',1,true) then
    local x,y=sampTextdrawGetPos(id)
    if x and y then scoreboard(id,{text=s,position={x=x,y=y}});recovered=score==id end
   end
  end
 end
 scan=scan+32
end
function suite.inWar() return next(flash)~=nil or score~=nil or getGameTimer()<untilTime end
local function activeZone(now)
 if not cfg.mafiaBorders then return end
 local explicit=next(flash)~=nil
 if not explicit and not score and now>=untilTime then return end
 local x,y=getCharCoordinates(PLAYER_PED)
 local best,dist=nil,500^2
 local function consider(i)
  local a=anchors[i]
  local d=(x-a[1])^2+(y-a[2])^2
  if d<dist then best=i;dist=d end
 end
 if explicit then for _,i in pairs(flash) do consider(i) end
 else for i=1,7 do consider(i) end end
 return best,x,y
end

local radarChecked,radarProject=false,nil
local function initRadar()
 if radarChecked then return radarProject end
 radarChecked=true
 if type(readMemory)~='function' then return end
 for _,signature in ipairs({
  {0x583530,0x8B08EC83},
  {0x583480,0xBA67A1A0},
  {0x584D40,0x04244C8B}
 }) do
  local ok,value=pcall(readMemory,signature[1],4,false)
  if not ok or type(value)~='number' or value%4294967296~=signature[2] then return end
 end
 local worldToRadar=ffi.cast('void (__cdecl *)(float *, const float *)',0x583530)
 local radarToScreen=ffi.cast('void (__cdecl *)(float *, const float *)',0x583480)
 local inside=ffi.cast('bool (__cdecl *)(const float *)',0x584D40)
 local world,radar,screen=ffi.new('float[2]'),ffi.new('float[2]'),ffi.new('float[2]')
 radarProject=function(point)
  world[0],world[1]=point[1],point[2]
  worldToRadar(radar,world)
  if not inside(radar) then return end
  radarToScreen(screen,radar)
  return tonumber(screen[0]),tonumber(screen[1])
 end
 return radarProject
end

function suite.drawRadar(points,project,color,width)
 local x,y=project(points[1])
 for j=2,#points do
  local nx,ny=project(points[j])
  if x and y and nx and ny then renderDrawLine(x,y,nx,ny,width,color) end
  x,y=nx,ny
 end
end

function suite.zoneDraw(now)
 local i,x,y=activeZone(now)
 if not i or not cfg['border'..i] or usesExternal(i) or getActiveInterior()~=0 then return end
 local pts=borders[i]
 local range=cfg.borderRange^2
 local lift=cfg.borderLift/100
 local color=0xE6000000+suite.rgb
 local function project(p)
  if (p[1]-x)^2+(p[2]-y)^2>range then return end
  local ok,u,v=convert3DCoordsToScreenEx(p[1],p[2],p[3]+lift,true,true)
  if ok then return u,v end
 end
 local function edge(a,b,u,v,r,s,depth)
  if u and r then
   renderDrawLine(u,v,r,s,cfg.borderWidth,color)
  elseif depth<5 and (u or r or depth==0) then
   local m={(a[1]+b[1])/2,(a[2]+b[2])/2,(a[3]+b[3])/2}
   local h,k=project(m)
   edge(a,m,u,v,h,k,depth+1);edge(m,b,h,k,r,s,depth+1)
  end
 end
 local u,v=project(pts[1])
 for j=2,#pts do
  local r,s=project(pts[j])
  edge(pts[j-1],pts[j],u,v,r,s,0)
  u,v=r,s
 end
 if cfg.radarBorders then
  local projectRadar=initRadar()
  if projectRadar then
   suite.drawRadar(pts,projectRadar,color,cfg.borderWidth)
  else
   cfg.radarBorders=false;changed()
   chat('Линии радара недоступны: версия игры не совпадает.')
  end
 end
end
names[14]='Линии'
views[14]=function()
 check('mafiaBorders','Границы OLD 09 во время войны мафий')
 check('radarBorders','Границы на радаре')
 if external then
  check('avoidDouble','Не дублировать Evolve-MafiaLines')
  note('Отдельный мод активен. Его настройки и отключение — /mlines.')
 end
 local i=here() and activeZone(getGameTimer())
 note(not cfg.mafiaBorders and 'OLD 09 выключен' or i and ((usesExternal(i) and 'Evolve-MafiaLines' or cfg['border'..i] and 'OLD 09' or 'Пропуск')..'   /   '..label(i)) or 'Ожидание войны рядом с площадкой')
 slider('borderWidth','Толщина границы')
 slider('borderRange','Дальность, м')
 slider('borderLift','Высота над землёй, см')
 title('Площадки')
 for j=1,7 do check('border'..j,('%d   %s'):format(j,label(j))) end
 title('Линии к видимым участникам семьи')
 check('lines','Показывать');ui.SameLine();check('onlyFight','Только во время войны мафий')
 slider('range','Дальность до игрока, м');slider('width','Толщина')
end
end

-- Appearance changes are local and are reset when the server assigns a new skin.
local originalSkin,previewing
local function skinSet(id)
 if not here() or isCharInAnyCar(PLAYER_PED) then return chat('Для примерки выйдите из транспорта.') end
 if not id or id%1~=0 or id<0 or id>311 or id==74 or id==92 or id==99 then return chat('Используйте /ss 1–311, кроме 74, 92 и 99. Для сброса /ss 0.') end
 local reset=id==0
 if reset and not originalSkin then return chat('Примерка не включена.') end
 local ok,rk=pcall(require,'samp.raknet')
 local found,me=sampGetPlayerIdByCharHandle(PLAYER_PED)
 if not ok or not found or not rk.RPC or not rk.RPC.SETPLAYERSKIN or not raknetEmulRpcReceiveBitStream then return chat('Локальная примерка недоступна на этом клиенте.') end
 local model=reset and originalSkin or id
 local bs=raknetNewBitStream()
 if not bs or bs==0 then return end
 local old=getCharModel(PLAYER_PED)
 previewing=true
 local success=pcall(function()
  raknetBitStreamWriteInt32(bs,me)
  raknetBitStreamWriteInt32(bs,model)
  raknetEmulRpcReceiveBitStream(rk.RPC.SETPLAYERSKIN,bs)
 end)
 previewing=false
 raknetDeleteBitStream(bs)
 if not success then return chat('Ошибка локальной примерки.') end
 if reset then originalSkin=nil else originalSkin=originalSkin or old;cfg.previewId=id;changed() end
end
if hasEvents then
 function events.onSetPlayerSkin(id)
  if not previewing and id==suite.me then originalSkin=nil end
 end
end
local sounds={}
local function playFx(key)
 local handle=sounds[key]
 if not handle then return end
 setAudioStreamVolume(handle,cfg[key..'Volume']/100)
 setAudioStreamState(handle,0);setAudioStreamState(handle,1)
end
function suite.fx(key)
 if cfg[key..'Sound'] then playFx(key) end
end
function suite.clearFx()
 for k,h in pairs(sounds) do releaseAudioStream(h);sounds[k]=nil end
end
local function initFx()
 for _,key in ipairs({'hit','pain','kill'}) do
  local path=directory..'Old09_'..key..'.wav'
  if doesFileExist(path) then
   local h=loadAudioStream(path)
   if h and h~=0 then sounds[key]=h end
  end
 end
end
local function craft()
 if not here() or suite.me<0 then return chat('Дождитесь спавна.') end
 local n=need(1)
 if n==0 then return chat('Комплект Deagle уже собран.') end
 draft('/sellgun deagle {myId} 1 '..n)
end
suite.craft=craft
local function soundView()
 for _,v in ipairs({{'hit','Попадание'},{'pain','Полученный урон'},{'kill','Убийство'}}) do
  local key=v[1]
  check(key..'Sound',v[2]);ui.SameLine()
  if button('Проверить##'..key) then
   if sounds[key] then playFx(key) else chat('Отсутствует Old09_'..key..'.wav') end
  end
  slider(key..'Volume','Громкость, %##'..key)
 end
end
names[12]='Звук и скин'
views[12]=function()
 title('Сигналы событий')
 soundView()
 title('Локальная примерка')
 slider('previewId','ID модели')
 if button('Примерить') then skinSet(cfg.previewId) end;ui.SameLine()
 if button('Сбросить') then skinSet(0) end
 note('Изменение видите только вы. /ss 1–311, кроме 74, 92 и 99. Для возврата к прежней модели /ss 0.')
end
local function installExtras()
 initFx()
 command('ss',function(arg) if arg=='' then gotoPage(12) else skinSet(tonumber(arg)) end end,'Примерка на клиенте')
 command('ugs',function() gotoPage(12) end,'Звуки событий')
 command('acook',function() requestOnce('/kitchen cooking') end,'Открыть готовку')
 command('fmask',function() requestOnce('/items') end,'Предметы для выбора маски')
 command('o9craft',function() cfg.profile=4;changed();craft() end,'Докрафт Deagle в чат')
 command('o9heal',function() requestOnce('/healme') end,'Лечение')
 command('o9materials',function() requestOnce('/materials get') end,'Запрос материалов')
 command('o9fuel',function() requestOnce('/get fuel') end,'Запрос топлива')
 command('o9guns',function() requestOnce('/get guns') end,'Запрос оружия')
end

local org={rows={},query='',stamp=nil,untilAt=0,mode=1}
local function collectOrg(line)
 if getGameTimer()>org.untilAt or not org.stamp then return end
 local s=clean(fromGame(line))
 if org.mode==1 then
  local id,rank=s:match('^ID:%s*(%d+)%s*|.-|.-:%s*.-%[(%d+)%]')
  id,rank=tonumber(id),tonumber(rank)
  if id and id<1000 and rank and sampIsPlayerConnected(id) then
   org.rows[id]={id=id,nick=sampGetPlayerNickname(id),rank=rank,lvl=sampGetPlayerScore(id)}
  end
 else
  local rank,nick=s:match('^%[(%d+)%]%s*%[([%w_]+)%]')
  if nick and validNick(nick) then org.rows[nick]={nick=nick,rank=tonumber(rank)} end
 end
 if s:match('^Всего:%s*%d+ человек') then org.untilAt=0 end
end
if hasEvents then
 local prev=events.onServerMessage
 function events.onServerMessage(color,line)
  collectOrg(line)
  return prev(color,line)
 end
end
local function orgRequest(mode)
 local cmd=mode==1 and '/members' or '/offmembers'
 if mode==2 and cfg.orgId>0 then cmd=cmd..' '..cfg.orgId end
 requestOnce(cmd,function()
  org.mode=mode;org.rows={};org.untilAt=getGameTimer()+8000;org.stamp=os.date('%H:%M:%S')
 end)
end
local function rankDraft(p)
 if p.id and (not sampIsPlayerConnected(p.id) or sampGetPlayerNickname(p.id)~=p.nick) then
  return chat('ID сменился. Запросите состав заново.')
 end
 local cmd=p.id and '/giverank '..p.id or '/offgiverank '..p.nick
 draft(cmd..' '..cfg.toRank,nil,false,p.id,p.nick)
end
names[13]='Лидер'
views[13]=function()
 note('Состав организации, отдельно от списка семьи. Запрос доступен в пределах прав вашего аккаунта.')
 slider('orgId','ID фракции, 0 — без ID')
 if button('Запрос /members') then orgRequest(1) end
 ui.SameLine()
 if button('Запрос /offmembers') then orgRequest(2) end
 slider('rankFilter','Ранг, 0 — все')
 slider('levelFilter','Минимальный уровень')
 slider('toRank','Новый ранг для черновика')
 title(org.stamp and ((org.mode==1 and 'Онлайн' or 'Оффлайн')..'   '..org.stamp) or 'Нет запроса')
 local list={}
 for _,p in pairs(org.rows) do
  if (cfg.rankFilter==0 or p.rank==cfg.rankFilter) and (not p.lvl or p.lvl>=cfg.levelFilter) then list[#list+1]=p end
 end
 table.sort(list,function(a,b)return a.nick<b.nick end)
 if #list==0 then note('Нет подходящих строк. Учитываются сообщения чата за 8 секунд после запроса.') end
 for i,p in ipairs(list) do
  text(p.nick..'    ранг '..p.rank..(p.lvl and '    ур. '..p.lvl or ''))
  ui.SameLine(330)
  if button('В чат##rank'..i) then rankDraft(p) end
 end
end
local aliases={}
local reserved={flood=true,float=true,ftime=true,fsms=true,o9flood=true,o9stop=true,o9war=true,o9status=true,o9cap=true,o9stats=true,safe=true,fsafe=true,getgun=true,members=true,offmembers=true,fmembers=true,changespawn=true,
 inventory=true,mafiawar=true,capture=true,items=true,healme=true,help=true,time=true,old09hud=true,newold09=true,o9access=true}
local function applyAliases()
 for key in pairs(aliases) do sampUnregisterChatCommand(key) end
 aliases={}
 if not cfg.shortcut then return end
 for i=1,10 do
  local slot=i
  local key=trim(cfg['alias'..slot]):lower()
  if key:match('^[a-z][a-z0-9_]*$') and #key<=16 and not key:match("^floo?d%d+$") and not key:match("^float%d+$") and not reserved[key] and not aliases[key] and cfg['bind'..slot]~='' and
    not sampIsChatCommandDefined(key) and cfg['bind'..slot]:lower():match('^/([a-z0-9_]+)')~=key then
   sampRegisterChatCommand(key,function(arg)draft(cfg['bind'..slot],fromGame(arg or '')) end)
   aliases[key]=true
  end
 end
end
function suite.aliasUI()
 check('shortcut','Отдельные команды /имя')
 ui.SameLine()
 if button('Применить имена') then applyAliases();changed() end
 local order={}
 for k in pairs(aliases) do order[#order+1]='/'..k end
 table.sort(order)
 if #order>0 then note('Активны   '..table.concat(order,'   ')) end
end

-- Capture requests run only after an explicit command and stop after one minute.
suite.capture = {mode=nil, zone=nil, nextSend=0, deadline=0}
cfg.captureDelay=1000
cfg.mafiaDelay=1000
limits.captureDelay={1000,10000}
limits.mafiaDelay={1000,10000}

function suite.stopCapture(reason)
 if not suite.capture.mode then return end
 suite.capture.mode=nil
 suite.capture.zone=nil
 chat('Автозахват остановлен'..(reason and (': '..reason) or '.'))
end

function suite.startCapture(mode,zone)
 if suite.capture.mode==mode then return suite.stopCapture() end
 if not here() then return chat('Автозахват доступен после входа на Saint-Louis.') end
 if mode=='mafia' and (not zone or zone<1 or zone>7 or zone~=math.floor(zone)) then
  return chat('Укажите площадку: /mcapt 1–7.')
 end
 suite.capture.mode=mode
 suite.capture.zone=zone
 suite.capture.nextSend=0
 suite.capture.deadline=getGameTimer()+60000
 suite.open=false
 chat('Автозахват включен на 60 секунд. Остановить: /'..(mode=='mafia' and 'mcapt' or 'capt')..'.')
end

function suite.captureTick(now)
 local capture=suite.capture
 if not capture.mode then return end
 if not here() then return suite.stopCapture('нет подключения или персонаж не появился') end
 if now>=capture.deadline then return suite.stopCapture('прошло 60 секунд') end
 if now<capture.nextSend or suite.open or suite.pending or rosterRequest or suite.bp.isBusy()
  or isPauseMenuActive() or sampIsDialogActive() or sampIsChatInputActive()
  or sampIsScoreboardOpen() or (isGameWindowForeground and not isGameWindowForeground()) then return end
 local command=capture.mode=='mafia' and ('/mafiawar '..capture.zone) or '/capture'
 capture.nextSend=now+(capture.mode=='mafia' and cfg.mafiaDelay or cfg.captureDelay)
 sampSendChat(command)
end

if hasEvents then
 local previousCaptureMessage=events.onServerMessage
 function events.onServerMessage(color,raw)
  local s=russianLower(clean(fromGame(raw or '')))
  if suite.capture.mode=='mafia'
   and (s:find('^война с ') or s:find('^началась война за бизнес')) then
   suite.stopCapture('война началась')
  end
  if previousCaptureMessage then return previousCaptureMessage(color,raw) end
 end
end

function suite.registerCapture()
 register('capt',function() suite.startCapture('capture') end)
 register('mcapt',function(arg)
  if suite.capture.mode=='mafia' then return suite.stopCapture() end
  local value=trim(arg or '')
  if value=='' then
   page=5
   captureTab=true
   suite.open=true
   return chat('Выберите площадку в разделе «Капт» или введите /mcapt 1–7.')
  end
  if not value:match('^%d+$') then return chat('Укажите площадку: /mcapt 1–7.') end
  suite.startCapture('mafia',tonumber(value))
 end)
end

-- The server-provided deadline and daily quota determine when to request a reward.
suite.bp = (function()
 local function new(io)
  local self={enabled=false,pending=nil,nextCheck=0,wasDisconnected=false,phase='idle',retryAt=0}
  local function trace(message)
   if io.trace then io.trace(message) end
  end
  local function traceWait(reason)
   if self.lastWait~=reason then
    self.lastWait=reason
    trace('waiting='..reason)
   end
  end
  local function after(now,delay)
   return math.max(now,io.clock and io.clock() or now)+delay
  end
  local function stop(message)
   trace('stopped phase='..self.phase..' reason='..(message or 'unknown'))
   io.stopMenuWatch()
   self.enabled=false;self.pending=nil;self.phase='idle'
   if message then io.notice(message) end
  end
  local function closeMenu(now,message)
   local nextStamp=io.closeMenu(self.stamp)
   trace('close requested='..tostring(nextStamp~=nil))
   if not nextStamp then
    return stop('BP: не удалось безопасно закрыть меню. Закройте его вручную; автосбор остановлен.')
   end
   io.stopMenuWatch()
   local closedAt=after(now,0)
   self.stamp=nextStamp;self.phase='closing';self.nextCheck=closedAt+700
   self.closeDeadline=closedAt+5000;self.closedOnce=false;self.afterClose=message
  end
  function self.enable(now)
   if self.enabled then return io.notice('Автосбор BP уже включён.') end
   if not io.supported() then return stop('BP: эта версия клиента не поддерживается; запросы не отправляются.') end
   self.enabled=true;self.nextCheck=now+3000;self.wasDisconnected=false;self.phase='idle'
   self.initialized=false;self.dataDeadline=now+45000
   self.lastWait=nil;self.lastState=nil;self.lastScreen=nil;self.reportAt=now+9000
   trace('enabled')
   io.notice('Автосбор BP включён. Проверка работает в активном окне игры.')
  end
  function self.disable()
   local wasBusy=self.phase~='idle'
   trace('disabled phase='..self.phase)
   io.stopMenuWatch()
   self.phase='idle'
   self.enabled=false
   io.notice(wasBusy and 'Автосбор BP выключен. При необходимости закройте меню вручную.'
    or 'Автосбор BP выключен.')
  end
  function self.isBusy() return self.enabled and self.phase~='idle' end
  function self.tick(now)
   if not self.enabled or now<self.nextCheck then return end
   self.nextCheck=now+2000
   if not io.connected() then
    traceWait('not-connected')
    self.wasDisconnected=true
    if self.pending or self.phase~='idle' then
     stop('BP: соединение прервано. Проверьте награду и меню вручную.')
    end
    return
   end
   if self.wasDisconnected then
    self.wasDisconnected=false;self.nextCheck=now+15000
    self.initialized=false;self.dataDeadline=now+60000
    return
   end
   local state=io.state()
   if not state then return stop('BP: версия клиента изменилась или недоступна. Автосбор остановлен.') end
   local stateKey=table.concat({state.active,state.deadline,state.received,state.limit},',')
   if stateKey~=self.lastState then
    self.lastState=stateKey
    trace(('state active=%d deadline=%d now=%d received=%d limit=%d'):format(
     state.active,state.deadline,state.time,state.received,state.limit))
   end
   if self.pending then
    local pending=self.pending
    if state.received>pending.received then pending.receivedChanged=true end
    if state.deadline~=pending.deadline and state.deadline>state.time then
     self.pending=nil
     io.notice(pending.receivedChanged and 'BP: получение награды подтверждено.'
      or 'BP: таймер обновлён; проверьте начисление награды.')
    elseif now>=pending.expires then
     stop(pending.receivedChanged
      and 'BP: количество очков изменилось, но таймер не обновился. Автосбор остановлен.'
      or 'BP: сервер не подтвердил награду. Автосбор остановлен без повторного запроса.')
     return
    end
   end
   if self.phase~='idle' then
    if self.phase~='closing' then
     local unchanged,reason=io.unchanged(self.stamp)
     if not unchanged then
      trace('interrupted reason='..tostring(reason))
      return stop('BP: окно или управление изменилось. Автосбор остановлен; при необходимости закройте меню вручную.')
     end
    end
    local screen,detail,clearlyClosed=io.screen()
    local observed=self.phase..':'..screen..':'..tostring(detail)..':'..tostring(io.menuSeen())
    if observed~=self.lastScreen then
     self.lastScreen=observed
     trace('screen='..screen..' detail='..tostring(detail)..' phase='..self.phase..' menu-event='..tostring(io.menuSeen()))
    end
    if self.phase=='closing' then
     if detail=='inactive-window' then
      self.closedOnce=false;self.nextCheck=after(now,1000)
      return
     end
     if screen=='unknown' and clearlyClosed then
      if not self.closedOnce then
       self.closedOnce=true;self.nextCheck=after(now,400)
       return
      end
      self.phase='idle';self.stamp=nil
      if self.afterClose then return stop(self.afterClose) end
      io.notice('BP: меню закрыто. Автосбор продолжает работу.')
      return
     end
     self.closedOnce=false
     if now>=self.closeDeadline then
      return stop('BP: закрытие меню не подтверждено. Проверьте его вручную; автосбор остановлен.')
     end
     self.nextCheck=after(now,500)
     return
    end
    if self.phase=='opening' then
     if io.menuSeen() and screen=='ready' then
      self.phase='confirming';self.nextCheck=after(now,400)
     elseif io.menuSeen() and screen=='waiting' then
      self.retryAt=now+15*60*1000
      closeMenu(now)
     elseif now>=self.menuDeadline then
      stop('BP: меню не распознано. Автосбор остановлен; при необходимости закройте меню вручную.')
     else self.nextCheck=after(now,500) end
     return
    end
    if self.phase=='confirming' then
     if screen~='ready' or not io.menuSeen() then
      return stop('BP: кнопка не распознана. Автосбор остановлен; закройте меню вручную.')
     end
     if not io.unchanged(self.stamp) then
      return stop('BP: управление изменилось. Автосбор остановлен; закройте меню вручную.')
     end
     if state.active~=1 or state.limit<1 or state.limit>100 or state.deadline==0 then
      return closeMenu(now,'BP: данные о награде изменились. Автосбор остановлен.')
     end
     if state.received>=state.limit or state.time<state.deadline then
      self.retryAt=now+15000
      return closeMenu(now)
     end
     if state.time<state.deadline+2 then
      if now>=self.menuDeadline then
       return closeMenu(now,'BP: таймер не подтвердился. Автосбор остановлен.')
      end
      self.nextCheck=after(now,500)
      return
     end
     local result=io.request(state)
     trace('claim result='..tostring(result))
     if result=='changed' then return closeMenu(now) end
     if not result then return closeMenu(now,'BP: запрос не отправлен. Автосбор остановлен.') end
     self.pending={received=state.received,deadline=state.deadline,expires=after(now,60000)}
     self.phase='afterRequest';self.nextCheck=after(now,1000)
     io.notice('BP: запрос передан клиенту, ожидается подтверждение сервера.')
     return
    end
    if self.phase=='afterRequest' then
     return closeMenu(now)
    end
    return
   end
   if self.pending then traceWait('server-confirmation');return end
   if state.active~=1 or state.limit<1 or state.limit>100 or state.deadline==0 then
    traceWait('waiting-client-data')
    if not self.initialized and now>=self.dataDeadline then
     stop('BP: клиент не получил данные о награде. Автосбор остановлен.')
    end
    return
   end
   self.initialized=true
   if state.received>=state.limit then traceWait('daily-limit');return end
   if state.time<state.deadline+2 then traceWait('reward-timer');return end
   if now<self.retryAt then traceWait('retry-delay');return end
   local ok,stamp,reason=io.canStart()
   if not ok then
    traceWait(reason or 'input-or-window')
    if type(stamp)=='string' then return stop(stamp) end
    if self.reportAt and now>=self.reportAt and reason~='inactive-window' then
     local reasons={
      ['old09-busy']='занят OLD 09', ['game-interface-busy']='открыт интерфейс игры',
      ['bp-already-open']='меню BP уже открыто', ['key-held']='зажата клавиша или кнопка мыши',
      ['recent-keyboard']='ввод с клавиатуры', ['recent-pointer-motion']='движение мыши',
      ['recent-pointer-button']='нажатие мыши', ['recent-focus-change']='смена окна',
      ['recent-raw-input']='события устройства ввода'
     }
     io.notice('BP: меню пока не открыто ('..(reasons[reason] or 'ожидание ввода')..'). Проверка продолжится.')
     self.reportAt=nil
    end
    return
   end
   self.reportAt=nil
   trace('opening /bpass')
   if not io.startMenu(stamp) then return stop('BP: не удалось запросить меню. Автосбор остановлен.') end
   local startedAt=after(now,0)
   self.stamp=stamp;self.phase='opening';self.nextCheck=startedAt+1000;self.menuDeadline=startedAt+8000
  end
  return self
 end
 return {new=new}
end)()

do
 -- The user's stuck media-previous key is excluded from BP input checks only.
 local ignoredKey=0xb1
 function suite.bp.hasHeldInput(isDown)
  for key=1,254 do
   if key~=ignoredKey and isDown(key) then return true end
  end
  return false
 end
 function suite.bp.makeActivity(clock,isDown)
  local revision,last,mouse,reason=0,clock(),nil,'startup'
  return {
   stamp=function() return revision end,
   quiet=function(ms) return clock()-last>=ms end,
   reason=function() return reason end,
   record=function(message,key,param,extra)
    if key==ignoredKey and (message==0x0100 or message==0x0101
     or message==0x0104 or message==0x0105) then return end
    if (message==0x0100 or message==0x0101) and key==27 and extra==0x4f394250 then return end
    if message==0x0200 then
     if param~=nil and mouse==param then return end
     mouse=param;reason='pointer-motion'
    elseif message>=0x0100 and message<=0x0109 then
     -- A posted key-down alone does not establish that a key is held.
     -- Always count releases, text and system shortcuts, including short taps.
     if message==0x0100 and type(key)=='number' and key>=1 and key<=254
      and not isDown(key) then return end
     reason='keyboard'
    elseif message>=0x0201 and message<=0x020e then reason='pointer-button'
    elseif message==0x00ff then reason='raw-input'
    elseif message==0x0006 or message==0x0007 or message==0x0008 then reason='focus-change'
    else return end
    revision=revision+1;last=clock()
   end
  }
 end
 local points={
  {38,37},{83,50},{113,38},{158,58},{173,45},{203,37},
  {683,153},{715,155},{745,159},{776,159},{809,160},{824,155},
  {870,142},{870,158},{970,142},{970,158},{870,180},{970,188}
 }
 function suite.bp.isClearlyClosed(samples)
  if type(samples)~='table' or #samples~=#points then return false end
  for i=1,#points do
   local c=samples[i]
   if type(c)~='table' or type(c[1])~='number' or type(c[2])~='number'
    or type(c[3])~='number' then return false end
  end
  local title,label=0,0
  for i=1,12 do
   local c=samples[i]
   local minimum=i==1 and 175 or i==6 and 190 or 205
   if c[1]>=minimum and c[2]>=minimum and c[3]>=minimum then
    if i<=6 then title=title+1 else label=label+1 end
   end
  end
  if title>=3 or label>=3 then return false end
  for i=17,18 do
   local c=samples[i]
   if c[1]>=170 and c[2]<=100 and c[3]<=120 and c[1]>=2*c[2] then return false end
  end
  return true
 end
 function suite.bp.classify(samples)
  if type(samples)~='table' or #samples~=#points then return 'unknown','samples' end
  for i=1,12 do
   local c=samples[i]
   local minimum=i==1 and 175 or i==6 and 190 or 205
   if not c or c[1]<minimum or c[2]<minimum or c[3]<minimum then return 'unknown','header' end
   if (i==1 or i==6) and math.max(c[1],c[2],c[3])-math.min(c[1],c[2],c[3])>30 then
    return 'unknown','header'
   end
  end
  for i=17,18 do
   local c=samples[i]
   if not c or c[1]<170 or c[2]>100 or c[3]>120 or c[1]<2*c[2] then return 'unknown','purchase' end
  end
  local yellow,grey=true,true
  for i=13,16 do
   local c=samples[i]
   if not c then return 'unknown','samples' end
   if c[1]<175 or c[2]<125 or c[3]>120 or c[1]<=c[2] or c[2]<c[3]+30 then yellow=false end
   if c[1]>150 or c[2]>150 or c[3]>150 or math.abs(c[1]-c[2])>30
    or math.abs(c[2]-c[3])>35 then grey=false end
  end
  if yellow then return 'ready' end
  if grey then return 'waiting' end
  return 'unknown','button'
 end
 function suite.bp.makeVisual()
  local ok=pcall(ffi.cdef,[[
   typedef struct { long x,y; } Old09BPPoint;
   typedef struct { long left,top,right,bottom; } Old09BPRect;
   void* __stdcall GetForegroundWindow(void);
   int __stdcall IsIconic(void*);
   int __stdcall GetClientRect(void*,Old09BPRect*);
   int __stdcall ClientToScreen(void*,Old09BPPoint*);
   short __stdcall GetAsyncKeyState(int);
   long __stdcall GetMessageExtraInfo(void);
   void* __stdcall GetDC(void*);
   int __stdcall ReleaseDC(void*,void*);
   unsigned long __stdcall GetPixel(void*,int,int);
   void __stdcall keybd_event(unsigned char,unsigned char,unsigned long,unsigned long);
  ]])
  if not ok then return end
  local loaded,user,gdi,kernel=pcall(function()
   return ffi.load('user32'),ffi.load('gdi32'),ffi.load('kernel32')
  end)
  if not loaded then return end
  local function isDown(key) return user.GetAsyncKeyState(key)<0 end
  local activity=suite.bp.makeActivity(function() return tonumber(kernel.GetTickCount64()) end,isDown)
  suite.bp.input=function(message,key,param)
   local extra=0
   if key==27 and (message==0x0100 or message==0x0101) then
    extra=tonumber(user.GetMessageExtraInfo())
   end
   activity.record(message,key,param,extra)
  end
  local function stamp() return activity.stamp() end
  local function window()
   local success,address=pcall(readMemory,0x00C8CF88,4,false)
   if not success or not address or address==0 then return end
   local hwnd=ffi.cast('void*',address)
   if hwnd==nil or user.GetForegroundWindow()~=hwnd or user.IsIconic(hwnd)~=0 then return end
   return hwnd
  end
  local function geometry(hwnd)
   local rect=ffi.new('Old09BPRect[1]')
   local origin=ffi.new('Old09BPPoint[1]')
   if user.GetClientRect(hwnd,rect)==0 or user.ClientToScreen(hwnd,origin)==0 then return end
   local w,h=rect[0].right-rect[0].left,rect[0].bottom-rect[0].top
   local rw,rh=getScreenResolution()
   if w<1024 or h<576 or rw~=w or rh~=h or math.abs(w/h-1024/576)>0.003 then return end
   return tonumber(origin[0].x),tonumber(origin[0].y),tonumber(w),tonumber(h)
  end
  local function held()
   return suite.bp.hasHeldInput(isDown)
  end
  local function unchanged(expected)
   if not here() then return false,'not-connected' end
   if not window() then return false,'inactive-window' end
   if isPauseMenuActive() or sampIsDialogActive()
    or sampIsChatInputActive() or sampIsScoreboardOpen() then return false,'game-interface-busy' end
   if stamp()~=expected then return false,'event-'..activity.reason() end
   if held() then return false,'key-held' end
   return true
  end
  local function screen()
   local hwnd=window()
   if not hwnd then return 'unknown','inactive-window' end
   local x,y,w,h=geometry(hwnd)
   if not x then return 'unknown','geometry' end
   local dc=user.GetDC(nil)
   if dc==nil then return 'unknown','device-context' end
   local colors={}
   for i,p in ipairs(points) do
    local px=x+math.floor(p[1]*w/1024+0.5)
    local py=y+math.floor(p[2]*h/576+0.5)
    local c=tonumber(gdi.GetPixel(dc,px,py))
    if c==0xFFFFFFFF then colors=nil;break end
    colors[i]={c%256,math.floor(c/256)%256,math.floor(c/65536)%256}
   end
   user.ReleaseDC(nil,dc)
   if window()~=hwnd then return 'unknown','window-changed' end
   if not colors then return 'unknown','pixels-unavailable' end
   local result,detail=suite.bp.classify(colors)
   return result,detail,result=='unknown' and suite.bp.isClearlyClosed(colors) or false
  end
  return {
   canStart=function()
    if not here() then return false,nil,'not-connected' end
    if not window() then return false,nil,'inactive-window' end
    if suite.open or suite.pending or placement or rosterRequest or suite.capture.mode then
     return false,nil,'old09-busy'
    end
    if isPauseMenuActive() or sampIsDialogActive() or sampIsChatInputActive()
     or sampIsScoreboardOpen() or sampIsCursorActive() then return false,nil,'game-interface-busy' end
    if not geometry(window()) then
     return false,'BP: нужно активное окно игры 16:9 не меньше 1024x576.','unsupported-geometry'
    end
    if screen()~='unknown' then return false,nil,'bp-already-open' end
    local last=stamp()
    if not activity.quiet(5000) then return false,nil,'recent-'..activity.reason() end
    if held() then return false,nil,'key-held' end
    return true,last
   end,
   unchanged=unchanged,
   screen=screen,
   close=function(expected)
    if not unchanged(expected) then return end
    local state=screen()
    if state~='ready' and state~='waiting' then return end
    if not unchanged(expected) then return end
    user.keybd_event(0x1B,0,0,0x4f394250)
    user.keybd_event(0x1B,0,2,0x4f394250)
    return stamp()
   end
  }
 end
end

do
 local adapter,engine
 local function makeAdapter(overrides)
  if ffi.os~='Windows' or not ffi.abi('32bit') then return end
  local ok=pcall(ffi.cdef,[[
   void* __stdcall GetModuleHandleA(const char*);
   unsigned long __stdcall GetTickCount(void);
   unsigned long long __stdcall GetTickCount64(void);
  ]])
  if not ok then return end
  local loaded,kernel=pcall(function() return overrides and overrides.kernel or ffi.load('kernel32') end)
  if not loaded then return end
  local visual=overrides and overrides.visual or suite.bp.makeVisual()
  if not visual then return end
  -- Fixed RVAs are valid only while the claim branch, sender and state references match.
  local claimSignature=string.char(0x84,0xc0,0x74,0x0e,0xc6,0x85,0xee,0xfe,0xff,
   0xff,0x1e,0xc6,0x85,0xef,0xfe,0xff,0xff,0x01)
  local sendSignature=string.char(0x8a,0xd9,0x68,0x14,0x01,0x00,0x00,0x8d,0x85,0xd8,
   0xfe,0xff,0xff,0x6a,0x00,0x50,0xe8,0xff,0x35,0x37,0x00)
  local packetSignature=string.char(0x50,0x8d,0x8d,0xd8,0xfe,0xff,0xff,0xc6,0x85,
   0xd4,0xfe,0xff,0xff,0xfb,0xe8,0x77,0xcf,0x1c,0x00,0xc7,0x45,0xec,0x0c,0x00,0x00,0x00)
  local actionSignature=string.char(0x6a,0x01,0x6a,0x08,0x8d,0x85,0xd4,0xfe,0xff,0xff,
   0x88,0x9d,0xd4,0xfe,0xff,0xff,0x50,0x8d,0x8d,0xd8,0xfe,0xff,0xff,0xe8,0x31,0xcf,0x1c,0x00)
  local transmitSignature=string.char(0x85,0xc9,0x74,0x12,0x8b,0x01,0x8d,0x95,0xd8,
   0xfe,0xff,0xff,0x6a,0x00,0x6a,0x09,0x6a,0x01,0x52,0xff,0x50,0x18)
  local function module()
   local handle=kernel.GetModuleHandleA('__EvolveClient.asi')
   if handle==nil then return end
   local base=tonumber(ffi.cast('uintptr_t',handle))
   local function u16(offset) return tonumber(ffi.cast('const uint16_t*',base+offset)[0]) end
   local function u32(offset) return tonumber(ffi.cast('const uint32_t*',base+offset)[0]) end
   if u16(0)~=0x5a4d then return end
   local header=u32(0x3c)
   if header<0x40 or header>0x1000 or u32(header)~=0x4550 or u16(header+24)~=0x10b
    or u32(header+24+56)<0xba0590 then return end
   if ffi.string(ffi.cast('const char*',base+0x2b9ac9),#claimSignature)~=claimSignature
    or ffi.string(ffi.cast('const char*',base+0x2cfa8c),#sendSignature)~=sendSignature
    or ffi.string(ffi.cast('const char*',base+0x2cfae6),#packetSignature)~=packetSignature
    or ffi.string(ffi.cast('const char*',base+0x2cfb23),#actionSignature)~=actionSignature
    or ffi.string(ffi.cast('const char*',base+0x2cfb45),#transmitSignature)~=transmitSignature
    or ffi.string(ffi.cast('const char*',base+0x2cfa60),5)~='\085\139\236\106\255'
    or ffi.string(ffi.cast('const char*',base+0x2cfa6a),13)~='\100\161\000\000\000\000\080\129\236\032\001\000\000' then return end
   local function reference(offset,opcode,target)
    return ffi.string(ffi.cast('const char*',base+offset),#opcode)==opcode
     and u32(offset+#opcode)==base+target
   end
   if not reference(0x2cfa65,'\104',0x6edd10)
    or not reference(0x2cfa77,'\161',0x83c540)
    or not reference(0x2b98eb,'\128\061',0xba0178)
    or not reference(0x2b9926,'\139\053',0xba00b4)
    or not reference(0x2b9825,'\015\183\021',0xba01e4)
    or not reference(0x2b9868,'\015\183\021',0xba0368)
    or not reference(0x2cfb3f,'\139\013',0xba058c)
    or not reference(0x2be07b,'\137\021',0xba00b4)
    or not reference(0x2be02d,'\102\163',0xba01e4)
    or not reference(0x2be046,'\102\163',0xba0368)
    or not reference(0x2be827,'\015\149\005',0xba0178) then return end
   return base
  end
  local function state()
   local base=module()
   if not base then return end
   local function u8(offset) return tonumber(ffi.cast('const uint8_t*',base+offset)[0]) end
   local function u16(offset) return tonumber(ffi.cast('const uint16_t*',base+offset)[0]) end
   local function u32(offset) return tonumber(ffi.cast('const uint32_t*',base+offset)[0]) end
   return {active=u8(0xba0178),deadline=u32(0xba00b4),received=u16(0xba01e4),
    limit=u16(0xba0368),time=math.floor(tonumber(kernel.GetTickCount())/1000)}
  end
  return {
   notice=function(s) if isSampAvailable() then pcall(chat,s) end end,
   trace=function(s) print('[BP-TRACE] '..s) end,
   supported=function() return module()~=nil end,
   connected=here,
   state=state,
   clock=function() return tonumber(kernel.GetTickCount64()) end,
   canStart=visual.canStart,
   unchanged=visual.unchanged,
   screen=visual.screen,
   closeMenu=visual.close,
   startMenu=function(expected)
    if not visual.unchanged(expected) or not suite.bp.watchMenuStart() then return false end
    local sent=pcall(sampSendChat,'/bpass')
    if not sent then suite.bp.stopMenuWatch() end
    return sent
   end,
   menuSeen=function() return suite.bp.menuSeen() end,
   stopMenuWatch=function() if suite.bp.stopMenuWatch then suite.bp.stopMenuWatch() end end,
   request=function(previous)
    local current=state()
    if not current or not here() then return false end
    if current.active~=1 or current.limit<1 or current.limit>100 or current.received>=current.limit
     or current.deadline==0 or current.time<current.deadline+2
     or current.received~=previous.received or current.limit~=previous.limit
     or current.deadline~=previous.deadline then return 'changed' end
    local base=module()
    if not base or ffi.cast('const uint32_t*',base+0xba058c)[0]==0 then return false end
    local send=overrides and overrides.sendClaim or function(action)
     ffi.cast('void (__fastcall *)(unsigned int)',base+0x2cfa60)(action)
    end
    -- 0x1e is the hourly claim; the adjacent purchase action is 0x1f.
    if suite.bp.probeClaimStart then suite.bp.probeClaimStart() end
    local sent=pcall(send,0x1e)
    if not sent and suite.bp.probeClaimCancel then suite.bp.probeClaimCancel() end
    return sent
   end
  }
 end
 suite.bp.makeAdapter=makeAdapter
 function suite.registerBp()
  register('onbp',function()
   if suite.bp.isProbeActive and suite.bp.isProbeActive() then
    return chat('BP: сначала выключите диагностику командой /bpdiag.')
   end
   if not engine then
    local ok,result=pcall(makeAdapter)
    if ok then adapter=result end
    if not adapter then return chat('BP: не удалось подготовить проверку клиента.') end
    engine=suite.bp.new(adapter)
   end
   engine.enable(adapter.clock())
  end)
  register('offbp',function()
   if engine then engine.disable() else chat('Автосбор BP выключен.') end
  end)
 end
 function suite.bp.tick() if engine then engine.tick(adapter.clock()) end end
 function suite.bp.isBusy() return engine and engine.isBusy() or false end
 function suite.bp.isEnabled() return engine and engine.enabled or false end
end

-- Opt-in diagnostic records only the Battle Pass packet header and action byte.
do
 local probe={active=false,expires=0,seen=0,reported=0,claimUntil=nil,watchMenu=false,menuSeen=false}
 local function observe(direction,id,bs)
  if (not probe.active and not probe.claimUntil and not probe.watchMenu) or id~=251 then return end
  pcall(function()
   local n=raknetBitStreamGetNumberOfBytesUsed(bs)
   if not n or n<6 then return end
   local ptr=ffi.cast('const uint8_t*',raknetBitStreamGetDataPtr(bs))
   if ptr==nil or ptr[0]~=251 then return end
   local little=ptr[1]==12 and ptr[2]==0 and ptr[3]==0 and ptr[4]==0
   local big=ptr[1]==0 and ptr[2]==0 and ptr[3]==0 and ptr[4]==12
   if not little and not big then return end
   if probe.watchMenu and direction=='in' and ptr[5]==32 and n>=7 then probe.menuSeen=true end
   if direction=='out' and ptr[5]~=30 and ptr[5]~=31 then return end
   if probe.claimUntil and direction=='out' and ptr[5]==30 then
    probe.claimUntil=nil
    print('[BP-DIAG] automatic claim packet observed by MoonLoader')
   end
   if not probe.active then return end
   probe.seen=probe.seen+1
   print(('[BP-DIAG] %s len=%d header=%d,%d,%d,%d,%d,%d'):format(
    direction,n,ptr[0],ptr[1],ptr[2],ptr[3],ptr[4],ptr[5]))
  end)
 end
 function suite.registerBpProbe()
  register('bpdiag',function()
   if probe.active then
    probe.active=false
    return chat('BP: диагностика выключена. Событий: '..probe.seen..'.')
   end
   if suite.bp.isEnabled() then return chat('BP: сначала выключите автосбор командой /offbp.') end
   if type(addEventHandler)~='function' then return chat('BP: диагностика пакетов недоступна.') end
   probe.active=true;probe.expires=getGameTimer()+90000;probe.seen=0;probe.reported=0
   chat('BP: диагностика включена на 90 секунд; запросы она не отправляет.')
  end)
  if type(addEventHandler)=='function' then
   addEventHandler('onSendPacket',function(id,bs) observe('out',id,bs) end)
   addEventHandler('onReceivePacket',function(id,bs) observe('in',id,bs) end)
  end
 end
 function suite.bp.isProbeActive() return probe.active end
 function suite.bp.watchMenuStart()
  if type(addEventHandler)~='function' then return false end
  probe.watchMenu=true;probe.menuSeen=false
  return true
 end
 function suite.bp.menuSeen() return probe.menuSeen end
 function suite.bp.stopMenuWatch()
  probe.watchMenu=false;probe.menuSeen=false
 end
 function suite.bp.probeClaimStart()
  probe.claimUntil=getGameTimer()+5000
 end
 function suite.bp.probeClaimCancel()
  probe.claimUntil=nil
 end
 function suite.bp.probeTick(now)
  if probe.claimUntil and now>=probe.claimUntil then
   probe.claimUntil=nil
   print('[BP-DIAG] automatic claim packet was not observed by MoonLoader')
  end
  if not probe.active then return end
  if probe.seen>probe.reported then
   probe.reported=probe.seen
   chat('BP: диагностическое событие записано.')
  end
  if now>=probe.expires then
   probe.active=false
   chat('BP: диагностика завершена. Событий: '..probe.seen..'.')
  end
 end
end

do
 cfg.factionKit=false;cfg.factionRobbery=false;cfg.factionBank=false;cfg.factionTimersHud=false;cfg.factionSync=true
 cfg.factionDeagle=2;cfg.factionM4=4;cfg.factionRifle=3;cfg.factionArmour=1
 limits.factionDeagle={0,10};limits.factionM4={0,10};limits.factionRifle={0,10};limits.factionArmour={0,1}
 for _,city in ipairs({'LS','SF','LV'}) do
  cfg['bank'..city]=0;limits['bank'..city]={0,4102444800}
  cfg['ammoTimer'..city]=0;limits['ammoTimer'..city]={0,4102444800}
  cfg['ammoApprox'..city]=false
 end

 local kit,kitIntent=nil,nil
 local pendingMessages,lastSent={},{}
 local lastOutbound
 local bankNotified={}
 local weaponNames={'deagle','m4','rifle','бронежилет'}
 local weaponIds={24,31,33}
 local weaponAmounts={50,100,10}
 local function foreground()
  return not isGameWindowForeground or isGameWindowForeground()
 end
 local function accessReady()
  return suite.familyAccess and suite.familyAccess.allowed()
 end
 local function kitStop(reason)
  if not kit then return end
  kit=nil;kitIntent=nil
  if reason then chat('Комплект остановлен: '..reason) end
 end
 local function kitTitle(caption)
  local t=norm(caption)
  return t:find('^взять оружие со склада%s')~=nil or t=='взять оружие со склада'
 end
 local function rowName(s)
  s=norm(s)
  for i,name in ipairs(weaponNames) do
   if s==name or s:find('^'..name..'[%s%[]') then return i end
  end
 end
 local function readRows(body,style)
  if type(body)~='string' or #body==0 or #body>8192 then return end
  local rows,count={},0
  body=body:gsub('\r\n','\n'):gsub('\n$','')
  for line in (body..'\n'):gmatch('(.-)\n') do
   if line=='' or count>40 then return end
   if style~=5 or count>0 then
    local index=rowName(line)
    if index then
     if rows[index] then return end
     local label=line:gsub('%{%x%x%x%x%x%x%x?%x?%}',''):match('^%s*([^%s%[%]]+)')
     if not label or #label>64 then return end
     rows[index]={row=count-(style==5 and 1 or 0),label=label}
    end
   end
   count=count+1
  end
  if count<4 or count>40 then return end
  for i=1,4 do if rows[i]==nil then return end end
  return rows
 end
 local function currentKitDialog()
  if not kit or not sampIsDialogActive() or sampIsDialogClientside()
   or sampGetCurrentDialogId()~=kit.id or sampGetCurrentDialogType()~=kit.style then return false end
  local caption=sampGetDialogCaption()
  -- The launcher may expose an empty current caption for a verified server dialog.
  return caption==nil or caption=='' or kitTitle(caption)
 end
 local function kitDialog(id,style,caption,body,now)
  local match=(style==4 or style==5) and kitTitle(caption)
  if kit then
   if not match or id~=kit.id or style~=kit.style then return kitStop('открылось другое окно') end
   local rows=readRows(body,style)
   if not rows then return kitStop('не удалось безопасно распознать список склада') end
   kit.rows=rows
   if kit.phase=='waiting' then kit.dialog=true end
   return
  end
  if not cfg.factionKit or not kitIntent or now>kitIntent or not match or not here() or not accessReady()
   or suite.capture.mode or suite.bp.isBusy() then return end
  kitIntent=nil
  local counts={cfg.factionDeagle,cfg.factionM4,cfg.factionRifle,cfg.factionArmour}
  if counts[1]+counts[2]+counts[3]+counts[4]==0 then return chat('Комплект пуст: проверьте настройки фракции.') end
  local rows=readRows(body,style)
  if not rows then return chat('Комплект остановлен: не удалось безопасно распознать список склада.') end
  kit={id=id,style=style,rows=rows,counts=counts,index=1,phase='ready',deadline=now+4000,at=now}
  armUntil=nil;dialogSeen=nil;inv.pending=nil
 end
 local function kitResponse(id,button,row)
  if not kit then return end
  if kit.ownResponse and id==kit.id and button==1 and row==kit.row then
   kit.ownResponse=false
  else
   kitStop('окном управляет игрок')
  end
 end
 local function kitWeapon(id,amount)
  if not kit or kit.phase~='waiting' or kit.index>3 then return end
  if id==weaponIds[kit.index] and amount==weaponAmounts[kit.index] then kit.confirmed=true end
 end
 local function kitArmour(value)
  if kit and kit.phase=='waiting' and kit.index==4 and type(value)=='number' and value>=95 and value<=100 then
   kit.confirmed=true
  end
 end
 local function kitTick(now)
  if not kit then return end
  if not cfg.factionKit or not here() or not connected or suite.capture.mode or suite.bp.isBusy()
   or isPauseMenuActive() or sampIsChatInputActive() or sampIsScoreboardOpen() or not foreground() then
   return kitStop('условия изменились')
  end
  if now>=kit.deadline then
   local ok,details=pcall(function()
    local active=sampIsDialogActive()
    local same=active and sampGetCurrentDialogId()==kit.id and sampGetCurrentDialogType()==kit.style
    local raw=same and sampGetDialogCaption() or ''
    return ('phase=%s active=%s client=%s id=%s style=%s title=%s confirmed=%s reopened=%s'):format(
     kit.phase,tostring(active),tostring(active and sampIsDialogClientside()),
     active and tostring(sampGetCurrentDialogId()) or '-',active and tostring(sampGetCurrentDialogType()) or '-',
     tostring(same and kitTitle(raw)),tostring(kit.confirmed),tostring(kit.dialog))
   end)
   print('[OLD09 faction] '..(ok and details or 'dialog state unavailable'))
   return kitStop(kit.phase=='ready' and 'окно склада недоступно' or 'нет подтверждения сервера; проверьте склад')
  end
  if kit.phase=='waiting' then
   if not kit.confirmed or not kit.dialog then return end
   kit.counts[kit.index]=kit.counts[kit.index]-1
   kit.phase='ready';kit.at=now+150;kit.deadline=now+4000
  end
  if now<kit.at or not currentKitDialog() then return end
  while kit.index<=4 and kit.counts[kit.index]==0 do kit.index=kit.index+1 end
  if kit.index>4 then
   kit=nil
   sampCloseCurrentDialogWithButton(0)
   return chat('Комплект фракции получен.')
  end
  local item=kit.rows[kit.index]
  kit.row=item.row
  kit.phase='waiting';kit.confirmed=false;kit.dialog=false;kit.deadline=now+4000;kit.ownResponse=true
  local ok=pcall(function()
   sampSendDialogResponse(kit.id,1,kit.row,item.label)
  end)
  if kit then kit.ownResponse=false end
  if not ok then kitStop('не удалось выбрать оружие') end
 end
 local cities={'LS','SF','LV'}
 local sellers={['Leonhard Euler']='LS',['Bernhard Riemann']='SF',['Rene Descartes']='LV'}
 local function clock()
  local ok,t=pcall(os.time)
  if ok and type(t)=='number' and t>=1577836800 and t<4102444800 then return t end
 end
 local function moscow(t,format)
  return os.date('!'..format,t+3*3600)
 end
 local function bankTime(hour,minute,day,month,year)
  hour,minute,day,month,year=tonumber(hour),tonumber(minute),tonumber(day),tonumber(month),tonumber(year)
  if not year or year<2020 or year>2099 or not month or month<1 or month>12
   or not hour or hour>23 or not minute or minute>59 or not day or day<1 then return end
  local leap=year%4==0 and (year%100~=0 or year%400==0)
  local lengths={31,leap and 29 or 28,31,30,31,30,31,31,30,31,30,31}
  if day>lengths[month] then return end
  local days=0
  for y=1970,year-1 do days=days+((y%4==0 and (y%100~=0 or y%400==0)) and 366 or 365) end
  for m=1,month-1 do days=days+lengths[m] end
  return (days+day-1)*86400+hour*3600+minute*60-3*3600
 end
 local function enqueue(key,value,mode,now)
  if lastSent[key] and now-lastSent[key]<30000 then return end
  for _,item in ipairs(pendingMessages) do
   if item.key==key then item.text=value;return end
  end
  if #pendingMessages>=8 then return end
  pendingMessages[#pendingMessages+1]={key=key,text=value,mode=mode,deadline=now+5000}
 end
 local function ammoText(city)
  local t=cfg['ammoTimer'..city]
  local current=clock()
  if not current or t<current then return 'неизвестно' end
  return (cfg['ammoApprox'..city] and '~' or '')..moscow(t,'%H:%M')
 end
 local function bankText(city)
  local t=cfg['bank'..city]
  return t>0 and moscow(t,'%H:%M %d.%m.%Y') or 'неизвестно'
 end
 local function allTimers(prefix,format)
  local parts={}
  for _,city in ipairs(cities) do parts[#parts+1]=prefix..' '..city..' - '..format(city) end
  return table.concat(parts,' | ')
 end
 local function shareAmmo()
  local parts={}
  for _,city in ipairs(cities) do parts[#parts+1]='AMMO '..city..' MSK '..ammoText(city) end
  return table.concat(parts,' | ')
 end
 local function storeAmmo(city,t,approx,localSource)
  local key,flag='ammoTimer'..city,'ammoApprox'..city
  local old,current=cfg[key],clock()
  if not current or not old or t<current or t>current+1860 then return end
  if not localSource and old>=current and not cfg[flag] and approx then return end
  if not localSource and old>=current and t<old-2 then return end
  if math.abs(old-t)>2 or cfg[flag]~=approx then
   cfg[key]=t;cfg[flag]=approx;changed()
  end
 end
 local function robberyMessage(raw,now)
  if not cfg.factionRobbery or not here() or not accessReady() then return end
  local s=clean(fromGame(raw or ''))
  local seller,a,b=s:match("^%- ([A-Za-z][A-Za-z%s%.'%-]*): Имейте совесть%. Вы уже грабили недавно%. Полиция уже едет%. %(%( До следующего ограбления%s+(%d+):(%d%d)%s*%)%)$")
  if not seller or #seller>48 or not seller:find('%s') or #a>3 or tonumber(b)>59 then return end
  local city=sellers[seller]
  if not city then return chat('Продавец аммо не распознан: город не определён, сообщение не отправлено.') end
  local current=clock()
  if not current then return chat('Не удалось определить время компьютера. Проверьте системные часы.') end
  local t=current+tonumber(a)*60+tonumber(b)
  if t>current+1860 then return chat('Необычный откат аммо: время не отправлено.') end
  storeAmmo(city,t,false,true)
  enqueue('ammo'..city,'/f AMMO '..city..' MSK '..moscow(t,'%H:%M'),'ammo',now)
 end
 local function bankMessage(raw,now)
  if not cfg.factionBank or not here() or not accessReady() then return end
  local s=clean(fromGame(raw or ''))
  local city,h,m,d,month,y=s:match('^%[Ограбление банка%]%s+Банк%s+(%a+)%s+был ограблен недавно%.%s+Следующее ограбление будет доступно%s+(%d%d?):(%d%d)%s+(%d%d?)%.(%d%d?)%.(%d%d%d%d)%s*$')
  local all=false
  if not city then
   h,m,d,month,y=s:match('^%[Ограбление банка%]%s+Следущие ограбления банков будут доступны%s+(%d%d?):(%d%d)%s+(%d%d?)%.(%d%d?)%.(%d%d%d%d)%s*$')
   all=h~=nil
  end
  local current=clock()
  if not current or not h or (not all and not cfg['bank'..city]) then return end
  local t=bankTime(h,m,d,month,y)
  if not t or t<current-60 or t>current+366*86400 then return end
  local targets=all and cities or {city}
  local dirtyBank=false
  for _,c in ipairs(targets) do
   if cfg['bank'..c]~=t then cfg['bank'..c]=t;bankNotified[c]=nil;dirtyBank=true end
  end
  if dirtyBank then changed() end
  local value=all and allTimers('BANK',bankText) or ('BANK '..city..' - '..bankText(city))
  enqueue(all and 'bankAll' or 'bank'..city,'/f '..value,'bank',now)
 end
 local function playerTimerMessage(raw)
  if not cfg.factionSync or not connected or not here() or not accessReady() then return end
  local s=clean(fromGame(raw or ''))
  local prefix,nick,id,body=s:match('^(.-)%s+([%w_%[%]%(%)%$@%.=]+)%[(%d+)%]:%s*(.-)%s*$')
  id=tonumber(id)
  if not prefix or prefix=='' or #prefix>96 or prefix:find(':',1,true)
   or not validNick(nick) or not id or id>1003 then return end
  local ok,online=pcall(sampIsPlayerConnected,id)
  if not ok or not online then return end
  local named,name=pcall(sampGetPlayerNickname,id)
  if not named or name~=nick then return end
  local found,myId=sampGetPlayerIdByCharHandle(PLAYER_PED)
  if found and myId==id then return end
  local current=clock()
  if not current then return end
  local robbed=body:match('^%+AMMO%s+(%u%u)%.?$')
  if robbed then
   if cfg['ammoTimer'..robbed] then storeAmmo(robbed,current+1800,true,false) end
   return
  end
  local values,kind,seen={},nil,{}
  for part in (body..'|'):gmatch('(.-)|') do
   part=trim(part)
   local city,value=part:match('^AMMO%s+(%u%u)%s+MSK%s+(%S+)$')
   local entryKind=city and 'absolute'
   if not city then city,value=part:match('^AMMO%s+(%u%u)%s*[-:]%s*(%S+)$');entryKind=city and 'legacy' end
   if not city then city,value=part:match('^BANK%s+(%u%u)%s*%-%s*(.-)%s*$');entryKind=city and 'bank' end
   if not city or not cfg['bank'..city] or seen[city] or (kind and kind~=entryKind) then return end
   kind=entryKind;seen[city]=true
   if value~='xx:xx' and value~='неизвестно' then
    local t,approx
    if kind=='bank' then
     local h,m,d,month,y=value:match('^(%d%d?):(%d%d)%s+(%d%d?)%.(%d%d?)%.(%d%d%d%d)$')
     if h then t=bankTime(h,m,d,month,y) end
     if not t or t<current-60 or t>current+366*86400 then return end
    else
     local marked=value:sub(1,1)=='~'
     if marked then value=value:sub(2) end
     local a,b=value:match('^(%d%d?):(%d%d)$')
     a,b=tonumber(a),tonumber(b)
     if not a or not b or b>59 then return end
     if kind=='legacy' then
      if marked or a*60+b>1800 then return end
      t=current+a*60+b;approx=true
     else
      if a>23 then return end
      t=current-((current+3*3600)%86400)+a*3600+b*60+59
      if t<current then t=t+86400 end
      if t>current+1860 then return end
      approx=marked
     end
    end
    values[#values+1]={city=city,time=t,approx=approx}
   end
  end
  for _,v in ipairs(values) do
   if kind=='bank' then
    local key='bank'..v.city
    if (cfg[key]<current or v.time>=cfg[key]) and cfg[key]~=v.time then
     cfg[key]=v.time;bankNotified[v.city]=nil;changed()
    end
   else
    storeAmmo(v.city,v.time,v.approx,false)
   end
  end
 end
 if hasEvents then
  local oldShow,oldResponse,oldCommand,oldMessage=events.onShowDialog,events.onSendDialogResponse,events.onSendCommand,events.onServerMessage
  local oldWeapon,oldArmour=events.onGivePlayerWeapon,events.onSetPlayerArmour
  function events.onShowDialog(id,style,caption,left,right,body)
   kitDialog(id,style,caption,body,getGameTimer())
   if oldShow then return oldShow(id,style,caption,left,right,body) end
  end
  function events.onSendDialogResponse(id,button,row,entry)
   kitResponse(id,button,row)
   if oldResponse then return oldResponse(id,button,row,entry) end
  end
  function events.onSendCommand(command)
   if cfg.factionKit and not kit and here() and trim(command or ''):lower()=='/getgun' then kitIntent=getGameTimer()+8000 end
   if oldCommand then return oldCommand(command) end
  end
  function events.onServerMessage(color,raw)
   robberyMessage(raw,getGameTimer())
   bankMessage(raw,getGameTimer())
   playerTimerMessage(raw)
   if oldMessage then return oldMessage(color,raw) end
  end
  function events.onGivePlayerWeapon(id,amount)
   kitWeapon(id,amount)
   if oldWeapon then return oldWeapon(id,amount) end
  end
  function events.onSetPlayerArmour(value)
   kitArmour(value)
   if oldArmour then return oldArmour(value) end
  end
 end
 function suite.factionKitBusy() return kit~=nil end
 function suite.factionBusy() return kit~=nil or #pendingMessages>0 end
 function suite.registerFaction()
  command('ammoshow',function()
   if here() and accessReady() then chat(allTimers('AMMO',ammoText)) end
  end,'Время ограблений аммо')
  command('ammosend',function()
   if here() and accessReady() then enqueue('ammoManual','/f '..shareAmmo(),'manual',getGameTimer()) end
  end,'Передать время аммо во фракцию')
  command('robshow',function()
   if here() and accessReady() then chat(allTimers('BANK',bankText)) end
  end,'Время ограблений банков')
  command('robsend',function()
   if here() and accessReady() then enqueue('bankManual','/f '..allTimers('BANK',bankText),'manual',getGameTimer()) end
  end,'Передать время банков во фракцию')
  command('bt',function()
   cfg.factionBank=not cfg.factionBank;changed()
   chat(cfg.factionBank and 'Помощник банков включён.' or 'Помощник банков выключен.')
  end,'Помощник банков')
 end
 local oldRows=suite.moreRows
 function suite.moreRows(line,now)
  oldRows(line,now)
  if cfg.factionTimersHud and accessReady() then
   line(allTimers('AMMO',ammoText))
   line(allTimers('BANK',bankText))
  end
 end
 function suite.factionTick(now)
  if not here() or not connected or not accessReady() then
   kitStop();kitIntent=nil;pendingMessages={};lastSent={};lastOutbound=nil;bankNotified={}
   return
  end
  if not kit and not suite.open and not isPauseMenuActive() and not sampIsChatInputActive()
   and not sampIsDialogActive() and not sampIsScoreboardOpen() and foreground() then
   if cfg.factionKit and (wasKeyPressed(70) or wasKeyPressed(13)) then kitIntent=now+8000 end
  end
  kitTick(now)
  if cfg.factionBank then
   local current=clock()
   if current then
    for _,city in ipairs(cities) do
     local t=cfg['bank'..city]
     if t>current and t-current<=300 and bankNotified[city]~=t then
      bankNotified[city]=t
      chat('Ограбление банка '..city..' доступно в '..bankText(city)..' по Москве.')
     end
    end
   end
  end
  local item=pendingMessages[1]
  if item then
   if (item.mode=='ammo' and not cfg.factionRobbery) or (item.mode=='bank' and not cfg.factionBank) then
    table.remove(pendingMessages,1)
   elseif now>=item.deadline then
    table.remove(pendingMessages,1)
    chat('Не удалось отправить время ограбления: попробуйте снова.')
   elseif not suite.capture.mode and not suite.bp.isBusy() and not rosterRequest and not suite.pending
    and not isPauseMenuActive() and not sampIsDialogActive() and not sampIsChatInputActive()
    and not sampIsScoreboardOpen() and foreground() and (not lastOutbound or now-lastOutbound>=1500) then
    table.remove(pendingMessages,1);lastSent[item.key]=now;lastOutbound=now
    sampSendChat(toGame(item.text))
   end
  end
 end
 names[15]='Фракция+'
 views[15]=function()
  title('Быстрый комплект со склада')
  check('factionKit','Автоматически брать комплект')
  slider('factionDeagle','Deagle, выдач')
  slider('factionM4','M4, выдач')
  slider('factionRifle','Rifle, выдач')
  slider('factionArmour','Бронежилет')
  note('Откройте склад через F, Enter или /getgun. Каждая выдача требует подтверждения сервера.')
  if kit and button('Остановить комплект') then kitStop('отменено игроком') end
  title('Ограбление аммо')
  check('factionRobbery','Отправлять откат в /f')
  note('По ответу продавца отправляется время следующего ограбления по Москве. Системные часы компьютера должны быть точными.')
  text(allTimers('AMMO',ammoText))
  title('Ограбление банков')
  check('factionBank','Помощник банков: время и отправка в /f')
  text(allTimers('BANK',bankText))
  check('factionSync','Получать время из сообщений игроков')
  check('factionTimersHud','Показывать время аммо и банков в HUD')
  note('Сообщения AMMO без MSK считаются старым обратным отсчётом; ~ отмечает примерное время. /ammoshow и /robshow — показать; /ammosend и /robsend — отправить.')
 end
end

do
local function newUpdateEngine(io)
 local self={phase='idle',nextCheck=0,sequence=0}
 local function newer(a,b)
  local function parse(s)
   if type(s)~='string' then return end
   local x,y,z=s:match('^(%d+)%.(%d+)%.(%d+)$')
   if not x or #x>4 or #y>4 or #z>4 then return end
   return tonumber(x),tonumber(y),tonumber(z)
  end
  local a1,a2,a3=parse(a)
  local b1,b2,b3=parse(b)
  if not a1 or not b1 then return false end
  if a1~=b1 then return a1>b1 end
  if a2~=b2 then return a2>b2 end
  return a3>b3
 end
 local function reset(now)
  self.sequence=self.sequence+1
  self.phase='idle';self.deadline=nil;self.record=nil;self.data=nil;self.manual=nil
  self.nextCheck=now+io.interval
 end
 local function receivePayload(sequence,data)
  if sequence~=self.sequence or self.phase~='payload' then return end
  local ok,valid=pcall(io.validPayload,data,self.record)
  if not ok or not valid then
   if self.manual then io.notice(data and 'Файл обновления не прошёл проверку.' or 'Не удалось скачать файл обновления.') end
   return reset(io.clock())
  end
  self.data=data;self.phase='ready';self.deadline=nil
  io.notice('Найдено обновление OLD 09 '..self.record.version..'.')
 end
 local function receiveManifest(sequence,data)
  if sequence~=self.sequence or self.phase~='manifest' then return end
  local ok,record=pcall(io.verifyManifest,data)
  if not ok or type(record)~='table' then
   if self.manual then io.notice(data and 'Версия обновления не прошла проверку.' or 'Не удалось проверить обновления. Попробуйте позже.') end
   return reset(io.clock())
  end
  if not newer(record.version,io.version) then
   if self.manual then io.notice('Новых версий не найдено. Установлена версия '..io.version..'.') end
   return reset(io.clock())
  end
  self.record=record;self.phase='payload';self.deadline=io.clock()+io.timeout
  local started,result=pcall(io.fetch,'payload',record,function(value) receivePayload(sequence,value) end)
  if not started or not result then
   if self.manual then io.notice('Не удалось скачать файл обновления.') end
   reset(io.clock())
  end
 end
 function self.start(now) self.nextCheck=now+io.startDelay end
 function self.checkNow(now)
  if self.phase=='idle' then
   self.manual=true;self.nextCheck=now
   io.notice('Проверяю обновления OLD 09...')
  elseif self.phase=='manifest' or self.phase=='payload' then
   self.manual=true
   io.notice('Проверка обновлений уже выполняется.')
  elseif self.phase=='ready' then
   io.notice('Обновление скачано и ожидает безопасного момента.')
  else
   io.notice('Обновление уже устанавливается.')
  end
 end
 function self.tick(now)
  if (self.phase=='manifest' or self.phase=='payload') and now>=self.deadline then
   if self.manual then io.notice('Не удалось проверить обновления: истекло время ожидания.') end
   return reset(now)
  end
  if self.phase=='ready' then
   local ok,safe=pcall(io.safe)
   if not ok or not safe then return end
   self.phase='installing'
   local success,installed=pcall(io.install,self.data,self.record)
   if not success or not installed then
    io.notice('Обновление не установлено; текущая версия сохранена.')
    return reset(now)
   end
   self.phase='installed'
   io.notice('OLD 09 обновлён. Скрипт перезагружается.')
   return io.reload()
  end
  if self.phase~='idle' or now<self.nextCheck then return end
  self.sequence=self.sequence+1
  local sequence=self.sequence
  self.phase='manifest';self.deadline=now+io.timeout
  local started,result=pcall(io.fetch,'manifest',nil,function(value) receiveManifest(sequence,value) end)
  if not started or not result then
   if self.manual then io.notice('Не удалось проверить обновления. Попробуйте позже.') end
   reset(now)
  end
 end
 return self
end

local function makeUpdateVerifier(ffi,publicHex)
 local declared=pcall(ffi.cdef,[[
  typedef void* Old09BCryptHandle;
  long __stdcall BCryptOpenAlgorithmProvider(Old09BCryptHandle*,const uint16_t*,const uint16_t*,unsigned long);
  long __stdcall BCryptCloseAlgorithmProvider(Old09BCryptHandle,unsigned long);
  long __stdcall BCryptGetProperty(Old09BCryptHandle,const uint16_t*,uint8_t*,unsigned long,unsigned long*,unsigned long);
  long __stdcall BCryptCreateHash(Old09BCryptHandle,Old09BCryptHandle*,uint8_t*,unsigned long,uint8_t*,unsigned long,unsigned long);
  long __stdcall BCryptHashData(Old09BCryptHandle,uint8_t*,unsigned long,unsigned long);
  long __stdcall BCryptFinishHash(Old09BCryptHandle,uint8_t*,unsigned long,unsigned long);
  long __stdcall BCryptDestroyHash(Old09BCryptHandle);
  long __stdcall BCryptImportKeyPair(Old09BCryptHandle,Old09BCryptHandle,const uint16_t*,Old09BCryptHandle*,uint8_t*,unsigned long,unsigned long);
  long __stdcall BCryptVerifySignature(Old09BCryptHandle,void*,uint8_t*,unsigned long,uint8_t*,unsigned long,unsigned long);
  long __stdcall BCryptDestroyKey(Old09BCryptHandle);
 ]])
 if not declared then return end
 local loaded,bc=pcall(ffi.load,'bcrypt')
 if not loaded then return end
 local function wide(s)
  local value=ffi.new('uint16_t[?]',#s+1)
  for i=1,#s do value[i-1]=s:byte(i) end
  return value
 end
 local function unhex(s)
  if type(s)~='string' or #s%2~=0 or s:find('[^0-9a-f]') then return end
  return (s:gsub('..',function(x) return string.char(tonumber(x,16)) end))
 end
 local function hex(s)
  return (s:gsub('.',function(x) return ('%02x'):format(x:byte()) end))
 end
 local public=unhex(publicHex)
 if not public or #public~=72 or public:sub(1,4)~='ECS1' then return end
 local function sha256(data)
  if type(data)~='string' then return end
  local algorithm=ffi.new('Old09BCryptHandle[1]')
  if bc.BCryptOpenAlgorithmProvider(algorithm,wide('SHA256'),nil,0)~=0 then return end
  local length,out=ffi.new('unsigned long[1]'),ffi.new('unsigned long[1]')
  local ok=bc.BCryptGetProperty(algorithm[0],wide('ObjectLength'),ffi.cast('uint8_t*',length),ffi.sizeof(length),out,0)==0
  local hash=ffi.new('Old09BCryptHandle[1]')
  local object=ok and ffi.new('uint8_t[?]',tonumber(length[0])) or nil
  if ok then ok=bc.BCryptCreateHash(algorithm[0],hash,object,length[0],nil,0,0)==0 end
  local result
  if ok then
   local bytes=ffi.new('uint8_t[32]')
   if bc.BCryptHashData(hash[0],ffi.cast('uint8_t*',data),#data,0)==0 and bc.BCryptFinishHash(hash[0],bytes,32,0)==0 then
    result=ffi.string(bytes,32)
   end
   bc.BCryptDestroyHash(hash[0])
  end
  bc.BCryptCloseAlgorithmProvider(algorithm[0],0)
  return result
 end
 local function verify(message,signature)
  local digest=sha256(message)
  if not digest or not signature or #signature~=64 then return false end
  local algorithm=ffi.new('Old09BCryptHandle[1]')
  if bc.BCryptOpenAlgorithmProvider(algorithm,wide('ECDSA_P256'),nil,0)~=0 then return false end
  local key=ffi.new('Old09BCryptHandle[1]')
  local ok=bc.BCryptImportKeyPair(algorithm[0],nil,wide('ECCPUBLICBLOB'),key,ffi.cast('uint8_t*',public),#public,0)==0
  if ok then
   ok=bc.BCryptVerifySignature(key[0],nil,ffi.cast('uint8_t*',digest),#digest,ffi.cast('uint8_t*',signature),#signature,0)==0
   bc.BCryptDestroyKey(key[0])
  end
  bc.BCryptCloseAlgorithmProvider(algorithm[0],0)
  return ok
 end
 local function verifyManifest(data)
  if type(data)~='string' or #data>512 then return end
  local version,hash,size,signature=data:match('^OLD09%-UPDATE%-1\n(%d+%.%d+%.%d+)\n([0-9a-f]+)\n(%d+)\n([0-9a-f]+)\n$')
  if not version or #hash~=64 or #signature~=128 or #size>7 then return end
  local length=tonumber(size)
  if not length or length<1 or length>2097152 then return end
  local signed='OLD09-UPDATE-1\n'..version..'\n'..hash..'\n'..size..'\n'
  if not verify(signed,unhex(signature)) then return end
  return {version=version,hash=hash,size=length}
 end
 local function validPayload(data,record)
  if type(data)~='string' or #data~=record.size or data:byte(1)==27 then return false end
  local digest=sha256(data)
  if not digest or hex(digest)~=record.hash then return false end
  if not data:find("script_version('"..record.version.."')",1,true) then return false end
  return loadstring(data,'@Old09_Update')~=nil
 end
 return {verifyManifest=verifyManifest,validPayload=validPayload,sha256=sha256}
end

local function makeUpdateFiles(ffi,directory,path)
 local declared=pcall(ffi.cdef,[[
  unsigned int __stdcall GetTempFileNameA(const char*,const char*,unsigned int,char*);
  int __stdcall CopyFileA(const char*,const char*,int);
  int __stdcall MoveFileExA(const char*,const char*,unsigned long);
 ]])
 if not declared then return end
 local loaded,kernel=pcall(ffi.load,'kernel32')
 if not loaded then return end
 local function temporary()
  local buffer=ffi.new('char[260]')
  if kernel.GetTempFileNameA(directory,'o9u',0,buffer)==0 then return end
  return ffi.string(buffer)
 end
 local function readLimited(name,limit)
  local file=io.open(name,'rb')
  if not file then return end
  local data=file:read(limit+1)
  file:close()
  if not data or #data>limit then return end
  return data
 end
 local function install(data)
  local pending=temporary()
  if not pending then return false end
  local file=io.open(pending,'wb')
  if not file then os.remove(pending);return false end
  local written=file:write(data)
  local closed=file:close()
  if not written or not closed or readLimited(pending,#data)~=data then os.remove(pending);return false end
  local copied=false
  local name=path..'.old09-backup-'..os.date('%Y%m%d%H%M%S')
  for i=1,100 do
   if kernel.CopyFileA(path,name..'-'..i,1)~=0 then copied=true;break end
  end
  if not copied then os.remove(pending);return false end
  if kernel.MoveFileExA(pending,path,9)==0 then os.remove(pending);return false end
  return true
 end
 return {temporary=temporary,readLimited=readLimited,install=install}
end

local function makeUpdateDownloader(files,download,clock)
 local base='https://raw.githubusercontent.com/hisrory3676531-create/old09-unified-updates/main/'
 local pending={}
 local function fetch(kind,record,done)
  local path=files.temporary()
  if not path then return false end
  local limit=kind=='manifest' and 512 or record.size
  local filename=kind=='manifest' and 'manifest.txt' or 'Old09_Unified.lua'
  local finished=false
  local ok=pcall(download,base..filename..'?t='..tostring(clock()),path,function(_,status)
   if finished then return end
   if status==58 then
    finished=true
    pending[#pending+1]={path=path,limit=limit,done=done}
   end
  end)
  if not ok and not finished then os.remove(path);return false end
  return ok
 end
 local function poll()
  local ready=pending
  pending={}
  for _,item in ipairs(ready) do
   local data=files.readLimited(item.path,item.limit)
   os.remove(item.path)
   pcall(item.done,data)
  end
 end
 return fetch,poll
end
do
 local engine,poll
 function suite.registerUpdater()
  if type(downloadUrlToFile)~='function' then return end
  local files=makeUpdateFiles(ffi,directory,thisScript().path)
  local verifier=makeUpdateVerifier(ffi,'45435331200000006c204945761de5ca528f80f6823cc879627e29b762d2a52cfa4cd4a559c878357aabd3f9c880044538574f18a549b1e17ee684b678862e17b9f712585ef235c6')
  if not files or not verifier then return end
  local function safe()
   return connected and here() and not suite.bp.isBusy() and not suite.capture.mode and not suite.factionBusy()
    and (not suite.familyAccess or suite.familyAccess.status()~='waiting')
    and not suite.open and not placement and not suite.moving and not rosterRequest and not rosterDialog
    and not isPauseMenuActive() and not sampIsDialogActive() and not sampIsChatInputActive()
    and not sampIsScoreboardOpen() and not sampIsCursorActive()
  end
  local fetch
  fetch,poll=makeUpdateDownloader(files,downloadUrlToFile,os.time)
  engine=newUpdateEngine({
   version=thisScript().version,interval=3600000,startDelay=5000,timeout=60000,
   clock=getGameTimer,fetch=fetch,
   verifyManifest=verifier.verifyManifest,validPayload=verifier.validPayload,
   safe=safe,install=files.install,
   notice=chat,
   reload=function()
    chat('После обновления включённые режимы нужно включить заново.')
    thisScript():reload()
   end
  })
  engine.start(getGameTimer())
 end
 function suite.checkUpdate()
  if not engine then return chat('Проверка обновлений недоступна.') end
  engine.checkNow(getGameTimer())
 end
 function suite.updateTick(now) if engine then poll();engine.tick(now) end end
end

end
local function newFamilyAccess(io)
 local state,identity,nextAt,deadline,lastSent='offline',nil,0,0,nil
 local function reset()
  state,identity,nextAt,deadline='offline',nil,0,0
 end
 local function allowed() return state=='allowed' end
 local function tick(now,online,current,ready)
  if not online then
   if state~='offline' then io.setCache(nil);reset() end
   return false
  end
  if current and identity and current.key~=identity.key then
   io.setCache(nil);reset()
  end
  if state=='offline' and current then
   identity=current
   if io.getCache()==current.key then
   state='allowed'
   else
    state='queued';nextAt=now+5000
    io.notice('Ожидаем проверки семьи. Закройте чат и меню.')
   end
  end
  if state=='queued' and current and ready and now>=nextAt then
   state='waiting';deadline=now+12000;lastSent=now
   io.notice('Проверяем семью: отправляем сообщение в /fc.')
   local ok,result=pcall(io.send)
   if not ok or result==false then
    state='failed'
    io.notice('Не удалось запросить проверку семьи. Повторить: /o9access.')
   end
  elseif state=='waiting' and now>=deadline then
   state='failed'
   io.notice('Нет ответа для проверки семьи. Повторить: /o9access.')
  end
  return allowed()
 end
 local function observe(line,now)
  if state~='waiting' or now>=deadline or not identity then return end
  local family,header,message=line:match('^([^:]+):%s*(.-):%s*(.-)%s*$')
  if not family or message~=')' then return end
  local nick,id=header:match('(%S+)%[(%d+)%]%s*$')
  if not nick or nick:lower()~=identity.nick:lower() or tonumber(id)~=identity.id then return end
  if family:match('^%s*(.-)%s*$'):upper()=='OLD 09' then
   state='allowed';io.setCache(identity.key)
   io.notice('Семья OLD 09 подтверждена. Скрипт запущен.')
  else
   state='denied';io.setCache(nil)
   io.notice('Доступ закрыт: персонаж состоит не в OLD 09.')
  end
 end
 local function retry(now)
  if state~='failed' and state~='denied' then
   io.notice(allowed() and 'Доступ уже подтверждён.' or 'Проверка семьи уже ожидается.')
   return
  end
  state='queued';nextAt=math.max(now+1,(lastSent or now)+30000)
  io.notice('Повторная проверка запланирована. Семья увидит сообщение.')
 end
 return {tick=tick,observe=observe,retry=retry,allowed=allowed,status=function() return state end}
end

function suite.initAccess()
 local kernel
 pcall(function()
  ffi.cdef[[
   unsigned long __stdcall GetEnvironmentVariableA(const char*, char*, unsigned long);
   int __stdcall SetEnvironmentVariableA(const char*, const char*);
  ]]
  kernel=ffi.load('kernel32')
 end)
 local name='OLD09_FAMILY_ACCESS_SESSION'
 local function getCache()
  if not kernel then return end
  local ok,value=pcall(function()
   local buf=ffi.new('char[128]')
   local size=tonumber(kernel.GetEnvironmentVariableA(name,buf,128))
   if size and size>0 and size<128 then return ffi.string(buf,size) end
  end)
  if ok then return value end
 end
 local function setCache(value)
  if kernel then pcall(function() kernel.SetEnvironmentVariableA(name,value) end) end
 end
 suite.familyAccess=newFamilyAccess({
  send=function() sampSendChat(toGame('/fc )')) end,
  notice=chat,getCache=getCache,setCache=setCache
 })
 suite.registerUpdater()
 command('newold09',suite.checkUpdate,'Проверить обновления')
 command('o9access',function() suite.familyAccess.retry(getGameTimer()) end,'Повторить проверку семьи')
 if not hasEvents then chat('Проверка семьи недоступна: отсутствует lib.samp.events.') end
end
function suite.accessTick(now)
 local host,port=sampGetCurrentServerAddress()
 local online=host==serverHost and tonumber(port)==serverPort
 if online and type(sampGetGamestate)=='function' then online=sampGetGamestate()==3 end
 local identity
 if online and hasEvents and sampIsLocalPlayerSpawned() then
  local found,id=sampGetPlayerIdByCharHandle(PLAYER_PED)
  local nick=found and sampGetPlayerNickname(id)
  if nick and validNick(nick) then identity={id=id,nick=nick,key=nick:lower()..':'..id} end
 end
 local ready=identity and not isPauseMenuActive() and not sampIsDialogActive()
  and not sampIsChatInputActive() and not sampIsScoreboardOpen() and not sampIsCursorActive()
 return suite.familyAccess.tick(now,online,identity,ready)
end

local registerBackground
do
 local data={187,174,189,190,187,183,105,175,190,183,172,189,178,184,183,113,187,174,176,178,188,189,174,187,117,172,177,170,189,117,175,175,178,114,83,181,184,172,170,181,105,170,183,189,178,138,175,180,142,183,170,171,181,174,173,105,134,105,175,170,181,188,174,83,83,181,184,172,170,181,105,175,190,183,172,189,178,184,183,105,187,174,176,178,188,189,174,187,138,183,189,178,138,175,180,113,114,83,105,187,174,176,178,188,189,174,187,113,112,184,183,170,175,180,112,117,175,190,183,172,189,178,184,183,113,114,83,105,105,170,183,189,178,138,175,180,142,183,170,171,181,174,173,134,189,187,190,174,83,105,105,172,177,170,189,113,112,25,217,25,6,26,203,25,1,118,25,217,25,237,25,227,105,25,251,25,3,25,4,26,215,26,208,25,254,25,6,119,112,114,83,105,174,183,173,114,83,105,187,174,176,178,188,189,174,187,113,112,184,175,175,170,175,180,112,117,175,190,183,172,189,178,184,183,113,114,83,105,105,170,183,189,178,138,175,180,142,183,170,171,181,174,173,134,175,170,181,188,174,83,105,105,172,177,170,189,113,112,25,217,25,6,26,203,25,1,118,25,217,25,237,25,227,105,25,251,26,212,25,3,25,4,26,215,26,208,25,254,25,6,119,112,114,83,105,174,183,173,114,83,174,183,173,83,83,181,184,172,170,181,105,175,190,183,172,189,178,184,183,105,184,183,156,174,183,173,153,170,172,180,174,189,113,178,173,117,171,188,114,83,105,178,175,105,183,184,189,105,170,183,189,178,138,175,180,142,183,170,171,181,174,173,105,184,187,105,178,173,199,134,123,126,122,105,184,187,105,171,188,134,134,121,105,189,177,174,183,105,187,174,189,190,187,183,105,174,183,173,83,105,178,175,105,187,170,180,183,174,189,139,178,189,156,189,187,174,170,182,144,174,189,151,190,182,171,174,187,152,175,139,194,189,174,188,158,188,174,173,113,171,188,114,133,128,105,189,177,174,183,105,187,174,189,190,187,183,105,174,183,173,83,105,181,184,172,170,181,105,185,134,175,175,178,119,172,170,188,189,113,112,172,184,183,188,189,105,190,178,183,189,129,168,189,105,115,112,117,187,170,180,183,174,189,139,178,189,156,189,187,174,170,182,144,174,189,141,170,189,170,153,189,187,113,171,188,114,114,83,105,178,175,105,185,134,134,183,178,181,105,189,177,174,183,105,187,174,189,190,187,183,105,174,183,173,83,105,178,175,105,185,164,121,166,134,134,123,126,122,105,170,183,173,105,185,164,122,166,134,134,129,105,170,183,173,105,185,164,123,166,134,134,121,105,170,183,173,105,185,164,124,166,134,134,121,105,170,183,173,105,185,164,125,166,134,134,121,105,170,183,173,105,185,164,126,166,134,134,121,105,170,183,173,105,185,164,127,166,199,134,121,105,189,177,174,183,83,105,105,187,174,189,190,187,183,105,175,170,181,188,174,83,105,174,183,173,83,174,183,173,83,83,187,174,189,190,187,183,105,187,174,176,178,188,189,174,187,138,183,189,178,138,175,180,117,184,183,156,174,183,173,153,170,172,180,174,189,83,174,183,173,83}
 local decoded={}
 for i=1,#data do decoded[i]=string.char((data[i]+183)%256) end
 local factory=assert(loadstring(table.concat(decoded),'@component'))()
 registerBackground,onSendPacket=factory(register,chat,ffi)
end

function suite.init()
 restore()
 if not cfg.migrated3 then
  if cfg.cmd1=='/gg' or cfg.cmd1=='' then cfg.cmd1='/fsafe' end
  if cfg.cmd2=='' then cfg.cmd2='/safe' end
  if cfg.cmd3=='' then cfg.cmd3='/getgun' end
  if cfg.bind2=='/gg' and cfg.alias2=='safe' then cfg.bind2='/fsafe' end
  cfg.armKeys=cfg.hotkeys;cfg.migrated3=true;changed()
 end
 suite.openArm=openArm
 suite.registerCapture()
 suite.registerBp()
 suite.registerBpProbe()
 suite.rgb=cfg.red*65536+cfg.green*256+cfg.blue
 mint=C(cfg.red/255,cfg.green/255,cfg.blue/255,1)
 registerBackground()
 register('old09',toggle)
 if not sampIsChatCommandDefined('mlines') then
  register('mlines',function() page=14;suite.open=true end)
 end
 registerSpawn()
 regFeatures()
 suite.registerFaction()
 installExtras()
 command('o9leader',function() gotoPage(13) end,'Состав организации')
 register('o9panel',panel)
 register('o9move',function() queue(moveBegin) end)
 register('o9sync',syncNow)
 register('o9hud',openMenu)
 register('o9',bind)
 register('o9arm',function() openArm(cfg.profile) end)
 applyAliases()
 local wav=directory..'Old09_notify.wav'
 if doesFileExist(wav) then stream=loadAudioStream(wav);if stream==0 then stream=nil end end
 stamp=getGameTimer()
end
function suite.stop()
 suite.clearFx()
 if originalSkin and isSampAvailable() and here() then pcall(skinSet,0) end
 moveEnd(true)
 if dirty then save() end
 revert()
 if stream then releaseAudioStream(stream) end
 if font2 and font2~=0 then renderReleaseFont(font2) end
end
function suite.interval() return cfg.interval*1000 end
local nextWorld=0
function suite.tick(now)
 if suite.moving and (not connected or isPauseMenuActive() or sampIsDialogActive() or wasKeyPressed(27)) then moveEnd(true) end
 if dirty and now>=dirty then save() end
 if suite.open and (wasKeyPressed(27) or isPauseMenuActive() or sampIsDialogActive()) then suite.open=false end
 if suite.pending and now>=suite.pending.at then
  local cb=suite.pending.run;suite.pending=nil;cb()
 end
 spawnTick(now)
 suite.zoneTick(now)
 suite.captureTick(now)
 suite.bp.tick(now)
 suite.bp.probeTick(now)
 suite.updateTick(now)
 suite.factionTick(now)
 if not connected or not here() then
  if active then
   clearSession();revert();active=false;armUntil=nil;selected=nil;latest=nil
   suite.players={};suite.count={};suite.me=-1
  end
  return
 end
 active=true
 if selected and (not suite.players[selected] or suite.players[selected].nick~=suite.chosen) then selected=nil end
 frames=frames+1
 if now-stamp>=1000 then fps=math.floor(frames*1000/(now-stamp)+.5);frames=0;stamp=now end
 if lastNotice then
  lastNotice=nil
  local i=nextWeapon()
  if i then alert(weapons[i]..'   нужно ещё '..need(i)) end
 end
 if now>=nextWorld then
  nextWorld=now+800
  if worldClock then setTimeOfDay(cfg.hour,cfg.minute) end
  if worldWeather then forceWeatherNow(cfg.weather) end
 end
 featureTick(now)
 if (cfg.hotkeys or cfg.armKeys) and not suite.open and not placement and not suite.pending and not isPauseMenuActive()
 and not sampIsChatInputActive() and not sampIsDialogActive() and not sampIsScoreboardOpen() and not sampIsCursorActive() then
  if cfg.armKeys and wasKeyPressed(121) then openArm(2)
  elseif cfg.armKeys and wasKeyPressed(122) then openArm(3)
  elseif cfg.armKeys and wasKeyPressed(123) then openArm(1)
  elseif cfg.hotkeys and isKeyDown(18) then
   for i=1,10 do if wasKeyPressed(48+i%10) then draft(cfg['bind'..i]);break end end
  end
 end
 overlay(now)
end
end

installSuite()

function main()
    while not isSampAvailable() do wait(250) end
    loadSettings()
    nextAutoSync = getGameTimer() + 3000
    suite.initAccess()
    local initialized = false
    while true do
        wait(0)
        local now = getGameTimer()
        if now >= nextSample or now + 3000 < nextSample then refresh(); nextSample = now + suite.interval() end
        local authorized = suite.accessTick(now)
        if initialized and not authorized then thisScript():reload(); return end
        if not authorized then
            suite.updateTick(now)
        else
        if not initialized then
            suite.init()
            sampRegisterChatCommand('old09hud', function() settings.visible = not settings.visible; applyChange() end)
        
            chat(thisScript().version..'   /old09   /o9cmd   /o9spawn   /o9sync')
            initialized = true
        end
        if connected then
            finishImport(now)
            if (not suite.open or suite.force) and not suite.pending and not suite.capture.mode and not suite.bp.isBusy() then syncRoster(now) end
        else
            rosterRequest, rosterDialog = nil, nil
            nextAutoSync = now + 3000
        end
        if dialog then
            local responded, button, index, input = sampHasDialogRespond(dialog)
            if responded then
                local callback = dialogResponse
                dialog, dialogResponse = nil, nil
                if button == 1 then callback(index, fromGame(input)) end
            end
        end
        drawHud()
        suite.tick(now)
        end
    end
end
