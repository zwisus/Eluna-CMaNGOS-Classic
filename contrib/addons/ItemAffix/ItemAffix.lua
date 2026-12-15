--
-- ItemAffix client addon (WoW 1.12 / Lua 5.0 compatible)
--
-- 配合服务端 lua_scripts/item/affix.lua：
--   * 物品的自定义数据（词条 id）存在物品链接第 4 段（suffixFactor）或服务端实例上
--   * 插件 hook GameTooltip 的 SetBagItem / SetInventoryItem / SetHyperlink，
--     通过隐藏 SAY 消息 "#IAF#..." 向服务端查询词条文本（服务端拦截，不会进聊天框），
--     服务端用 SendAddonMessage 回包，插件在 tooltip 末尾追加绿色词条行和 [ID:xxx]
--   * 命令：/iaf              帮助与状态
--           /iaf set <id>     给当前悬停的物品设置词条 id（背包/自己装备）
--           /iaf clear        清除当前悬停物品的词条
--           /iaf reload       清空本地缓存
--

local PREFIX = "IAF"
local QUERY_PREFIX = "#IAF#"
local SEND_INTERVAL = 0.25
local CTX_TTL = 20
local DEBUG = false

local function dprint(text)
    if DEBUG then
        if DEFAULT_CHAT_FRAME then
            DEFAULT_CHAT_FRAME:AddMessage("|cff888888[IAF dbg]|r " .. tostring(text))
        end
    end
end

local affixCache = {}    -- id -> { lines = { ... } } 或 false（无词条/未知）
local ctxCache = {}      -- ctxKey -> { id = number, time = number }
local pending = {}       -- token -> { ctxKey, gen, got = {}, count = 0, total = nil, id = nil }
local pendingByCtx = {}  -- ctxKey -> token
local tokenSeq = 0

local currentCtx = nil   -- { key, kind, payload, gen, ... }
local currentGen = 0
local appliedGen = -1

local sendQueue = {}
local lastSend = 0

local function split(str, sep)
    local t = {}
    local pos = 1
    local len = string.len(str)
    while pos <= len do
        local s = string.find(str, sep, pos, true)
        if not s then
            table.insert(t, string.sub(str, pos))
            break
        end
        table.insert(t, string.sub(str, pos, s - 1))
        pos = s + string.len(sep)
    end
    return t
end

local function addonPrint(text)
    if DEFAULT_CHAT_FRAME then
        DEFAULT_CHAT_FRAME:AddMessage("|cff00ff00[ItemAffix]|r " .. tostring(text))
    end
end

local function enqueue(payload)
    table.insert(sendQueue, payload)
end

local function sendNow(payload)
    SendChatMessage(QUERY_PREFIX .. payload, "SAY")
end

local function parseLinkId(link)
    if not link then return 0 end
    local p = string.find(link, "|Hitem:", 1, true)
    if not p then return 0 end
    local rest = string.sub(link, p + 7)
    local q = string.find(rest, "|h", 1, true)
    if q then rest = string.sub(rest, 1, q - 1) end
    local parts = split(rest, ":")
    return tonumber(parts[4]) or 0
end

local function applyAffix(id, entry, gen)
    if not entry or not entry.lines then return end
    if gen and gen == appliedGen then return end
    if not GameTooltip or not GameTooltip:IsVisible() then return end
    local lines = entry.lines
    local n = table.getn(lines)
    if n == 0 then return end

    local baseLines = GameTooltip:NumLines()
    local h0 = GameTooltip:GetHeight()
    local addedH = 0
    for i = 1, n do
        -- 文本由服务端按词条拼好，每个词条最后一行已自带 [ID:xxx]
        GameTooltip:AddLine(lines[i], 0, 1, 0)
        local fs = getglobal("GameTooltipTextLeft" .. (baseLines + i))
        if fs then
            addedH = addedH + (fs:GetHeight() or 0)
        end
    end

    -- 1.12 的 GameTooltip 不会因为 Lua AddLine 自动扩宽/扩高，按实际内容重算，避免文字溢出边框
    local maxw = 0
    for i = 1, GameTooltip:NumLines() do
        local fs = getglobal("GameTooltipTextLeft" .. i)
        if fs then
            local w = fs:GetWidth() or 0
            if w > maxw then maxw = w end
        end
    end
    if maxw > 0 then
        GameTooltip:SetWidth(maxw + 20)
    end
    if addedH > 0 and GameTooltip:GetHeight() < h0 + addedH then
        GameTooltip:SetHeight(h0 + addedH)
    end

    appliedGen = gen or currentGen
end

local function finishPending(token)
    local p = pending[token]
    if not p then return end
    pending[token] = nil
    if p.ctxKey and pendingByCtx[p.ctxKey] == token then
        pendingByCtx[p.ctxKey] = nil
    end

    local id = p.id or 0
    local lines = nil
    if id > 0 and p.total and p.total > 0 and p.count >= p.total then
        lines = {}
        for i = 1, p.total do
            lines[i] = p.got[i] or ""
        end
        affixCache[id] = { lines = lines }
    elseif id > 0 and affixCache[id] == nil then
        affixCache[id] = false
    end

    if p.ctxKey then
        if id > 0 then
            ctxCache[p.ctxKey] = { id = id, time = GetTime() }
        else
            -- 无词条不缓存：物品移动/换装/刚设置词条后再次悬停能立刻重新查询
            ctxCache[p.ctxKey] = nil
        end
    end

    dprint(string.format("reply token=%s ctx=%s id=%s", tostring(token), tostring(p.ctxKey), tostring(id)))

    if p.ctxKey and currentCtx and currentCtx.key == p.ctxKey and GameTooltip and GameTooltip:IsVisible() then
        if id > 0 and affixCache[id] then
            applyAffix(id, affixCache[id], currentGen)
        end
    end
end

local function resolveCtx(ctxKey, payload, gen)
    -- 1) 上下文缓存
    local c = ctxCache[ctxKey]
    if c then
        if GetTime() - c.time <= CTX_TTL then
            if c.id <= 0 then return end
            local entry = affixCache[c.id]
            if entry ~= nil then
                if entry then applyAffix(c.id, entry, gen) end
                return
            end
            -- 已知 id 但文本没缓存：按 id 查询
            payload = "I;" .. tostring(c.id)
        else
            ctxCache[ctxKey] = nil
        end
    end

    -- 2) 已有相同上下文的请求在途
    if pendingByCtx[ctxKey] then return end

    -- 3) 入队请求
    tokenSeq = tokenSeq + 1
    local token = tokenSeq
    pending[token] = { ctxKey = ctxKey, gen = gen, got = {}, count = 0 }
    pendingByCtx[ctxKey] = token
    enqueue(string.format("Q;%d;%s", token, payload))
end

local function beginCtx(ctxKey, kind, payload, info)
    currentGen = currentGen + 1
    local gen = currentGen
    currentCtx = { key = ctxKey, kind = kind, payload = payload, gen = gen }
    if info then
        for k, v in pairs(info) do
            currentCtx[k] = v
        end
    end
    appliedGen = -1

    -- 链接直接带 id 且文本已缓存时立刻显示
    if kind == "link" and info and info.id and info.id > 0 then
        local entry = affixCache[info.id]
        if entry ~= nil then
            if entry then applyAffix(info.id, entry, gen) end
            return
        end
    end

    resolveCtx(ctxKey, payload, gen)
end

local function onAddonMessage(msg)
    if not msg then return end
    local parts = split(msg, ";")
    local tag = parts[1]
    if tag == "A" then
        local token = tonumber(parts[2])
        local id = tonumber(parts[3])
        local idx = tonumber(parts[4])
        local total = tonumber(parts[5])
        local text = parts[6] or ""
        if table.getn(parts) > 6 then
            local t = {}
            for i = 6, table.getn(parts) do
                table.insert(t, parts[i])
            end
            text = table.concat(t, ";")
        end
        if not token or not id or not idx or not total then return end
        local p = pending[token]
        if not p then return end
        p.id = id
        p.total = total
        if p.got[idx] == nil then
            p.count = p.count + 1
        end
        p.got[idx] = text
        if p.total > 0 and p.count >= p.total then
            finishPending(token)
        end
    elseif tag == "N" then
        local token = tonumber(parts[2])
        local id = tonumber(parts[3]) or 0
        if not token then return end
        local p = pending[token]
        if not p then return end
        p.id = id
        p.total = 0
        finishPending(token)
    elseif tag == "K" then
        ctxCache = {}
        dprint("K -> ctxCache cleared")
    end
end

-- ============ GameTooltip hooks ============

local function onBagItem(bag, slot)
    if bag == nil or slot == nil then return end
    dprint("SetBagItem bag=" .. tostring(bag) .. " slot=" .. tostring(slot))
    local key = "S:" .. tostring(bag) .. ":" .. tostring(slot)
    beginCtx(key, "bag", "S;" .. tostring(bag) .. ";" .. tostring(slot), { bag = bag, slot = slot })
end

local function onInventoryItem(unit, slot)
    if unit == nil or slot == nil then return end
    local pname = UnitName("player")
    local uname = UnitName(unit)
    dprint("SetInventoryItem unit=" .. tostring(unit) .. " uname=" .. tostring(uname) .. " slot=" .. tostring(slot))
    if unit == "player" or (uname and pname and uname == pname) then
        local key = "E:" .. tostring(slot)
        beginCtx(key, "equip", "E;" .. tostring(slot), { slot = slot })
    else
        if not uname or uname == "" then return end
        local key = "U:" .. uname .. ":" .. tostring(slot)
        beginCtx(key, "unit", "U;" .. uname .. ";" .. tostring(slot), { unit = unit, name = uname, slot = slot })
    end
end

local function onHyperlink(link)
    if not link then return end
    local id = parseLinkId(link)
    if id <= 0 then return end
    local key = "L:" .. link
    beginCtx(key, "link", "I;" .. tostring(id), { link = link, id = id })
end

local origSetBagItem = GameTooltip.SetBagItem
if origSetBagItem then
    GameTooltip.SetBagItem = function(self, bag, slot)
        local r = origSetBagItem(self, bag, slot)
        local ok, err = pcall(onBagItem, bag, slot)
        if not ok then addonPrint("error: " .. tostring(err)) end
        return r
    end
end

local origSetInventoryItem = GameTooltip.SetInventoryItem
if origSetInventoryItem then
    GameTooltip.SetInventoryItem = function(self, unit, slot)
        local r = origSetInventoryItem(self, unit, slot)
        local ok, err = pcall(onInventoryItem, unit, slot)
        if not ok then addonPrint("error: " .. tostring(err)) end
        return r
    end
end

local origSetHyperlink = GameTooltip.SetHyperlink
if origSetHyperlink then
    GameTooltip.SetHyperlink = function(self, link)
        local r = origSetHyperlink(self, link)
        local ok, err = pcall(onHyperlink, link)
        if not ok then addonPrint("error: " .. tostring(err)) end
        return r
    end
end

-- ============ Events ============

local frame = CreateFrame("Frame", "ItemAffixFrame")
frame:RegisterEvent("CHAT_MSG_ADDON")
frame:RegisterEvent("BAG_UPDATE")
frame:RegisterEvent("UNIT_INVENTORY_CHANGED")
frame:RegisterEvent("PLAYER_ENTERING_WORLD")
frame:SetScript("OnEvent", function()
    local ev = event
    if ev == "CHAT_MSG_ADDON" then
        if arg1 == PREFIX then
            local ok, err = pcall(onAddonMessage, arg2)
            if not ok then addonPrint("onAddonMessage error: " .. tostring(err)) end
        end
    elseif ev == "BAG_UPDATE" or ev == "UNIT_INVENTORY_CHANGED" or ev == "PLAYER_ENTERING_WORLD" then
        ctxCache = {}
    end
end)

local pump = CreateFrame("Frame", "ItemAffixPump")
pump:SetScript("OnUpdate", function()
    if table.getn(sendQueue) == 0 then return end
    local now = GetTime()
    if now - lastSend < SEND_INTERVAL then return end
    lastSend = now
    local payload = sendQueue[1]
    table.remove(sendQueue, 1)
    SendChatMessage(QUERY_PREFIX .. payload, "SAY")
end)

-- ============ Slash commands ============

SLASH_ITEM_AFFIX1 = "/iaf"
SlashCmdList["ITEM_AFFIX"] = function(msg)
    local _, _, cmd, arg = string.find(msg or "", "^%s*(%S*)%s*(%S*)")
    cmd = string.lower(cmd or "")
    arg = arg or ""
    if cmd == "" or cmd == "help" then
        addonPrint("用法：/iaf add <id>（悬停背包/装备物品后追加词条，保留已有词条）")
        addonPrint("      /iaf remove <id>（移除一个词条）")
        addonPrint("      /iaf set <id>（替换为单个词条，清掉其它词条）")
        addonPrint("      /iaf clear（清空全部词条）")
        addonPrint("      /iaf reload（清空本地缓存） /iaf debug（调试输出开关）")
        if currentCtx then
            addonPrint("当前上下文：" .. tostring(currentCtx.key))
        end
    elseif cmd == "reload" then
        affixCache = {}
        ctxCache = {}
        pending = {}
        pendingByCtx = {}
        addonPrint("缓存已清空")
    elseif cmd == "debug" then
        DEBUG = not DEBUG
        addonPrint("调试输出：" .. (DEBUG and "开" or "关"))
    elseif cmd == "set" or cmd == "add" or cmd == "remove" or cmd == "clear" then
        local id = 0
        if cmd ~= "clear" then
            id = tonumber(arg)
            if not id or id <= 0 then
                addonPrint("用法：/iaf " .. cmd .. " <正整数id>")
                return
            end
        end
        if not currentCtx then
            addonPrint("请先把鼠标移到要修改的物品上")
            return
        end
        if currentCtx.kind == "bag" then
            local bag, slot = tostring(currentCtx.bag), tostring(currentCtx.slot)
            if cmd == "set" then
                sendNow(string.format("SET;0;%s;%s;%d", bag, slot, id))
            elseif cmd == "add" then
                sendNow(string.format("ADD;0;%s;%s;%d", bag, slot, id))
            elseif cmd == "remove" then
                sendNow(string.format("REM;0;%s;%s;%d", bag, slot, id))
            else
                sendNow(string.format("CLR;0;%s;%s", bag, slot))
            end
            ctxCache = {}
            addonPrint("已发送，请移开鼠标再悬停查看效果")
        elseif currentCtx.kind == "equip" then
            local slot = tostring(currentCtx.slot)
            if cmd == "set" then
                sendNow(string.format("SETE;0;%s;%d", slot, id))
            elseif cmd == "add" then
                sendNow(string.format("ADDE;0;%s;%d", slot, id))
            elseif cmd == "remove" then
                sendNow(string.format("REME;0;%s;%d", slot, id))
            else
                sendNow(string.format("CLRE;0;%s", slot))
            end
            ctxCache = {}
            addonPrint("已发送，请移开鼠标再悬停查看效果")
        else
            addonPrint("只支持修改背包或自己装备上的物品（请悬停在自己物品上）")
        end
    else
        addonPrint("未知命令：" .. cmd .. "，输入 /iaf 查看帮助")
    end
end
