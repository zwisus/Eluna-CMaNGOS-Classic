--
-- BuffExtend —— 指定增益延长到 120 分钟
--
-- 启动时一次性把候选法术 ID 读进内存，之后只做本地判断，不再查库。
--
-- 修复要点：
--   * 永久光环（duration = -1）必须跳过，否则会被当成「快过期」刷成 120 分钟
--   * 只在 world 状态加载（WorldDBQuery 在 map 状态不存在）
--   * 5 秒一轮，30 分钟的阈值不需要更细的精度
--

local CFG = {
    -- spell_template.SpellName
    spells = {
        ["Battle Shout"]    = true,
        ["Thorns"]          = true,
        ["Mark of the Wild"] = true,
    },
    duration    = 120 * 60 * 1000,   -- 目标时长
    refreshWhen = 30 * 60 * 1000,    -- 剩余低于此值时刷新
    interval    = 5000,              -- 检查间隔
}

local M = {}

M.SpellCache = {}   -- [spellName] = { spellId, ... }

--- 启动加载（只在 world 状态执行一次）
function M.Load()
    if not WorldDBQuery then
        return false
    end

    local names = {}
    for name in pairs(CFG.spells) do
        names[#names + 1] = "'" .. string.gsub(name, "'", "''") .. "'"
    end

    if #names == 0 then
        return false
    end

    local sql = "SELECT Id, SpellName FROM spell_template WHERE SpellName IN ("
        .. table.concat(names, ",") .. ")"

    local query = WorldDBQuery(sql)
    if not query then
        print("[BuffExtend] 查询失败")
        return false
    end

    local total = 0
    repeat
        local spellId = query:GetUInt32(0)
        local spellName = query:GetString(1)
        if spellId and spellId > 0 and spellName and CFG.spells[spellName] then
            local list = M.SpellCache[spellName]
            if not list then
                list = {}
                M.SpellCache[spellName] = list
            end
            list[#list + 1] = spellId
            total = total + 1
        end
    until not query:NextRow()

    print(string.format("[BuffExtend] 已载入 %d 个法术，覆盖 %d 组增益",
        total, M.Count()))

    return total > 0
end

--- 已载入的增益组数
function M.Count()
    local n = 0
    for _ in pairs(M.SpellCache) do
        n = n + 1
    end
    return n
end

--- 把某个光环的时长拉满
local function extend(aura)
    if not aura then
        return
    end

    local remain = aura:GetDuration()

    -- -1 / 0 / nil 都代表「不是有限的临时光环」，不动
    if not remain or remain <= 0 then
        return
    end

    -- 还早，不用管
    if remain >= CFG.refreshWhen then
        return
    end

    aura:SetMaxDuration(CFG.duration)
    aura:SetDuration(CFG.duration)
end

--- tick 回调
function M.Update(player)
    if not player then
        return
    end

    for _, spellIds in pairs(M.SpellCache) do
        for i = 1, #spellIds do
            local spellId = spellIds[i]
            if player:HasAura(spellId) then
                extend(player:GetAura(spellId))
                break            -- 同一组只处理命中的那一级
            end
        end
    end
end

-- 启动即加载
M.Load()

-- 只在 world 状态注册 tick（map 状态没有 GetPlayersInWorld，tick 也不在那里跑）
local isWorld = pcall(GetPlayersInWorld)

if isWorld then
    local registered = false
    local function tryRegister()
        if registered or not PlayerTick then
            return false
        end
        PlayerTick.Register(M.Update, CFG.interval)
        registered = true
        return true
    end

    if not tryRegister() then
        local EV_WAIT = events and events.server and events.server.on_world_update
        if EV_WAIT then
            RegisterServerEvent(EV_WAIT, function()
                tryRegister()
            end)
        end
    end
end

_G.BuffExtend = M
return M
