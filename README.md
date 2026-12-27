# MHWildsSteamPresence — 怪物猎人：荒野 Steam 更多状态显示

[![Build & Package](https://github.com/Emptysky281/MHWildsSteamPresence/actions/workflows/build.yml/badge.svg)](https://github.com/Emptysky281/MHWildsSteamPresence/actions/workflows/build.yml)
[![License: MIT](https://img.shields.io/badge/License-MIT-green.svg)](LICENSE)

在 Steam 好友列表中实时显示你在《怪物猎人：荒野》（Monster Hunter Wilds, AppID `2246340`）中的游戏状态：正在讨伐哪一条龙、当前任务名称与任务类型（主线/自由/调查/活动/斗技等）、队伍人数、正在使用的武器、是否在大集会所闲逛、正在哪张地图调查、大本营/锻炼区域/帐篷/钓鱼/滚木桶等活动。

> 灵感与 Steam 通信方案参考自《怪物猎人：世界》的 `MHWSteamPresence`，针对《怪物猎人：荒野》与 REFramework 从零重新设计与实现。

---

## 显示效果示例 / Examples

| 游戏内场景 | Steam 好友列表显示效果 |
| --- | --- |
| 狩猎任务中（显示任务名） | `MH荒野 - 自由·黑炎的咆哮（2/4） · 太刀` |
| 狩猎任务中（替换为目标怪物） | `MH荒野 - 狩猎锁刃龙中（4/4） · 盾斧` |
| 大地图野外遭遇大型怪物交战 | `MH荒野 - 野外讨伐煌雷龙中（1/4） · 弓` |
| 在大集会所挂机/聚会 | `MH荒野 - 在大集会所闲逛中... · 笛子` |
| 在各区域大地图调查 | `MH荒野 - 在天堑沙原调查中 · 大剑` |
| 在大本营 / 锻炼区域 / 帐篷 | `MH荒野 - 在锻炼区域练招中... · 虫棍` |
| 标题界面 / 选人界面 | `Monster Hunter Wilds` |

> **说明**：Steam 客户端会将自定义游戏状态（`game_extra_info`）截断到 **63 个 UTF-8 字节**（1 个中文字符占 3 字节）。本 Mod 会在字符边界安全截断，并在 REFramework 菜单中实时显示字节占用计数。

---

## 核心特性 / Features

- **零额外脚本依赖**：只需安装 [REFramework](https://github.com/praydog/REFramework)，不依赖 `_CatLib` 或 `reframework-d2d`。
- **完整荒野状态识别**：
  - 任务状态：任务名、任务类型（主线/自由/调查/实地调查/活动/斗技大会/挑战/支线）、目标怪物列表、实时任务人数与人数上限（`players/maxPlayers`）。
  - 野外遭遇战：非任务状态下在大地图与大型怪物交战时，自动识别并显示正在讨伐的怪物名称。
  - 位置与活动：大集会所（Grand Hub）、五大区域地图调查与大本营、聚落、锻炼区域（训练场）、帐篷整备、钓鱼、滚木桶挑战、干饭、撸猪等。
  - 武器显示：自动读取主武器与副武器，支持自定义简称别名。
- **双配置方式（INI 热重载 + 游戏内 ImGui 菜单）**：
  - 编辑 `reframework/plugins/MHWildsSteamPresence.ini` 保存后 1~2 秒内自动热重载，无需重启游戏。
  - 也可在游戏中按 `Insert` 打开 REFramework -> `Script Generated UI` -> `MHWilds Steam Presence` 实时切换开关、编辑模板、预览字节长度与查看实时调试状态。
- **动态 Steam 客户端适配与防覆盖自修复**：
  - 运行时通过解析本地 `steamclient64.dll` 的 PE/RTTI 虚表校验接口槽位，降低 Steam 客户端更新导致崩溃的风险。
  - 自动检测游戏或 Steam 客户端将状态重置为默认 `"Monster Hunter Wilds"` 的情况并自动修复。
  - 安全保护：若检测到 Steam 当前显示的是其他游戏，绝不覆盖修改。

---

## 安装方法 / Installation

### 前置要求
- Steam 版《怪物猎人：荒野》（Monster Hunter Wilds）
- [REFramework](https://github.com/praydog/REFramework)（将 `dinput8.dll` 放入游戏根目录）

### 安装步骤
1. 从 [Releases](https://github.com/Emptysky281/MHWildsSteamPresence/releases) 下载 `MHWildsSteamPresence.zip`（或自行编译）。
2. 将压缩包内的 `reframework` 文件夹解压覆盖到游戏根目录（与 `MonsterHunterWilds.exe` 同级）：
   ```text
   MonsterHunterWilds/
   ├── dinput8.dll                                  # REFramework
   ├── MonsterHunterWilds.exe
   └── reframework/
       ├── autorun/
       │   └── MHWildsSteamPresence.lua             # 游戏状态采集 & ImGui 菜单
       └── plugins/
           ├── MHWildsSteamPresence.dll             # Steam IPC 原生插件
           └── MHWildsSteamPresence.ini             # 配置文件（支持热重载）
   ```
3. 启动游戏即可生效！

也可以在仓库目录下使用 PowerShell 一键安装脚本：
```powershell
.\scripts\install.ps1
```

---

## 配置说明 / Configuration (`MHWildsSteamPresence.ini`)

### `[General]` 主要选项

| 键名 | 默认值 | 说明 |
| --- | --- | --- |
| `Enabled` | `1` | `1` 启用，`0` 暂停并恢复默认游戏名 |
| `PollMs` | `500` | 状态轮询间隔（毫秒，`200..10000`） |
| `ClearRichPresence` | `1` | 同步清空游戏默认 Steam Rich Presence，防止显示冲突 |
| `InQuestFormat` | `MH荒野 - {quest}（{players}/{maxPlayers}）` | 任务中的显示模板 |
| `ReplaceQuestWithTarget` | `0` | `1` 时任务中有目标怪物则将 `{quest}` 替换为 `狩猎xxx中` |
| `ShowQuestType` | `0` | `1` 时自动在 `{quest}` 前追加任务类型（如 `自由·xxx`） |
| `ShowFieldCombat` | `1` | 大地图野外与大型怪物交战时显示讨伐目标 |
| `FieldCombatFormat` | `MH荒野 - 野外讨伐{targets}中（{players}/{maxPlayers}）` | 野外交战显示模板 |
| `ShowLocation` | `1` | 不在任务中时显示当前所在区域/大集会所/营地 |
| `ShowActivity` | `1` | 显示帐篷/钓鱼/滚木桶/干饭等特殊活动 |
| `LocationFormat` | `MH荒野 - {location}` | 非任务状态位置模板 |
| `ShowWeapon` | `1` | 自动在末尾追加 ` · {weapon}`（模板中已有 `{weapon}` 则不重复） |
| `IdleText` | `Monster Hunter Wilds` | 标题/选人/读盘界面或关闭位置显示时的文字 |

### 可用模板占位符 / Placeholders

- `{quest}`：最终任务显示文本（受 `ReplaceQuestWithTarget` 与 `ShowQuestType` 控制）
- `{title}`：任务原名（支持 `[QuestAlias]` 别名）
- `{questType}`：任务类型（支持 `[QuestTypeAlias]` 别名）
- `{targets}`：目标怪物名称，多怪以 `、` 连接（支持 `[MonsterAlias]` 别名）
- `{hunt}`：`狩猎{targets}中`（无目标时为空）
- `{players}` / `{maxPlayers}`：当前人数 / 人数上限
- `{location}`：当前位置最终文本（支持 `[LocationAlias]` 别名）
- `{stage}`：当前地图原始本地化名称
- `{weapon}` / `{subWeapon}`：当前主武器 / 副武器（支持 `[WeaponAlias]` 别名）
- `{hr}`：当前猎人等级（HR）
- `{lobbyPlayers}`：当前大厅人数

### 自定义别名分段
你可以在 `MHWildsSteamPresence.ini` 中自由定义：
- `[LocationAlias]`：自定义大集会所、各区域地图、大本营、锻炼区域文案
- `[WeaponAlias]`：自定义 14 种武器简称
- `[QuestTypeAlias]`：自定义任务类型简称
- `[MonsterAlias]`：自定义怪物昵称（如 `锁刃龙 = 锁哥`）
- `[QuestAlias]`：自定义特定任务显示文案

---

## 技术架构 / Architecture

```text
MHWilds (RE Engine)
  │
  ▼ (REFramework SDK / Lua)
reframework/autorun/MHWildsSteamPresence.lua
  │  writes desired.json only on state change
  ▼
reframework/plugins/MHWildsSteamPresence.dll  (C++20 REFramework Plugin)
  │  verifies RTTI vtable slots on steamclient64.dll
  │  sends CMsgClientGamesPlayed (AppID 2246340) via IClientSharedConnection
  │  verifies local cache via IClientFriends & auto-repairs overrides
  ▼
Steam Client → Steam Friends List
```

采用 **Lua 状态采集 + 零 Lua ABI 耦合的原生 C++ 插件** 架构：
- **极高稳定性**：不直接耦合 REFramework 内部 Lua VM 二进制布局，REFramework 升级或重载脚本时不会崩溃。
- **热更新友好**：若卡普空后续大型更新（Title Update）调整个别托管字段名，无需重新编译 DLL，仅修改 `.lua` 脚本即可快速适配。
- **零第三方 C++ 依赖**：纯 C++20 + Win32 API，克隆即可通过 MSVC / CMake 编译。

---

## 从源码编译 / Building from Source

### 环境要求
- Windows x64
- Visual Studio 2022+（含 MSVC x64 C++ 生成工具）或 CMake 3.20+

### 方式一：一键脚本（推荐）
```powershell
.\scripts\build.ps1
```
产物位于 `build/MHWildsSteamPresence.dll` 与 `dist/MHWildsSteamPresence.zip`。

### 方式二：CMake
```powershell
cmake -S . -B build -A x64
cmake --build build --config Release
```

### 运行只读 Steam IPC 自检工具
在已启动并登录 Steam 客户端的环境下，可运行随附的只读验证工具检测本机 `steamclient64.dll` 接口兼容性（不会修改你的 Steam 状态）：
```powershell
.\build\test_steam_ipc.exe
```

---

## 常见问题 / Troubleshooting

1. **游戏内 REFramework 菜单提示 `Plugin not detected`**：
   请确认 `MHWildsSteamPresence.dll` 位于 `MonsterHunterWilds\reframework\plugins\`，并检查 `reframework\data\MHWildsSteamPresence\plugin.log`。
2. **游戏内 ImGui 菜单中文显示为方框或问号**：
   本脚本会自动尝试加载 `reframework/fonts/` 下的中文字体（`NotoSansCJKsc-Regular.otf` / `msyh.ttc` / `simhei.ttf`）；若未安装中文字体，菜单会自动切换为英文界面，不影响 Steam 好友列表中正常显示中文状态。
3. **修改了 `MHWildsSteamPresence.ini` 但没生效**：
   请确认文件保存为 **UTF-8** 编码，并检查游戏内 Debug Inspector 显示的 `INI Path` 是否一致。

---

## 免责声明 / Disclaimer

本工具仅读取本地内存中的游戏状态并向本地 Steam 客户端上报显示状态，不修改任何游戏玩法数据或联机协议。仅供学习与个人娱乐使用，开源协议为 [MIT License](LICENSE)。
