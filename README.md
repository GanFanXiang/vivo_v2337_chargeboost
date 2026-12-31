# vivo X Fold3 Pro（V2337A）去温控快充 · WebUI 版

**作者：FuXiang　二改ExtremeGT**
版本：v1.2.0　测试系统：OriginOS 7 / Android 17 / 内核 6.1.172

开源仓库：<https://github.com/GanFanXiang/vivo_v2337_chargeboost>　·　许可证：[GPL-3.0-only](LICENSE)

参考了 [helloklf/extreme_gt_vivo](https://github.com/helloklf/extreme_gt_vivo) 的 vivo vfcs-cms 充电控速思路；V2337A 这台内核把温度伪装节点锁成只读，所以实际生效路径改为本机实测可用的 debugfs votable force。

## 它解决什么

原装 120W 充电器识别为 `PD_PPS`，vivo VFCP 握手、原装适配器哈希校验都成功；问题在 CMS（`vfcs-cms-core`）按主板温度压低充电电流：

| 主板温度 | CMS 原厂 `USER_FCC` | 原厂实测输入 |
|---|---|---|
| 约 39°C | 3123 mA | 约 26W |
| 约 41~42°C | 1205~1507 mA | 约 10W |

本模块在充电时通过 `pmic-votable/DCHG_FCC` 的 debug force 接口直接指定目标电流，覆盖 CMS 的温度降流投票。整个模块实测（V2337A，原装头，电量 54%→58%，亮屏）：

* USB 输入稳定均值 **54.1W**、最高 55.1W；电池侧均值 **50.3W**
* 约 75 秒电量 54%→58%
* 电池温度 37.7→41.0°C，主板 41~42°C

## WebUI（v1.1+，v1.2 增加游戏旁路）

把模块更新到本版本并重启后，在 KernelSU Manager 的模块页面点 **WebUI / 打开** 进入面板（action 按钮也会显示状态）。

界面使用简洁卡片式布局，提供 **深色 / 浅色两套主题**，默认跟随系统深浅色（`prefers-color-scheme`）；
右上角主题按钮可循环切换「自动 → 浅色 → 深色」，选择保存在 WebUI 的 `localStorage`（键 `cb_theme`）。

### 实时状态

* USB 输入功率、电池侧功率、输入电压/电流
* 当前电量、电池温度、主板温度、生效限流者与原厂 `USER_FCC`
* 守护进程状态：强制快充中 / 待命 / 高温保护 / 已关闭接管
* 可一键开关“强制接管充电电流”（`ENABLE`），关闭即恢复原厂温控，无需卸载

### 手动档位 + 自定义

默认 6 个快捷档位，同时可拖动滑块或输入任意 500~9800 mA：

| 档位 | 目标电流（电池侧） | 说明 |
|---|---|---|
| ≈20W | 2500 mA | 温和护充 |
| ≈30W | 3500 mA | 日常均衡 |
| ≈40W | 4500 mA | 快速充电 |
| ≈50W | 6000 mA | 推荐，实测最优 |
| 高功率 | 7800 mA | 更高请求 |
| MAX | 9800 mA | fchg 硬件上限 |

> UI 上的 W 是按当前电池电压估算的电池侧功率，实际以顶部 USB 输入功率读数为准。
> 本机旁路模式输入受 6A OCP 限制，实测 6000mA 与 7800mA 都稳定在约 5.8A / 54~58W 输入；设更高不会突破充电 IC 的硬件上限，以实时读数为准。

### 自动档：按电量阶段调功率

* 自动档会把电量分成若干阶段，每阶段有自己的**起始电量 % → 目标电流 mA**。
* 在 WebUI 自动档页面可以**修改任意一个阶段的起始电量和目标电流**、删除非首阶段、点“＋ 添加阶段”新增阶段，然后“保存并启用自动档”。
* 为节省空间，自动档默认以紧凑的**阶段标签**展示（如 `40–59% 6000 mA`，当前命中阶段高亮）；点“编辑阶段”或任意阶段标签才展开编辑区，保存后自动收起。
* 规则：从某阶段起始电量起生效，直到下一阶段开始；最后一个阶段生效到 100%。第一个阶段必须从 0% 开始，起始电量严格递增（不允许重叠）。
* 默认自动档曲线：

| 电量阶段 | 目标电流 | 电池侧约 |
|---|---|---|
| 0% – 19% | 4500 mA | ≈40W |
| 20% – 39% | 5500 mA | ≈48W |
| 40% – 59% | 6000 mA | ≈52W |
| 60% – 74% | 5000 mA | ≈44W |
| 75% – 89% | 4000 mA | ≈35W |
| 90% – 100% | 2500 mA | ≈22W |

* 手动档和自动档互斥：点手动档位或应用自定义会切到 `MODE=manual`；保存自动档会切到 `MODE=auto`，充电中切换约 1 秒生效，无需重启。

### 游戏旁路供电（三档：关闭 / 开启 / 自动）

WebUI 新增“游戏旁路供电”卡片，调用 vivo 原生直驱/旁路充电（`settings_battery_charge_director`）：

* **关闭**：不启用旁路（模块把原生 director 置 0）。
* **开启**：有线充电时始终启用原生直驱供电，由系统在电量 ≥20% 后进入旁路。
* **自动**：自动识别游戏模式 —— 系统 `secure/system is_game_mode=1` 或 `current_game_package` 非空时置 director=1，退出游戏后置回 0。
* 旁路生效时系统会把 `persist.vivo.game_bypass_charge_flag=1`、`cms_class/game_bypass_charge_flag=1`，CMS 日志出现 `GAME_BYPASS_CHARGE_EVENT`。**此时模块自动释放强制大电流（force_active=0）**，让充电器直驱系统，避免覆盖旁路。
* 本机已验证：设 director=1 后 prop/cms flag 立即变为 1，恢复 0 后马上回到 0；直驱需有线充电且电量 ≥20%，低于 20% 由 vivo 原生逻辑抑制。
* 该开关由本模块接管 `settings_battery_charge_director`；若你想用系统设置里的原生“直驱供电”开关，请先把 WebUI 的旁路设为关闭。

## 保留的安全边界

* **没有伪造任何温度读数**，电池/主板 NTC 等仍真实上报。
* 自带独立兜底：真实电池温度 ≥ `SAFETY_TEMP_C`（默认 48°C）立即 `force_active=0` 交还原厂温控；降到 `SAFETY_RESUME_C`（默认 44°C）以下才重新接管。
* **安全兜底因机而异，不是通用值**：每台设备的电池循环、SOH、内阻、散热条件都不同。WebUI 会实时读取**当前设备**的 `cycle_count`、`soh`、健康度并给出粗略参考建议；可在 WebUI“安全兜底 & 本机电池状态”卡片直接修改触发/恢复温度（35~55°C / 30°C~触发值−1），保存约 1 秒生效。默认 48/44°C 仅是保守起点，不代表适用于所有电池；SOH 偏低或循环较多的老电池建议适当下调。
* 硬件级保护仍在：电池 NTC 过温、VFCS 异常退出、PMIC 过压/过流等。
* **不修改 CPU/GPU/系统的性能温控**，只针对充电电流链路。
* 原厂 `BATTERY_R` 内阻脉冲测量会在电量到达 50% 时短暂停充/重新握手一次；超过 50% 后内核打印 `battery_R: capacity >50` 并跳过。
* 测试机当时电池报告循环 787 次、SOH 85%（电池状态因机而异，请以你自己设备 WebUI 显示的实时读数为准）；开启去温控后请保持散热，避免边充边玩大型游戏。若明显发热请降档、调低兜底阈值、关闭接管或卸载。风险由使用者自行承担。

## 配置

`/data/adb/modules/vivo_v2337_chargeboost/config.conf`（WebUI 会写这个文件；手动修改也会被守护进程约 1 秒内热重载）：

* `ENABLE=1`：1 开启接管；0 恢复原厂温控（守护进程保留待命，WebUI 可随时切回）
* `MODE=manual`：manual 手动档；auto 自动档
* `FCC_MA=6000`：手动档目标电流 mA（500~9800）
* `AUTO_STAGES="0:4500,20:5500,40:6000,60:5000,75:4000,90:2500"`：自动档阶段
* `ALLOWED_TYPES="PD_PPS"`：只对原装充电器这个 USB 识别类型生效，电脑 SDP 不接管
* `BYPASS_MODE=off`：游戏旁路三态 `off / on / auto`
* `SAFETY_TEMP_C=48` / `SAFETY_RESUME_C=44`：真实电池温度兜底（WebUI 可调；`SAFETY_TEMP_C=0` 关闭兜底，不建议；默认仅作保守起点）
* `HEARTBEAT_SEC=60`：充电时状态日志心跳间隔

## 安装 / 更新

1. KernelSU Manager → 模块 → 从存储安装 `vivo_v2337_chargeboost_v1.2.0.zip`（旧版可直接覆盖更新）。
2. 重启手机（更新后要重启一次以启动新守护进程）。
3. 用原装充电器充电，打开模块 WebUI 调节档位。日志位置：`/data/adb/modules/vivo_v2337_chargeboost/chargeboost.log`。

## 命令行 / 排错

WebUI 的后端是 `bin/chargeboostctl.sh`，root 下可手动调用：

```sh
sh /data/adb/modules/vivo_v2337_chargeboost/bin/chargeboostctl.sh status
sh /data/adb/modules/vivo_v2337_chargeboost/bin/chargeboostctl.sh set 4500
sh /data/adb/modules/vivo_v2337_chargeboost/bin/chargeboostctl.sh set_auto '0:4500,20:5500,40:6000,60:5000,75:4000,90:2500'
sh /data/adb/modules/vivo_v2337_chargeboost/bin/chargeboostctl.sh set_safety 46 42
sh /data/adb/modules/vivo_v2337_chargeboost/bin/chargeboostctl.sh set_bypass auto
sh /data/adb/modules/vivo_v2337_chargeboost/bin/chargeboostctl.sh disable
sh /data/adb/modules/vivo_v2337_chargeboost/bin/chargeboostctl.sh enable
```

手动立刻恢复原厂：
`su -c 'echo 0 > /sys/kernel/debug/pmic-votable/DCHG_FCC/force_active'`

强制开关只在模块运行期间有效，重启后内核 debugfs 状态自动还原。卸载模块后不再自动启动。

## v1.2 回归记录

* 真实充电自动档：57% ARM `target=6000mA` → 电量到 60% 自动 `UPDATE target=5000mA`；5000mA 档心跳 USB 45.3~45.9W / 电池侧 43.2~43.6W，电量 63%，电池温度 40.8~41.1°C；拔线自动 release 回 `idle`。
* 旁路：`on` 写 director/game_cube=1 后系统 flag=1、守护状态 `bypass`；`off` 归 0；`auto` 临时置 `is_game_mode=1` 后自动置 1、还原 0 后自动归 0；杀 daemon 时原生 director/game_cube 自动复位 0。
* 热重载：`set 5000→6000`、`set_safety 46/42→48/44` 均 1~3 秒内被守护日志确认；非法安全阈值（超出范围/恢复≥触发）被拒绝。
* WebUI：两段内联 JS 通过 `node --check`；假 DOM + 模拟 KernelSU 桥接运行 23 项冒烟测试全部通过（实时功率渲染、自动档标签/展开编辑、主题切换、安全阈值保存、旁路按钮调用等）。

## 更新记录

* v1.2.0：全新简洁卡片式 WebUI；新增深色/浅色双主题并默认跟随系统，右上角可切换 自动/浅色/深色；新增游戏旁路供电三态开关（关闭/开启/自动）；`auto` 自动识别系统游戏模式并启用 vivo 原生直驱，旁路生效时自动释放强制大电流；WebUI 显示旁路/game flag/原生 director 状态；安全兜底改为可调并实时读取本机电池循环/SOH 给参考建议（因机而异，不再写死电池状态）。
* v1.1.0：新增模块内 WebUI；手动 6 档 + 500~9800mA 自定义；新增自动档（按电量阶段自动调节，阶段可增删/逐项修改）；配置热重载；作者改为 FuXiang / 二改ExtremeGT。
* v1.0.0：初版，固定 `FCC_MA=6000`，实测约 50W 电池侧。

## 开源许可

本项目以 **GPL-3.0-only** 许可证开源，版权归 FuXiang 所有，完整条款见仓库根目录 `LICENSE`。
本模块是 FuXiang 对 ExtremeGT_vivo 思路的二改实现（【FuXiang 二改ExtremeGT】），
与 ExtremeGT_vivo 原作者无隶属或背书关系；参考项目：<https://github.com/helloklf/extreme_gt_vivo>。
