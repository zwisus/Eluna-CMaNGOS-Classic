--
-- Paladin —— 圣骑士技能自动化
--
-- 功能一 · 自动圣印
--   * 身上没有任何圣印 buff 时，自动补一个圣印
--   * 已学会命令圣印 → 用命令圣印；否则用正义圣印
--   * 一律取「已学会的最高等级」
--   * 审判消耗掉圣印后会自动补回来（原版手感差的根源就在这里）
--   * 自己上的圣印快到期时提前续，不会出现空窗
--   * 玩家手动换的别的圣印（智慧/光明/公正…）一律不碰
--
-- 功能二 · 审判附带十字军审判
--   * 玩家施放审判（20271）时，对同一目标追加一发十字军审判
--   * 等级由玩家「已学会的最高等级十字军圣印」决定，没学十字军圣印则整段跳过
--   * 十字军审判是独立减益（目标受到的神圣伤害提高），与审判本身互不影响
--
-- 功能三 · 圣印光环时长
--   * 任意圣印光环剩余不足 1 分钟，直接拉到 30 分钟（原版圣印只有 30 秒）
--   * 用的是 Aura API：aura:SetMaxDuration() / aura:SetDuration()，
--     和 aura/buff_extend.lua 同一套写法
--   * 手动上的圣印也照拉，不只是自动上的那个
--
-- 功能四 · 自动补学自定义技能 50000（十字军打击）
--   * 圣骑士登录时若没有该技能，自动学习；脚本重载后对在线玩家也会补
--   * 已有技能则完全不动，不覆盖玩家自行学会的等级/状态
--
-- 施放方式（全部被动施放，triggered = true）：
--   Eluna 的 CastSpell(target, spell, true) 走 TRIGGERED_OLD_TRIGGERED，
--   它在 Spell.cpp:470-475 打开 m_ignoreGCD / m_ignoreCosts / m_ignoreCooldowns /
--   m_ignoreConcurrentCasts / m_ignoreCasterAuraState，
--   并且 Spell.cpp:5130 的下马判断带 !m_IsTriggeredSpell。
--   所以被动施放：不吃 GCD、不耗蓝、不进冷却、不打断读条、不下马、不受职业限制。
--
-- 为什么用 tick 而不是 on_spell_cast 来补圣印：
--   圣印被审判消耗、被驱散、到期消失，来源太多；
--   与其挂一堆钩子，不如 500ms 检查一次「有没有圣印」，简单且不会漏。
--

local CLASS_PALADIN = 2

local CFG = {
    interval       = 500,        -- 自动圣印检查间隔（ms）
    sealDuration   = 30 * 60 * 1000,   -- 圣印光环拉到 30 分钟
    sealRefresh    = 60 * 1000,        -- 剩余不足 1 分钟就拉
    refreshBefore  = 5000,       -- 兜底：若时长拉不动，剩余不足 5 秒就重施一次圣印
    judgementSpell = 20271,      -- 审判（玩家按键施放的那一个）
    grantSpell     = 50000,      -- 登录时自动补学的自定义技能（十字军打击）
    debug          = false,      -- 调试日志开关
}

-- 圣印候选表：高等级在前，取第一个「已学会」的
-- 正义圣印 R1 在库里有两个版本，威力完全一样（EffectBasePoints1 都是 107）：
--   20154  playercreateinfo_spell 给新建角色发的那个
--   21084  核心注释里叫 "Rank 1.5"，spell_chain 里 20287(R2).prev 指向它
-- 两者都靠核心 UnitAuraProcHandler.cpp 平砍 proc 出伤害（20154→25742，21084→25741，
-- 这两个伤害法术逐字段完全一致，所以伤害没有区别）。
-- 区别只在第三效果（审判指向）：原本 20154 的 Effect3 是空的，审判会取到 0
-- 从而 CastSpell(target, 0) 报 unknown spell id 0。已补全为和 21084 一致的
-- Effect3=APPLY_AURA / ApplyAuraName3=DUMMY / EffectBasePoints3=20186 → 审判 20187。
-- 现在两个版本完全等价，这里保留 21084 在前只是历史顺序，谁在前都行。
local SEAL_RIGHTEOUSNESS = { 20293, 20292, 20291, 20290, 20289, 20288, 20287, 21084, 20154 }
local SEAL_COMMAND       = { 20920, 20919, 20918, 20915, 20375 }
local SEAL_CRUSADER      = { 20308, 20307, 20306, 20305, 20162, 21082 }

-- 其余圣印，只用于「身上是否已有任何圣印」的判定，不会被自动施放
local SEAL_JUSTICE = { 20164 }
local SEAL_LIGHT   = { 20349, 20348, 20347, 20165 }
local SEAL_WISDOM  = { 20357, 20356, 20166 }

-- 十字军圣印等级 → 对应的十字军审判
-- 直接取自 spell_template：审判 = EffectBasePoints3 + 1（对应核心的 CalculateSimpleValue）
--   21082 EffectBasePoints3=21182 → 21183
--   20162 20187 → 20188
--   20305 20299 → 20300
--   20306 20300 → 20301
--   20307 20301 → 20302
--   20308 20302 → 20303
local JUDGEMENT_OF_CRUSADER = {
    [21082] = 21183,   -- 圣印 R1 → 审判 R1
    [20162] = 20188,   -- R2
    [20305] = 20300,   -- R3
    [20306] = 20301,   -- R4
    [20307] = 20302,   -- R5
    [20308] = 20303,   -- R6
}

local M = {}

-- 「任何圣印」扁平表：6 种圣印的全部等级
M.ANY_SEAL = {}
local function collect(list)
    for i = 1, #list do
        M.ANY_SEAL[#M.ANY_SEAL + 1] = list[i]
    end
end
collect(SEAL_RIGHTEOUSNESS)
collect(SEAL_COMMAND)
collect(SEAL_CRUSADER)
collect(SEAL_JUSTICE)
collect(SEAL_LIGHT)
collect(SEAL_WISDOM)

M.CFG = CFG
M.SEAL_COMMAND = SEAL_COMMAND
M.SEAL_RIGHTEOUSNESS = SEAL_RIGHTEOUSNESS
M.SEAL_CRUSADER = SEAL_CRUSADER

local lastSeal = {}    -- [guidLow] = 本模块给这个玩家上的圣印 id
local lastCastAt = {}  -- [guidLow] = 上次施放圣印的时间（秒），防重入

--- 从候选表里取第一个已学会的法术
-- @param player Player
-- @param list table 高等级在前
-- @return number|nil spellId
local function highestKnown(player, list)
    for i = 1, #list do
        if player:HasSpell(list[i]) then
            return list[i]
        end
    end
    return nil
end

--- 身上已有的圣印
-- @return number|nil 圣印 spellId
local function activeSeal(player)
    local seals = M.ANY_SEAL
    for i = 1, #seals do
        if player:HasAura(seals[i]) then
            return seals[i]
        end
    end
    return nil
end

--- 是否本模块要处理的玩家
local function isOurPaladin(player)
    if not player then
        return false
    end
    if player:GetClass() ~= CLASS_PALADIN then
        return false
    end
    return true
end

---
-- 功能四：补学自定义技能 50000（十字军打击）
-- 返回 true 表示「不需要再重试」（非圣骑士 / 已学会 / 已学习成功）
-- 返回 false 表示玩家暂时不在世界或学习失败，需要稍后重试
-- @return boolean
--
function M.EnsureGrantSpell(player)
    if not isOurPaladin(player) then
        return true
    end
    if not player:IsInWorld() then
        return false
    end
    if player:HasSpell(CFG.grantSpell) then
        return true
    end

    local ok, err = pcall(function()
        player:LearnSpell(CFG.grantSpell)
    end)
    if not ok then
        print("[Paladin] 学习技能 " .. CFG.grantSpell .. " 失败: " .. tostring(err))
        return false
    end

    if CFG.debug then
        print(string.format("[Paladin] %s 补学技能 %d",
            player:GetName() or "?", CFG.grantSpell))
    end
    return true
end

---
-- 功能一：自动圣印
-- @return boolean 本次是否施放了圣印
--
function M.AutoSeal(player)
    if not isOurPaladin(player) then
        return false
    end
    if not player:IsAlive() then
        return false
    end

    local guid = player:GetGUIDLow()
    local active = activeSeal(player)

    if active then
        -- 前提：身上已经拥有任何圣印 buff 则不执行。
        -- 唯一例外是我们自己上的那个快到期了，续一下，避免空窗
        if active ~= lastSeal[guid] then
            return false
        end
        local aura = player:GetAura(active)
        local remain = aura and aura:GetDuration() or 0
        if remain <= 0 or remain > CFG.refreshBefore then
            return false
        end
    end

    -- 学会命令圣印则用命令圣印取代正义圣印
    local seal = highestKnown(player, SEAL_COMMAND)
    if not seal then
        seal = highestKnown(player, SEAL_RIGHTEOUSNESS)
    end
    if not seal then
        return false
    end

    -- 刚施放过就不要再施放：光环生效有一瞬间的延迟，
    -- 没有这道闸门会连着两个 tick 各放一次
    local now = GetGameTime()
    if lastCastAt[guid] and (now - lastCastAt[guid]) < 2 then
        return false
    end
    lastCastAt[guid] = now

    player:CastSpell(player, seal, true)     -- 被动施放
    lastSeal[guid] = seal

    if CFG.debug then
        print(string.format("[Paladin] %s 自动施放圣印 %d（续期=%s）",
            player:GetName() or "?", seal, tostring(active ~= nil)))
    end
    return true
end

---
-- 功能二：审判附带十字军审判
-- @param player Player
-- @param spell Spell  Eluna 传进来的 Spell 对象
--
function M.OnJudgement(player, spell)
    if not isOurPaladin(player) then
        return false
    end
    if not spell then
        return false
    end
    if spell:GetEntry() ~= CFG.judgementSpell then
        return false
    end

    -- 前提：学会了十字军圣印，等级取已学的最高等级
    local seal = highestKnown(player, SEAL_CRUSADER)
    if not seal then
        return false
    end

    local judgement = JUDGEMENT_OF_CRUSADER[seal]
    if not judgement then
        return false
    end

    -- 优先用 Spell 自己的目标（施法校验已通过，一定是合法的敌方单位），
    -- 取不到再退回玩家的当前选择
    local target = spell:GetTarget()
    if not target then
        target = player:GetSelection()
    end
    if not target then
        return false
    end
    if not target:IsAlive() then
        return false
    end
    if target:GetGUIDLow() == player:GetGUIDLow() then
        return false
    end

    player:CastSpell(target, judgement, true)   -- 被动施放

    if CFG.debug then
        print(string.format("[Paladin] %s 审判 → 追加十字军审判 %d 到 %s",
            player:GetName() or "?", judgement, target:GetName() or "?"))
    end
    return true
end

---
-- 功能三：圣印光环时长
-- 剩余不足 1 分钟就把时长拉到 30 分钟（原版圣印只有 30 秒）
-- @return boolean 本次是否拉过时长
--
function M.ExtendSeal(player)
    if not isOurPaladin(player) then
        return false
    end

    local seal = activeSeal(player)
    if not seal then
        return false
    end

    local aura = player:GetAura(seal)
    if not aura then
        return false
    end

    local remain = aura:GetDuration()

    -- -1 / 0 / nil 都不是有限的临时光环，不动
    if not remain or remain <= 0 then
        return false
    end

    -- 还早，不用管
    if remain >= CFG.sealRefresh then
        return false
    end

    aura:SetMaxDuration(CFG.sealDuration)
    aura:SetDuration(CFG.sealDuration)

    if CFG.debug then
        print(string.format("[Paladin] %s 圣印 %d 时长 %d ms → %d ms",
            player:GetName() or "?", seal, remain, CFG.sealDuration))
    end
    return true
end

--- tick 回调
function M.Update(player, step)
    if not isOurPaladin(player) then
        return
    end
    M.EnsureGrantSpell(player)  -- 登录/重载后补学 50000（已有则直接返回）
    M.ExtendSeal(player)   -- 先拉时长，拉到 30 分钟就不会再走下面的重施分支
    M.AutoSeal(player)
end

-- ── 注册：审判钩子（每个 map 状态都要挂，事件在玩家所在 map 的 state 触发） ──

local EV_CAST = events and events.player and events.player.on_spell_cast

if EV_CAST then
    RegisterPlayerEvent(EV_CAST, function(event, player, spell, skipCheck)
        if CFG.debug and player then
            print(string.format("[Paladin][hook] %s cast=%s skip=%s",
                player:GetName() or "?",
                spell and tostring(spell:GetEntry()) or "nil",
                tostring(skipCheck)))
        end
        -- 被动施放走的是 cast(true)，skipCheck 为 true；
        -- 玩家真正按键施放才是 cast(false)。用这个挡掉「自己触发自己」
        if skipCheck then
            return
        end
        local ok, err = pcall(M.OnJudgement, player, spell)
        if not ok then
            print("[Paladin] 审判处理出错: " .. tostring(err))
        end
    end)
else
    print("[Paladin] 警告：取不到 events.player.on_spell_cast，十字军审判不会生效")
end

-- 登录时补学技能 50000（on_login 时玩家可能还没进世界，带短重试）
local EV_LOGIN = events and events.player and events.player.on_login
if EV_LOGIN then
    RegisterPlayerEvent(EV_LOGIN, function(event, player)
        if not player then
            return
        end
        if M.EnsureGrantSpell(player) then
            return
        end
        player:RegisterEvent(function(_, _, _, p)
            M.EnsureGrantSpell(p)
        end, 500, 5)
    end)
end

-- 登出清理
local EV_LOGOUT = events and events.player and events.player.on_logout
if EV_LOGOUT then
    RegisterPlayerEvent(EV_LOGOUT, function(event, player)
        if player then
            local guid = player:GetGUIDLow()
            lastSeal[guid] = nil
            lastCastAt[guid] = nil
        end
    end)
end

-- ── 注册：自动圣印 tick（只在 world 状态） ──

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

_G.Paladin = M
return M
