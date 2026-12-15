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

#ifndef MANGOS_AOELOOT_H
#define MANGOS_AOELOOT_H

class Player;
class Loot;

/**
 * AOE 拾取（一键全拾）
 *
 * 玩家点开一具尸体时，把**周围其它**「他有权拾取、且还没被拾取」的尸体一并收进背包：
 * 物品走 Loot::AutoStore（会走 CanStoreNewItem，背包满了会报错并保留在尸体上），
 * 金币走 Loot::AutoLootAll 里的分摊逻辑，然后给尸体打上 LOOTED 状态（摘闪光、加快消失）。
 *
 * 玩家点开的那一具不动，照常开窗。这一点很重要：
 * 客户端发了 CMSG_LOOT 之后，只有 Loot::ShowContentTo 会回 SMSG_LOOT_RESPONSE，
 * 少了这个回包客户端会永远卡在拾取动作里（人动不了，之后点什么都提示距离不够）。
 */
namespace AoeLoot
{
    // 把玩家周围其它可拾取尸体上的掉落收进背包（物品 + 金币）。
    // mainLoot 是玩家这次点开的那一份掉落，函数内部会跳过它。
    void LootNearby(Player* player, Loot* mainLoot);
}

#endif
