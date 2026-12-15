--
-- PlayerService —— 自动补给 + 潜行
--
-- 设计变更说明：
--   回血 / 回蓝原本是菜单项，但这两件事本质上都是「战斗中应急」，
--   而炉石菜单要右键物品再点两级，战斗中根本来不及。所以改成后台自动：
--   血量掉到阈值以下就自动回满并扣钱，完全不需要操作。
--
--   「移除负面效果」这一项直接删掉 —— aura/debuff_clean.lua 已经每 2 秒
--   自动清 1525 种负面光环，手动点一下最多省 2 秒，纯冗余。
--
--   只剩「潜行」留在菜单里，因为它本来就是战斗外用的，放菜单正合适。
--
-- 关于扣费：
--   每点生命/法力扣 costPerPoint 铜。法术 5723 的 Effect1 = 10 (SPELL_EFFECT_HEAL)
--   是固定数值治疗，21959 的 Effect1 = 30 (ENERGIZE) 是固定数值回蓝，
--   都不是按百分比，所以 CastCustomSpell 传精确数值是正确的：扣多少钱回多少。
--
-- 成功时不发消息（血条动了就是反馈），只在金币不足时提示，避免战斗中被刷屏。
--

local CFG = {
    hpPct        = 0.50,     -- 生命低于此比例自动回满
    mpPct        = 0.20,     -- 法力低于此比例自动回满
    costPerPoint = 1,        -- 每点生命/法力扣多少铜
    interval     = 500,      -- 检查间隔（ms）
    castCd       = 1,        -- 两次自动施法最小间隔（秒），防止重复扣费
    warnCd       = 30,       -- 金币不足的提示间隔（秒）

    healSpell    = 5723,     -- Greater Healthstone
    manaSpell    = 21959,    -- Reactive Mana
    stealthSpell = 10032,    -- Uber Stealth
}

local POWER_MANA = 0

local M = {}

local function msg(player, text)
    player:SendBroadcastMessage("|cffffcc00[服务]|r " .. text)
end

--- 铜币转可读字符串
local function moneyStr(copper)
    copper = math.floor(copper or 0)
    if copper <= 0 then
        return "免费"
    end

    local g = math.floor(copper / 10000)
    local s = math.floor((copper % 10000) / 100)
    local c = copper % 100

    local parts = {}
    if g > 0 then parts[#parts + 1] = g .. "金" end
    if s > 0 then parts[#parts + 1] = s .. "银" end
    if c > 0 then parts[#parts + 1] = c .. "铜" end

    return table.concat(parts, "")
end

M.MoneyStr = moneyStr

--- 冷却判断：true = 还在冷却
local function onCooldown(player, key, seconds)
    if not Cd then
        return false
    end
    return Cd.Check(player, key, seconds)
end

--------------------------------------------------
-- 通用自动补给
--------------------------------------------------
-- @param label "生命" / "法力"
local function autoRestore(player, current, maximum, threshold, spell, key, label)
    if not maximum or maximum <= 0 then
        return false
    end

    local pct = current / maximum
    if pct >= threshold then
        return false
    end

    local need = maximum - current
    local cost = need * CFG.costPerPoint

    if player:GetCoinage() < cost then
        -- 钱不够，提示但节流，避免每 500ms 刷一次
        if not onCooldown(player, "warn_" .. key, CFG.warnCd) then
            msg(player, string.format("金币不足，无法自动恢复%s（需要 %s）。",
                label, moneyStr(cost)))
        end
        return false
    end

    if onCooldown(player, key, CFG.castCd) then
        return false
    end

    player:ModifyMoney(-cost)
    player:CastCustomSpell(0, spell, true, need, 0, 0)

    return true
end

function M.AutoHeal(player)
    return autoRestore(player, player:GetHealth(), player:GetMaxHealth(),
        CFG.hpPct, CFG.healSpell, "auto_hp", "生命")
end

function M.AutoMana(player)
    -- 只补真正的法力。战士(怒气)/盗贼(能量)/德鲁伊变身形态都不补
    if player:GetPowerType() ~= POWER_MANA then
        return false
    end
    return autoRestore(player, player:GetPower(POWER_MANA), player:GetMaxPower(POWER_MANA),
        CFG.mpPct, CFG.manaSpell, "auto_mp", "法力")
end

--------------------------------------------------
-- 潜行（菜单项，战斗外使用）
--------------------------------------------------
local function applyStealth(unit)
    if not unit then
        return false, "目标不存在"
    end
    if unit:IsInCombat() then
        return false, "战斗中无法潜行"
    end
    if unit:HasAura(CFG.stealthSpell) then
        return false, "已经处于潜行状态"
    end
    unit:CastSpell(unit, CFG.stealthSpell, true)
    return true, nil
end

function M.Stealth(player)
    if not player then
        return false
    end

    local ok, reason = applyStealth(player)
    if not ok then
        msg(player, reason)
        return false
    end

    local pet = Pet and Pet.GetMyPet and Pet.GetMyPet(player)
    if pet then
        applyStealth(pet)
    end

    msg(player, "进入潜行状态。")
    return true
end

--------------------------------------------------
-- tick
--------------------------------------------------
function M.Update(player)
    if not player or not player:IsInWorld() then
        return
    end

    if player:IsDead() then
        return
    end

    M.AutoHeal(player)
    M.AutoMana(player)
end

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

_G.Service = M
return M
