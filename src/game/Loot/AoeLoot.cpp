/*
 * This file is part of the CMaNGOS Project. See AUTHORS file for Copyright information
 *
 * This program is free software; you can redistribute it and/or modify
 * it under the terms of the GNU General Public License as published by
 * the Free Software Foundation; either version 2 of the License, or
 * (at your option) any later version.
 *
 * This program is distributed in the hope that it will be useful,
 * but WITHOUT ANY WARRANTY; without even the implied warranty of
 * MERCHANTABILITY or FITNESS FOR A PARTICULAR PURPOSE.  See the
 * GNU General Public License for more details.
 *
 * You should have received a copy of the GNU General Public License
 * along with this program; if not, write to the Free Software
 * Foundation, Inc., 59 Temple Place, Suite 330, Boston, MA  02111-1307  USA
 */

#include "Loot/AoeLoot.h"

#include <cstdio>
#include <string>

#include "Common.h"
#include "Log/Log.h"
#include "Loot/LootMgr.h"
#include "Entities/Player.h"
#include "Entities/Creature.h"
#include "Globals/SharedDefines.h"
#include "Grids/GridNotifiers.h"
#include "Grids/GridNotifiersImpl.h"
#include "Grids/CellImpl.h"

namespace
{
    // 拾取半径（码）
    float  const AOE_LOOT_RANGE  = 40.0f;

    // 一次最多处理多少具尸体，防止在怪堆里一次点下去卡主线程
    uint32 const AOE_LOOT_MAX    = 30;

    // 诊断开关：排查问题时改成 true 重新编译，
    // 会逐具尸体打印 loot / owner / canLoot / 可见物品 / AutoLootAll 结果
    bool   const AOE_LOOT_DEBUG  = false;

    // 粗筛：只要「已经死了 + 在半径内」就捞出来，
    // 其余条件放到循环里逐条判断并打日志
    struct AoeLootRangeCheck
    {
        Player* player;
        float   range;

        AoeLootRangeCheck(Player* p, float r) : player(p), range(r) {}

        bool operator()(Creature* creature) const
        {
            if (!creature)
                return false;

            if (creature->IsAlive())
                return false;

            return player->IsWithinDistInMap(creature, range);
        }
    };
}

namespace AoeLoot
{
    void LootNearby(Player* player, Loot* mainLoot)
    {
        if (!player || !mainLoot)
            return;

        // 只有尸体掉落才做 AOE，箱子/物品/剥皮保持原样
        if (mainLoot->GetLootType() != LOOT_CORPSE)
            return;

        // 玩家点开的那一具不参与，它要照常开窗
        ObjectGuid const mainGuid = mainLoot->GetLootGuid();

        CreatureList corpses;
        AoeLootRangeCheck check(player, AOE_LOOT_RANGE);
        MaNGOS::CreatureListSearcher<AoeLootRangeCheck> searcher(corpses, check);
        Cell::VisitGridObjects(player, searcher, AOE_LOOT_RANGE);

        if (AOE_LOOT_DEBUG)
            sLog.outString("[AoeLoot] 进入: 玩家=%s map=%u 半径=%.0f 扫到死亡单位=%u 点开=%s",
                          player->GetName(), player->GetMapId(), AOE_LOOT_RANGE,
                          uint32(corpses.size()), mainGuid.GetString().c_str());

        uint32 processed = 0;
        uint32 stored    = 0;

        for (CreatureList::const_iterator itr = corpses.begin(); itr != corpses.end(); ++itr)
        {
            Creature* creature = *itr;
            if (!creature)
                continue;

            if (creature->GetObjectGuid() == mainGuid)
                continue;

            Loot* loot = creature->m_loot;

            if (AOE_LOOT_DEBUG)
                sLog.outString("[AoeLoot]   %s entry=%u dist=%.1f loot=%d type=%d owner=%u gold=%u canLoot=%d looted=%d",
                              creature->GetGuidStr().c_str(),
                              creature->GetEntry(),
                              player->GetDistance(creature),
                              loot ? 1 : 0,
                              loot ? int(loot->GetLootType()) : -1,
                              loot ? uint32(loot->GetOwnerSet().size()) : 0,
                              loot ? loot->GetGoldAmount() : 0,
                              loot ? int(loot->CanLoot(player)) : 0,
                              loot ? int(loot->IsLootedFor(player)) : 0);

            if (!loot)
                continue;

            // 只处理正常尸体掉落：剥皮、偷窃、开箱都不归这里管
            if (loot->GetLootType() != LOOT_CORPSE)
                continue;

            // 有 roll 还没结束的跳过，交给原版流程处理
            if (loot->HasPendingRoll())
                continue;

            // 拾取权限：谁打的、组队怎么分配，都由 Loot 自己判断
            if (!loot->CanLoot(player))
                continue;

            // 对这个人来说已经没东西可拿了
            if (loot->IsLootedFor(player))
                continue;

            if (processed >= AOE_LOOT_MAX)
                break;

            ++processed;

            // 诊断：把这份掉落里「这个人能看见的物品」全列出来
            if (AOE_LOOT_DEBUG)
            {
                LootItemList dbgItems;
                loot->GetLootItemsListFor(player, dbgItems);
                std::string detail;
                for (LootItemList::const_iterator it2 = dbgItems.begin(); it2 != dbgItems.end(); ++it2)
                {
                    char buf[64];
                    snprintf(buf, sizeof(buf), " %u x%u", (*it2)->itemId, uint32((*it2)->count));
                    detail += buf;
                }
                sLog.outString("[AoeLoot]     可见物品 %u 件:%s", uint32(dbgItems.size()),
                               detail.empty() ? " (空)" : detail.c_str());
            }

            // 物品进包 + 金币入账
            bool storedAll = loot->AutoLootAll(player);

            if (AOE_LOOT_DEBUG)
            {
                LootItemList dbgLeft;
                loot->GetLootItemsListFor(player, dbgLeft);
                sLog.outString("[AoeLoot]     AutoLootAll=%d 剩余可见物品=%u 剩余金币=%u",
                               storedAll ? 1 : 0, uint32(dbgLeft.size()), loot->GetGoldAmount());
            }

            // 背包满了还有东西没塞进去：这具尸体保持可拾取，玩家可以再点开
            if (!storedAll)
                continue;

            if (!loot->IsLootedFor(player))
                continue;

            // 收干净了：摘闪光、加快尸体消失
            creature->SetLootStatus(CREATURE_LOOT_STATUS_LOOTED);

            // SetLootStatus 只改服务端状态，不会主动推给客户端。
            // UNIT_DYNFLAG_LOOTABLE 是在组装更新包时按 m_loot->CanLoot(target)
            // 现算的，所以强制刷一次这个字段，客户端闪光立刻消失
            creature->ForceValuesUpdateAtIndex(UNIT_DYNAMIC_FLAGS);

            ++stored;
        }

        if (AOE_LOOT_DEBUG)
            sLog.outString("[AoeLoot] 结束: 实际处理=%u 收干净=%u", processed, stored);
    }
}
