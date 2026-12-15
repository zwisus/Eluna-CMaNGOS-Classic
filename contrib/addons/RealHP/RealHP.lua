--
-- RealHP —— 在目标框的血条 / 法力条内部显示真实数值
--
-- 前提：服务端 mangosd.conf 里
--     Visibility.FogOfWar.Health = 2
-- 打开后服务端不再把血量压成 0~100 的百分比，UNIT_FIELD_HEALTH /
-- UNIT_FIELD_MAXHEALTH 都是真实值，客户端 UnitHealth / UnitHealthMax 直接可读。
-- 能力值（UNIT_FIELD_POWER*）服务端从来没压缩过，本来就是真实值。
--
-- 关于「法力条」其实是能力条：
--   1.12 的 UnitMana / UnitManaMax 是按单位当前能力类型返回的，
--   战士型返回怒气、盗贼型返回能量，不是死读法力。
--   所以有怒气/能量的单位会正常显示自己的数值，不会变成 0/0。
--   只有完全没有任何能力的单位（大多数野兽）才是 0/0。
--   非法力类型会在数字前加个短标签，避免误读。
--
-- 命令：
--   /realhp            开关显示
--   /realhp pct        数字 / 数字+百分比 切换
--   /realhp hp         只开关血条文字
--   /realhp mp         只开关能力条文字
--   /realhp dbg        打印一次原始数据（排查用）
--   /realhp reset      恢复默认
--

local ADDON = "RealHP"

-- ── 默认配置 ──────────────────────────────────────────────
local DEFAULTS = {
    enabled = true,
    showHp  = true,
    showMp  = true,
    showPct = true,
}

-- 先用默认值跑，VARIABLES_LOADED 后再和存档合并
local cfg = {}
for k, v in pairs(DEFAULTS) do
    cfg[k] = v
end

-- 能力类型 token → 短标签（法力不加标签，节省宽度）
local POWER_LABEL = {
    RAGE   = "怒气",
    ENERGY = "能量",
    FOCUS  = "集中",
}

-- ── 建文字：直接挂到血条/能力条自己身上 ───────────────────
-- 这样不用算坐标，条隐藏文字自动跟着隐藏，也不会飘到框外面
local hpText, mpText

local function MakeOverlay(bar, name)
    if not bar or not bar.CreateFontString then
        return nil
    end

    local fs = bar:CreateFontString(name, "OVERLAY", "GameFontNormalSmall")
    if not fs then
        return nil
    end

    fs:SetPoint("TOPLEFT", bar, "TOPLEFT", 0, 0)
    fs:SetPoint("BOTTOMRIGHT", bar, "BOTTOMRIGHT", 0, 0)
    fs:SetJustifyH("CENTER")
    fs:SetJustifyV("MIDDLE")

    -- 白字 + 黑描边，压在任何颜色的条上都看得清
    fs:SetTextColor(1, 1, 1)
    if fs.SetShadowColor then
        fs:SetShadowColor(0, 0, 0, 1)
    end
    if fs.SetShadowOffset then
        fs:SetShadowOffset(1, -1)
    end

    fs:SetText("")
    return fs
end

hpText = MakeOverlay(TargetFrameHealthBar, "RealHPHealthText")
mpText = MakeOverlay(TargetFrameManaBar,   "RealHPManaText")

-- ── 取数 ──────────────────────────────────────────────────
local function SafeCall(fn, unit)
    if not fn then
        return nil
    end
    local ok, v = pcall(fn, unit)
    if ok then
        return v
    end
    return nil
end

local function GetPowerToken(unit)
    if not UnitPowerType then
        return nil, nil
    end
    local ok, ptype, token = pcall(UnitPowerType, unit)
    if not ok then
        return nil, nil
    end
    return ptype, token
end

-- ── 刷新 ──────────────────────────────────────────────────
local function Refresh()
    if not UnitExists("target") then
        if hpText then hpText:SetText("") end
        if mpText then mpText:SetText("") end
        return
    end

    -- 血
    if hpText then
        if cfg.enabled and cfg.showHp then
            local cur = SafeCall(UnitHealth, "target") or 0
            local max = SafeCall(UnitHealthMax, "target")

            if max and max > 0 then
                if cfg.showPct then
                    hpText:SetText(string.format("%d / %d  (%d%%)", cur, max,
                        math.floor(cur * 100 / max + 0.5)))
                else
                    hpText:SetText(string.format("%d / %d", cur, max))
                end
            else
                hpText:SetText(string.format("%d / 0", cur))
            end
        else
            hpText:SetText("")
        end
    end

    -- 能力（法力 / 怒气 / 能量 / 集中）
    if mpText then
        if cfg.enabled and cfg.showMp then
            local cur   = SafeCall(UnitMana, "target") or 0
            local max   = SafeCall(UnitManaMax, "target")
            local _, token = GetPowerToken("target")

            if max and max > 0 then
                local label = token and POWER_LABEL[token] or nil
                if label then
                    -- 非法力类型：加短标签，不加百分比，省宽度
                    mpText:SetText(string.format("%s %d/%d", label, cur, max))
                elseif cfg.showPct then
                    mpText:SetText(string.format("%d / %d  (%d%%)", cur, max,
                        math.floor(cur * 100 / max + 0.5)))
                else
                    mpText:SetText(string.format("%d / %d", cur, max))
                end
                mpText:SetTextColor(1, 1, 1)
            else
                -- 完全没有任何能力的单位：就是 0 / 0，不写「无」
                mpText:SetText("0 / 0")
                mpText:SetTextColor(0.55, 0.55, 0.55)
            end
        else
            mpText:SetText("")
        end
    end
end

-- ── 事件 ──────────────────────────────────────────────────
local function SafeRegister(frame, ev)
    return pcall(frame.RegisterEvent, frame, ev)
end

local watcher = CreateFrame("Frame")
SafeRegister(watcher, "VARIABLES_LOADED")
SafeRegister(watcher, "PLAYER_ENTERING_WORLD")
SafeRegister(watcher, "PLAYER_TARGET_CHANGED")
SafeRegister(watcher, "UNIT_HEALTH")
SafeRegister(watcher, "UNIT_MAXHEALTH")
SafeRegister(watcher, "UNIT_MANA")
SafeRegister(watcher, "UNIT_MAXMANA")

watcher:SetScript("OnEvent", function()
    if event == "VARIABLES_LOADED" then
        -- 这时候存档才真正可用，合并后把全局指向我们自己的表，登出自动保存
        if type(RealHPConfig) == "table" then
            for k, v in pairs(DEFAULTS) do
                if RealHPConfig[k] ~= nil then
                    cfg[k] = RealHPConfig[k]
                end
            end
        end
        RealHPConfig = cfg
        Refresh()
        return
    end

    -- 这些事件会为所有单位触发，只关心目标
    if event ~= "PLAYER_ENTERING_WORLD" and event ~= "PLAYER_TARGET_CHANGED" then
        if arg1 ~= "target" then
            return
        end
    end

    Refresh()
end)

-- 兜底：0.5 秒对一次，防止个别情况下条没发事件
local ticker = CreateFrame("Frame")
ticker:SetScript("OnUpdate", function()
    if not this.nextTick or GetTime() >= this.nextTick then
        this.nextTick = GetTime() + 0.5
        Refresh()
    end
end)

-- ── 命令 ──────────────────────────────────────────────────
local function Print(msg)
    DEFAULT_CHAT_FRAME:AddMessage("|cff00ff00[" .. ADDON .. "]|r " .. msg)
end

SLASH_REALHP1 = "/realhp"
SlashCmdList["REALHP"] = function(msg)
    msg = string.lower(msg or "")

    if msg == "" then
        cfg.enabled = not cfg.enabled
        Print(cfg.enabled and "已开启" or "已关闭")
    elseif msg == "pct" then
        cfg.showPct = not cfg.showPct
        Print("百分比显示：" .. (cfg.showPct and "开" or "关"))
    elseif msg == "hp" then
        cfg.showHp = not cfg.showHp
        Print("血条文字：" .. (cfg.showHp and "开" or "关"))
    elseif msg == "mp" then
        cfg.showMp = not cfg.showMp
        Print("能力条文字：" .. (cfg.showMp and "开" or "关"))
    elseif msg == "dbg" then
        if not UnitExists("target") then
            Print("没有目标")
            return
        end
        local ptype, token = GetPowerToken("target")
        local vmin, vmax, vcur = "?", "?", "?"
        if TargetFrameManaBar and TargetFrameManaBar.GetMinMaxValues then
            local a, b = TargetFrameManaBar:GetMinMaxValues()
            vmin, vmax = tostring(a), tostring(b)
            vcur = tostring(TargetFrameManaBar:GetValue())
        end
        Print(string.format("powerType=%s token=%s | UnitMana=%s UnitManaMax=%s | 条 min=%s max=%s value=%s",
            tostring(ptype), tostring(token),
            tostring(SafeCall(UnitMana, "target")),
            tostring(SafeCall(UnitManaMax, "target")),
            vmin, vmax, vcur))
        Print(string.format("UnitHealth=%s UnitHealthMax=%s",
            tostring(SafeCall(UnitHealth, "target")),
            tostring(SafeCall(UnitHealthMax, "target"))))
        return
    elseif msg == "reset" then
        for k, v in pairs(DEFAULTS) do
            cfg[k] = v
        end
        Print("已恢复默认")
    else
        Print("命令：/realhp | pct | hp | mp | dbg | reset")
    end

    Refresh()
end

Print("已加载（目标真实血量 / 能力）")
