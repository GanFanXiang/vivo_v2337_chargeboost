# vivo X Fold3 Pro（V2337A）去温控快充 + 性能去温控 · WebUI 版

[English (default)](README.md) | **简体中文**

**作者：FuXiang　二改ExtremeGT**
版本：v1.7.4　测试系统：OriginOS 7 / Android 17 / 内核 6.1.172

开源仓库：<https://github.com/GanFanXiang/vivo_v2337_chargeboost>　·　许可证：[GPL-3.0-only](LICENSE)

**参考与出处**

* **原版 Extreme GT**：作者 **嘟嘟ski & SCENE**（由 SCENE 生成；原版 module.prop：`id=extreme_gt`，用于 OPPO/Realme/OnePlus 的锁帧与部分温控限制）。原版更新源 / 发布记录：<https://vtools.oss-cn-beijing.aliyuncs.com/addin/extreme_gt.json>。本项目向其整机去温控思路致敬；本仓库不包含原版代码或分发原版 ZIP。
* **vivo 适配参考**：[helloklf/extreme_gt_vivo](https://github.com/helloklf/extreme_gt_vivo) 是 vivo 的充电调速工具集 / 参考实现，**不是原版 Extreme GT 的官方仓库**。本项目的充电控速参考了它的 vivo vfcs-cms 思路；V2337A 这台内核把温度伪装节点锁成只读，所以实际生效路径改为本机实测可用的 debugfs votable force。
* **v1.3.0 性能去温控**：为本机 V2337A 实测的独立实现（sysfs cooling state + Android ThermalService override），不含上述项目的代码。
* **battctl（v1.5.0 合并）**：内存电池电压控制器，原作者 **Desperado**，基于你提供的 `battctl_20261218` 整理包。`versionCode 151` 合并45个原始 `.o` 变体，源码保存在 `src/battctl/`，并新增统一 WebUI/CLI 后端。每个内核对象的元数据声明 `license=GPL`；原始压缩包没有单独的用户态 LICENSE 文件，因此这里明确保留 Desperado 署名。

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

把模块更新到本版本并完成软重启（或重新越狱载入 KernelSU 模块）后，在 KernelSU Manager 的模块页面点 **WebUI / 打开** 进入面板（action 按钮也会显示状态）。

界面使用简洁卡片式布局，提供 **深色 / 浅色两套主题**，默认跟随系统深浅色（`prefers-color-scheme`）；
右上角主题按钮可循环切换「自动 → 浅色 → 深色」，选择保存在 WebUI 的 `localStorage`（键 `cb_theme`）。

**v1.4.0 加载加固（针对偶发白屏/白闪）：** 完整 CSS 已内联进 `index.html`，首屏不再等待外部样式表（`style.css` 保留为可编辑源文件）；在布局前就给根画布设置深/浅色主题底色；移除 Android WebView 上容易出问题的 `background-attachment:fixed`；初始化异常会在顶部横幅显示错误信息，不再无声白屏。

### 实时状态

* USB 输入功率、电池侧功率、输入电压/电流
* 当前电量、电池温度、主板温度、生效限流者与原厂 `USER_FCC`
* 守护进程状态：强制快充中 / 待命 / 高温保护 / 已关闭接管
* 可一键开关“强制接管充电电流”（`ENABLE`），关闭即恢复原厂温控，无需卸载

### 本次充电统计（v1.4.0）

新增 **「本次充电」** 卡片，自动统计当前这次充电：拔线后保留最近一次完整记录，下次重新充电会自动开始新记录。

* 充电用时、起止时间、采样次数、充电器识别类型。
* **时间加权平均输入功率**（USB 口）与平均电池侧功率。
* **峰值输入功率**与电池侧峰值，并记录峰值出现时刻、当时电量和电池温度。
* 电池侧充入能量（Wh）、输入侧能量（Wh）、估算净充入电量（mAh）、开始→结束/当前的电量变化。
* **满充容量（v1.6.0）：** 实时读取电量计 `battery/charge_full`，按原 battctl 估算同样的规则（原始值 ≤3,000,000µAh 按单芯×2 折算）换算成全机等效mAh；副标题显示 `charge_full_design` 全机设计容量mAh与占比。保存的设备快照例子：原始2,102,000→**4204 mAh**，设计4,508,000→**4508 mAh**，**93%**。这是电量计学习值（不是本次充入量）；判断 battctl 解容是否生效，应在相近温度下经历完整/部分学习循环后再比较，读数可能合理波动。
* **电池侧能量占比（v1.6.0）：** 本次会话电池侧能量 ÷ USB输入能量，副标题给出两者Wh。输入还给系统供电，因此这是电池侧能量占比，不是严格库仑效率。
* 会话在“真实充电器（非 SDP）在线且 Charging，或旁路充电生效”时开始，电脑 SDP 调试连接不计入；同一充电器的状态短暂抖动（例如原厂 50% 内阻脉冲停充）≤5 秒不会切断会话，真正拔线则立即结束。统计数据持久化，守护重启不丢。功率在每个充电控制循环采样一次（实测约 1–2 秒；按实际经过时间间隔加权），平均按全程时间加权；能量与净充入电量由实时读数积分估算，不是库仑计校准值。旁路时电池侧可能接近 0，而输入侧仍统计给系统供电的功率。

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

* **关闭（v1.7.2/1.7.3）**：主动关闭旁路并清掉已知原生请求：`settings_battery_charge_director=0`、`settings_battery_charge_director_game_cube=0`、`gamecube_force_bypass_mode=0`。若原生 `game_bypass_charge_flag` 仍为1，模块在**5秒硬件宽限**期内每2秒重申OFF键并继续释放强制电流；宽限后仍为1则只记一次 `WARN`，将该flag视为残留/外部状态（不再因它进入旁路），恢复正常充电电流控制；卡死flag的重申随后降为每30秒一次。若 director=0 本身写入失败（如开机settings服务未就绪），保持保守、继续释放强制电流直到成功写0，绝不会提前判为残留。**会话统计也遵循同一策略（v1.7.3）**：只有 On，或 Auto 且检测到游戏时，flag才代表旁路充电；Off/Auto无游戏时残留flag不再让“本次充电”一直active——正常走5 tick桥接后结束，而正常`Charging`仍照常开始/保持会话。
* **开启**：有线充电时始终启用原生直驱供电，由系统在电量 ≥20% 后进入旁路。
* **自动**：自动识别游戏模式 —— 系统 `secure/system is_game_mode=1` 或 `current_game_package` 非空时置 director=1，退出游戏后置回0，并沿用与关闭相同的5秒释放宽限/残留flag处理。
* 旁路生效时系统会把 `persist.vivo.game_bypass_charge_flag=1`、`cms_class/game_bypass_charge_flag=1`，CMS 日志出现 `GAME_BYPASS_CHARGE_EVENT`。**此时模块自动释放强制大电流（force_active=0）**，让充电器直驱系统，避免覆盖旁路。
* 本机已验证：设 director=1 后 prop/cms flag 立即变为 1，恢复 0 后马上回到 0；直驱需有线充电且电量 ≥20%，低于 20% 由 vivo 原生逻辑抑制。
* 该开关接管原生旁路请求键。WebUI **关闭就是由模块主动关闭旁路**（含 OriginOS 游戏魔盒的强制旁路键），模块运行时可能覆盖系统设置里的原生“直驱供电”开关。如果想只用系统原生开关控制，请停止守护/卸载模块，而不是在模块运行时依赖原生开关。

## 性能去温控（v1.3.0，刷入即启用，无开关）

从 v1.3.0 开始，模块每次开机启动两个独立守护进程：原有的 `chargeboostd.sh` 负责充电功率/旁路/安全兜底；新增的 **`bin/perfboostd.sh` 负责性能去温控**，不需要在 WebUI 打开任何开关，也不受充电 `ENABLE` 开关影响。

`perfboostd.sh` 约每 0.2 秒巡护并自动校正：

* 将 **CPU**（`cpu-cluster*`、`cpufreq-cpu*`、`thermal-cluster-*`、`thermal-pause-*`、`pause-cpu*`、`cpu-hotplug*`）、**GPU**（`gpu`、`devfreq-...kgsl`）、**DDR**（`ddr-cdev`）、**UFS**（`ufs1`）、**显示帧率**（`display-fps`）这些性能冷却设备的 `cur_state` 清零；
* GPU `thermal_pwrlevel` 校正为 `0`（GPU 最高 903MHz 档；不锁死实际帧率）；
* 执行 `cmd thermalservice override-status 0`，把 Android 框架热状态锁为 0（不再因 `Thermal Status: 1~3` 限制游戏帧率、亮度、后台任务），启动失败会重试；
* 若 vivo PEM 的动态性能墙把 `Settings.Secure peak_profile` 改成非 0，自动压回 0。

**边界（只做性能，不碰充电安全）**

* 不写 `battery` 冷却设备、不改 CMS/VFCS 充电节点和 `DCHG_FCC`；充电高温安全兜底仍然是原来的 `SAFETY_TEMP_C=48` / `SAFETY_RESUME_C=44`。
* 不伪造任何温度读数，不修改 thermal zone 或临界关机关断 trip；只把性能降频/锁帧/降亮度的冷却状态解除。**DVFS 仍然正常工作**（不会把 CPU governor 改成 performance，也不强制最低频）。
* 去温控开启后手机在重载/游戏中会更热，这是该功能的预期代价；如出现异常请立刻停止重载，或杀掉 `perfboostd` / 卸载模块（`ThermalService` 会恢复原厂状态，厂商会重新限流）。仅适配 V2337A，其他机型不要刷。

### 省电策略（v1.4.2）

* **充电守护按充电器门控**：未接真实充电器（拔线或只是电脑 SDP 调试口）时，完整充电/旁路/游戏探测循环全部挂起。`chargeboostd` 每 4 秒只醒一次，用 shell 内置 `read` 读几个 sysfs 整数（不 fork `cat`、不调 `settings`、不写日志），然后继续等。插入真实充电器后约 4 秒内恢复完整控制。
* **性能去温控按屏幕状态门控**：**息屏且未充电**时完全暂停清理（不扫冷却节点，不查 GPU/thermal 服务/settings），只保留每秒一次背光与充电状态监听；亮屏后立即恢复性能去温控。息屏但正在充电仍保留 3 秒慢速巡护。
* **自适应巡护频率**：亮屏空闲 = 1秒（每轮查5个CPU cluster/GPU热点节点+GPU pwrlevel；全量40节点每5轮一次）；实际检测到限频校正后 = 后续约100轮（约20秒）切0.2秒快速，再回1秒；息屏充电 = 3秒；息屏未充电 = 清理逻辑暂停，仅背光/充电状态监听。
* **无 fork 定时**：两个守护共用方案——一个长期 writer 保持 FIFO 打开，每轮等待用 shell 内建 `read -t` 从专用 fd 计时，不再每轮 fork `sleep`。日志仍是纯事件触发，无周期心跳。
* **实测全树 CPU**（utime+stime+cutime+cstime，20秒，单核=100%）：亮屏空闲 `chargeboostd` **0.02秒≈0.1%**、`perfboostd` **0.05秒≈0.25%**；息屏未充电 `chargeboostd` **0.01秒≈0.05%**、`perfboostd` **0.04秒≈0.2%**。比之前轮询版本大幅下降。

**检查命令（root）**

```sh
cat /data/adb/modules/vivo_v2337_chargeboost/perfboost.log
dumpsys thermalservice | grep -E 'IsStatusOverride|Thermal Status:'
```

正常时 `Thermal Status: 0`、`IsStatusOverride: true`；停止守护进程或卸载模块时会自动 `cmd thermalservice reset` 交还原厂温控状态（其他冷却状态由厂商 thermal-engine 自行重新限流）。

## v1.5.0 安全与可靠性修复

* **配置安全解析：** `config.conf` 按行只识别已知 `KEY=value`，不再当 shell 代码执行。缺失、不可读、语法损坏或缺少合法 `ENABLE` 时 fail-safe `ENABLE=0`；只有严格 `ENABLE=1` 才能接管。保留 tmp+rename 原子写入。
* **手动档满电保护：** 默认 `SOC_SAFE_START=90` / `SOC_SAFE_MA=2500`，手动档从90%起目标电流不超过2500mA。`SOC_SAFE_MA=0` 可关闭；自动档仍由自己的阶段控制。
* **真实充电器判断：** 必须 online + Charging + 非空且不是 `SDP`/`Unknown`。v1.7.0 取消充电器类型白名单：任意真实有线充电器（PD_PPS/PD/DCP/QC…）都接管；旧 `ALLOWED_TYPES` 配置被忽略。
* **负温度解析：** 负值电池温度正确按有符号整数解析，不再被强行变成0。
* **覆盖自动重接管：** 生效期间每轮重读 `force_active` 与 `force_val`；若被内核/原厂清掉或改写，立即重写目标与使能标志并记录限频 `REARM` 事件；重写失败则释放覆盖并报错，不再默默假设仍生效。
* **写失败可见：** `perfboostd` 对冷却节点/GPU/`peak_profile` 写失败每项最多10分钟记录一次，不再静默忽略。
* **防 PID 误杀：** `service.sh`、`uninstall.sh`、ctl 后端在判断/发送信号前校验 `/proc/<pid>/cmdline` 是否为本模块脚本路径。
* **完整卸载：** 校验并停止本模块守护；`rmmod battctl` 还原原厂电压/关机表；复位 ThermalService、释放 `force_active`、复位原生 director 设置、卸载模块自建的 `chargeboost_dbg` debugfs 挂载，并清理状态/PID/FIFO/日志（含 battctl 状态）。
* **机型护栏：** `service.sh` 默认只在 `ro.product.model=V2337A` 运行；`SKIP_MODEL_CHECK=1` 是明确的高阶覆盖开关。
* 仍采用现有 shell 守护（没有凭空合并未提供的 Go 重写）；已验证的极低待机开销保持不变。

## battctl 电池电压调节（v1.5.0 合并）

**高风险硬件调节——默认关闭。** 统一 WebUI 已加入「电池电压调节 · battctl」卡片，不再需要另装 battctl 模块。若旧的独立 `battctl` 仍安装，请先移除/停用：两者会争用同一内核模块名和同一状态路径 `/data/adb/battctl/state.conf`。

* **顶部档位：** `d` 跟随每档原厂值；`0..7` 把选中原厂 Stage 的 FFC / foolproof / 普通 CV 电压列套用到 Stage 2–7。温度列与电流列不改。
* **底部档位：** `0/50/100/150/200` 将关机/term阈值整体下移对应 mV（下限 2900mV）。
* **仅内存：** `insmod` 修改运行时表；`rmmod`/切到关闭会走原退出路径还原内嵌原厂表。重启恢复原厂表；若保存的 `enabled=1`，合并后的 service 会在服务/root启动约30秒后自动重新加载。
* **状态与 CLI：** 状态保存在 `/data/adb/battctl/state.conf`；后端 `bin/battctlctl.sh`：

```sh
sh /data/adb/modules/vivo_v2337_chargeboost/bin/battctlctl.sh status
sh /data/adb/modules/vivo_v2337_chargeboost/bin/battctlctl.sh apply d 0 1   # 用原厂顶部/底部加载（可用来验证）
sh /data/adb/modules/vivo_v2337_chargeboost/bin/battctlctl.sh off           # rmmod 并还原电压表
sh /data/adb/modules/vivo_v2337_chargeboost/bin/battctlctl.sh reset         # 顶部=d、底部=0，保持开关状态
sh /data/adb/modules/vivo_v2337_chargeboost/bin/battctlctl.sh unload
```

* **警告：** 仅用于 V2337A 且必须是对应内核构建（`6.1.172-android14-11-maybe-dirty`），不要强载到其他内核。WebUI 的「预期等效容量」只是原包经验估算，不代表实测可用容量、循环寿命或健康保证。提高顶部CV/降低底部阈值可能加速老化、增加发热，或导致异常的低电压关机。原作者还提醒：低电循环中驱动可能把 A30 flag=150 写入 FG 数据闪存（非系统分区，不影响开机校验）——所以并非完全没有持久副作用。如有异常立即在 WebUI 关闭 battctl / `rmmod`。请继续保持充电温度兜底并注意散热；`chargeboostd` 的安全兜底仍在，但 battctl 是独立的电压曲线修改，风险自行承担。
* **安卓 LKM Guard 系统（默认拦截，显式 opt-in 绕过）：** 若 `/sys/module/android_lkm_module_guard` 处于激活状态，内核会拒绝新的模块加载/卸载（测试手机实测：dmesg `blocked module file read` / `blocked module data load`，insmod 返回 EPERM）。默认情况下后端检测到会返回 `bt_lkm_guard=1`，拒绝 apply/on 且不改保存状态；boot 只记一次 `boot deferred`，WebUI 显示 **被 LKM Guard 拦截**。对机主完全可控的设备，创建 `/data/adb/battctl/allow_guard_bypass` 是显式 opt-in：backend 可用模块内309字节 AArch32 `guard_unload32` 临时**只卸载 `android_lkm_module_guard`**，它调用32位 compat `delete_module`（guard 只 hook 了 native `__arm64_sys_delete_module` 包装）。这是正常内核 API，不修改内核内存。**注意：这会在本次开机内系统级移除一层管理员 guard**——理解并接受风险才创建 marker；无 marker 不会尝试绕过。重启/越狱工具重新加载 guard 后，只要 opt-in marker 仍在，backend 在加载 battctl 时会再次卸载它。若 helper 失败或不支持 AArch32，会明确返回 `guard_bypass_failed` 且 guard 保持激活。真机已验证卸载 guard 后 root 仍正常。
* **源码与完整性：** `bin/battctl/k_<top>_<cut>.o`（45个对象）、`bin/battctl/guard_unload32`（309字节；可审计汇编 `src/battctl/guard_unload32.S`）、`src/battctl/battctl.c`、`tables.h`、`build_all.sh`、原始README 与 `SHA256SUMS`。45个对象均已检查为 aarch64 ELF、`license=GPL`、`name=battctl`、匹配 vivo vermagic、含 init/cleanup 入口。

## 日志（v1.3.2 起事件触发）

两个守护进程仍为常驻轮询控制兜底（厂商会异步重写冷却状态，充电状态也需要持续做安全判断），但**不再周期刷心跳日志**。

* `chargeboost.log` 只在启动/停止、配置重载、充电状态切换（`ARM` / `UPDATE` / `release` / 旁路 / 安全兜底）、可选调试心跳和错误时写入。空闲时不写，不会每轮轮询写一行。
* `perfboost.log` 只在启动/停止、ThermalService override 成功/重试、实际发生冷却状态校正（最多约每 60 秒汇总为一行）、动态 `peak_profile` 墙被压回和错误时写入。v1.3.2 已删除原每约 30 秒一次的周期 heartbeat。
* 两份日志超过 128KB 时轮转为最后 200 行（轮转改为在事件写入时触发）；模块不往 Android logcat 写任何内容。

## 保留的安全边界

* **没有伪造任何温度读数**，电池/主板 NTC 等仍真实上报。
* 自带独立兜底：真实电池温度 ≥ `SAFETY_TEMP_C`（默认 48°C）立即 `force_active=0` 交还原厂温控；降到 `SAFETY_RESUME_C`（默认 44°C）以下才重新接管。
* **安全兜底因机而异，不是通用值**：每台设备的电池循环、SOH、内阻、散热条件都不同。WebUI 会实时读取**当前设备**的 `cycle_count`、`soh`、健康度并给出粗略参考建议；可在 WebUI“安全兜底 & 本机电池状态”卡片直接修改触发/恢复温度（35~55°C / 30°C~触发值−1），保存约 1 秒生效。默认 48/44°C 仅是保守起点，不代表适用于所有电池；SOH 偏低或循环较多的老电池建议适当下调。
* 硬件级保护仍在：电池 NTC 过温、VFCS 异常退出、PMIC 过压/过流等。
* **充电守护进程本身不改 CPU/GPU/系统的性能温控**，只针对充电电流链路；v1.3.0 起性能温控由独立的 `perfboostd.sh` 负责（见上文，可单独停止，不影响充电守护）。
* 原厂 `BATTERY_R` 内阻脉冲测量会在电量到达 50% 时短暂停充/重新握手一次；超过 50% 后内核打印 `battery_R: capacity >50` 并跳过。
* 测试机当时电池报告循环 787 次、SOH 85%（电池状态因机而异，请以你自己设备 WebUI 显示的实时读数为准）；开启去温控后请保持散热，避免边充边玩大型游戏。若明显发热请降档、调低兜底阈值、关闭接管或卸载。风险由使用者自行承担。

## 配置

`/data/adb/modules/vivo_v2337_chargeboost/config.conf`（WebUI 会写这个文件；手动修改也会被守护进程约 1 秒内热重载）：

* `ENABLE=1`：1 开启接管；0 恢复原厂温控（守护进程保留待命，WebUI 可随时切回）
* `MODE=manual`：manual 手动档；auto 自动档
* `FCC_MA=6000`：手动档目标电流 mA（500~9800）
* `AUTO_STAGES="0:4500,20:5500,40:6000,60:5000,75:4000,90:2500"`：自动档阶段
* **充电器类型（v1.7.0）：** 取消类型白名单——任意真实有线充电器 online + Charging 即接管；`SDP`、`Unknown`、空类型不接管。旧 `ALLOWED_TYPES=…` 配置会被忽略，不影响使用。
* `BYPASS_MODE=off`：游戏旁路三态 `off / on / auto`
* `SAFETY_TEMP_C=48` / `SAFETY_RESUME_C=44`：真实电池温度兜底（WebUI 可调；`SAFETY_TEMP_C=0` 关闭兜底，不建议；默认仅作保守起点）
* `HEARTBEAT_SEC=0`：可选的充电周期日志间隔；默认 0 关闭，只写事件日志（见下方“日志”）。仅排错时设为 >0 的秒数（最小 5）。
* `SOC_SAFE_START=90` / `SOC_SAFE_MA=2500`：手动档满电保护（起始电量% / 上限mA；`SOC_SAFE_MA=0` 关闭）；自动档仍由 `AUTO_STAGES` 控制。

## 安装 / 更新

1. KernelSU Manager → 模块 → 从存储安装最新版 ZIP（v1.7.4 为 `vivo_v2337_chargeboost-174-v1.7.4.zip`）。若安装过旧独立 `battctl` 模块，请先移除/停用，再刷入这个合并版。
2. **越狱 / late-load 模式只能用软重启**（硬重启会掉 root，需要重新越狱）：更新后执行软重启；若软重启后守护进程未起来，可在 root shell 执行 `sh /data/adb/modules/vivo_v2337_chargeboost/service.sh`，或者用越狱工具重新加载 KernelSU。晚加载完成并挂载模块后 `service.sh` 会自动启动充电守护进程与性能去温控守护进程（无需手动再点）。普通常驻 root 的手机会在开机 `late_start` 自动启动。
3. 性能去温控刷入重启后自动生效，无开关；用原装充电器充电时打开模块 WebUI 调节充电档位。日志：`/data/adb/modules/vivo_v2337_chargeboost/chargeboost.log` 与 `perfboost.log`。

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
sh /data/adb/modules/vivo_v2337_chargeboost/bin/battctlctl.sh status
sh /data/adb/modules/vivo_v2337_chargeboost/bin/battctlctl.sh reset
sh /data/adb/modules/vivo_v2337_chargeboost/bin/battctlctl.sh off
```

手动立刻恢复原厂：
`su -c 'echo 0 > /sys/kernel/debug/pmic-votable/DCHG_FCC/force_active'`

强制开关只在模块运行期间有效，重启后内核 debugfs 状态自动还原。卸载模块后不再自动启动。

## v1.2 回归记录

* 真实充电自动档：57% ARM `target=6000mA` → 电量到 60% 自动 `UPDATE target=5000mA`；5000mA 档心跳 USB 45.3~45.9W / 电池侧 43.2~43.6W，电量 63%，电池温度 40.8~41.1°C；拔线自动 release 回 `idle`。
* 旁路：`on` 写 director/game_cube=1 后系统 flag=1、守护状态 `bypass`；`off` 归 0；`auto` 临时置 `is_game_mode=1` 后自动置 1、还原 0 后自动归 0；杀 daemon 时原生 director/game_cube 自动复位 0。
* 热重载：`set 5000→6000`、`set_safety 46/42→48/44` 均 1~3 秒内被守护日志确认；非法安全阈值（超出范围/恢复≥触发）被拒绝。
* WebUI：两段内联 JS 通过 `node --check`；假 DOM + 模拟 KernelSU 桥接运行 23 项冒烟测试全部通过（实时功率渲染、自动档标签/展开编辑、主题切换、安全阈值保存、旁路按钮调用等）。

## v1.3 回归记录

* V2337A 原始状态（8 核满载前）：CPU 被厂商冷却压到 `1.57/2.19/2.19/1.48GHz`（硬件上限 `2.27/3.15/2.96/3.30GHz`），GPU `thermal_pwrlevel=6 → 578MHz`（硬件 903MHz），`dumpsys thermalservice` 为 `Thermal Status: 3`。
* 原型：只清零 `cooling_device32/33/35/37/40`（4 个 CPU cluster + GPU）的 `cur_state` 后，CPU `scaling_max_freq` 立即恢复硬件满频、GPU 恢复 `thermal_pwrlevel=0 / 903MHz`；Android ThermalService `override-status 0` 后 `Thermal Status: 0` 且 `IsStatusOverride: true`。
* 150 秒 8 核满载 + 早期 0.4 秒原型矫正器：厂商 thermal-engine 只在约 47 秒时尝试重写 `cdev33/35/40` 共 3 次，均被矫正器清回 0；38 个采样中 CPU 上限全部为硬件满频、GPU 频率上限始终 903MHz 且 `thermal_pwrlevel=0`；最高壳温约 44.8°C、电池 39.6°C、GPU 67.5°C，未触发充电安全兜底。
* 正式 v1.3.0 装机：`perfboostd` 启动即清 5 个性能冷却状态并覆写框架热状态；杀 `perfboostd` 后自动清理 PID、`ThermalService` 恢复原厂状态（高温时 HAL 报 `Thermal Status: 4`），再次执行 `service.sh` 立即回到 `IsStatusOverride: true / Thermal Status: 0`。
* 正式 v1.3.0 62 秒 8 核满载：厂商重写 2 个冷却状态被自动清回；14 个采样中 CPU 上限除 1 个 0.4 秒巡护窗口内短暂显示 2.7648GHz 外均为硬件满频，GPU 频率上限始终 903MHz、`thermal_pwrlevel=0`，壳温升到 47.1°C 仍未被锁；`peak_profile=0`。随后把巡护间隔收紧为 0.2 秒以缩小该瞬时窗口。
* 越狱模式实测：硬重启后 root 丢失是 late-load 机制所致，非模块故障；重新越狱加载 KernelSU 后 `service.sh` 自动拉起 `chargeboostd` 与 `perfboostd`，框架服务未就绪时 `override-status` 先记录 retry pending、3 秒后自动重试成功，`Thermal Status` 回到 0。Root 一旦可用模块即自动生效；这类机器平时请用软重启。

## v1.4 回归记录

* 原装充电器真实会话（95%→96% 高电量，功率自然衰减）：`session_type=PD_PPS`，用时 **110秒**、50 次采样；平均输入 **15.16W**、峰值输入 **20.51W**；平均电池侧 12.95W、峰值 18.53W；输入能量 463mWh、电池侧能量 395mWh、估算净充入 44mAh；峰值时刻电量 95%、电池 29.6°C。原始积分计数 `SESS_USB_ENERGY_MWS=1667360`、`SESS_BAT_ENERGY_MWS=1424042`、`SESS_CHARGE_MAS=160396`，与 `chargeboostctl` 输出的平均值/能量手算一致。
* 拔线并重新插回电脑 SDP 后，最近一次会话保持 `session_state=ended`，没有被 SDP 伪造成新会话；本次充电的事件日志只有会话 started/ended 两行，无 heartbeat；会话文件跨守护重启保留。
* v1.4.2 充电器门控回归（原装真实 PD_PPS，高电量91%→93%）：会话18:03:34开始、18:04:47结束，**73秒**、36次采样；平均输入 **19.33W**、峰值 **22.82W**；平均电池侧17.13W、峰值21.50W；输入能量392mWh、电池侧347mWh、净充入39mAh；峰值时电量92%、电池35.8°C。检测到充电器的同一秒应用了 `ARM target=2500mA`；拔线后 `state=idle`、`force_active=0`、`IsStatusOverride=true`、`Thermal Status:0`。

## 更新记录

> 从 v1.3.2 起，每个版本的更新日志同时提供简体中文与 English。

* v1.7.4：WebUI 状态后端 `chargeboostctl.sh` 改用与 daemon 相同的非执行逐行解析/字段清洗（18项解析及恶意配置单测；缺失fail-safe，损坏/命令式配置不会执行或崩溃）；battctl已加载且无guard时`service.sh`不再重复排延迟boot。 / WebUI ctl now uses same safe non-executing parser as daemon with 18 parser tests; service skips redundant delayed battctl boot when already loaded and guard inactive.\n* v1.7.3：同源修复会话统计——`game_bypass_charge_flag=1` 只在 On 或 Auto且检测到游戏时才算旁路充电；off/auto无游戏不再被残留flag保持active，正常5tick桥接后结束。会话单测67/67、旁路状态机25/25；手机待ADB部署。 / Same stale-flag fix for session statistics; only On or Auto-with-game honors the bypass flag; off/auto-no-game ends after normal grace. Session tests 67/67, bypass state-machine 25/25; phone pending ADB.\n* v1.7.2：修复“关闭旁路后仍走旁路”——旧逻辑被残留原生flag永久劫持。现在 OFF/auto退出清 `settings_battery_charge_director`、`settings_battery_charge_director_game_cube`、`gamecube_force_bypass_mode`；flag仍1时每2秒重申并保留5秒硬件宽限，之后记WARN按残留处理恢复强制电流，重申降至30秒；director=0写失败则保持保守。实际代码旁路状态机单测25/25（含残留flag/快速清零/settings失败），手机待ADB部署实测。 / Fixed bypass-off stale flag hijack with triple OFF clearing, 2s reasserts, 5s grace, WARN+stale fallback, 30s reasserts, and conservative behavior on write failure; actual-code bypass unit tests 25/25, phone pending ADB.\n* v1.7.1：修复重复守护实例累积——旧 chargeboostd cleanup 可能误删新 PID 文件。现在仅当 PID 文件仍属于自己才删除；service.sh 加互斥锁，一次 ps 找出全部旧实例并等待退出（约1秒）。真机从4对旧实例清理为1对，连续3次及2并发重启后仍 charge=1/perf=1。 / Fixed duplicate daemon accumulation via ownership-checked PID cleanup, locked service.sh, all-instance process scan and wait; real phone verified one pair after cleanup and repeated/concurrent restarts.
* v1.7.0：取消充电器类型白名单——任意真实有线充电器 online + Charging 即接管；SDP/Unknown/空类型排除；旧 `ALLOWED_TYPES` 忽略。温度安全兜底与手动档≥90%限流保持不变。离线测试通过；手机待ADB部署。 / Removed charger-type whitelist; all real wired chargers accepted, SDP/Unknown/empty excluded, old ALLOWED_TYPES ignored. Temperature safety and manual ≥90% cap unchanged. Offline tests pass; phone deployment pending ADB.
* v1.6.0：「本次充电」统计卡新增实时**满充容量**（`battery/charge_full` 折算全机等效mAh + `charge_full_design` 设计容量mAh与占比；ctl status保留原始µAh）和**电池侧能量占比**（电池侧/输入，附两者Wh）。新增口径说明：满充容量为电量计学习值，能量占比不是严格库仑效率。离线脚本/JS检查与WebUI运行时测试通过；因ADB离线，手机实屏尚未验证。 / Added live **full-charge capacity** and **battery-side energy ratio** to the “This charge” card with explicit gauge/estimate notes; offline checks and WebUI runtime tests pass, phone display pending ADB.
* v1.5.1：更正 battctl 原项目作者署名为 Desperado，运行逻辑无变化。 / Corrected battctl original author attribution to Desperado. No runtime behavior change.
* v1.5.0：合并 battctl：45个原始内存电池电压内核对象+源码、统一WebUI卡片（顶部CV/FFC、底部关机/term、循环/温度估算）、原子状态+互斥锁+insmod/rmmod校验的root后端、纯事件日志；默认关闭，卸载执行rmmod还原。对 `android_lkm_module_guard` 系统提供显式 marker opt-in，用内置309字节 AArch32 compat `delete_module` helper 仅临时卸载该 guard（不改内核内存，默认不启用；不创建 marker 不绕过）。真机已验证：compat卸载guard后root正常；battctl默认档加载/卸载成功；用户原设置 d/200 成功应用，sysfs关机阈值3100→2900mV，卸载恢复。安全修复：配置不再当shell执行、缺失/不可读/损坏 fail-safe ENABLE=0；手动高电量90%起≤2500mA；空rtype拒绝；负温度解析；force_active/force_val被清自动REARM；perf写失败日志（10分钟节流）；PID cmdline校验；完整卸载清理；V2337A机型护栏；WebUI轮询2s→4s。 / Merged battctl with 45 original memory-only battery-voltage kernel objects + source, unified WebUI card, locked atomic root backend, event-only log, disabled by default, rmmod restore on uninstall. For systems with `android_lkm_module_guard`, an explicit opt-in marker enables a bundled 309-byte AArch32 compat `delete_module` helper to temporarily unload ONLY that guard (no kernel-memory patch, not enabled by default; no marker = no bypass). Real-device verified: guard unload with root intact, battctl default load/unload, user's saved d/200 applied and sysfs shutdown voltage 3100→2900mV, restored on unload. Safety fixes as listed: safe config parse/fail-safe, manual SOC cap, empty rtype, signed temp, REARM, perf write warnings, PID validation, full uninstall cleanup, model guard, WebUI poll 2s→4s.
* v1.4.2：省电重构。未插真实充电器/PC SDP 时充电守护挂起完整循环，仅每4秒用内置读监听，真实充电器≤4秒恢复；性能去温控在“息屏且未充电”时完全暂停清理（只留背光/充电状态监听），亮屏立即恢复；亮屏空闲1秒巡护、实际校正后约100轮0.2秒快速模式、息屏充电3秒；每轮仅查CPU/GPU热点节点，全量每5轮；两守护用FIFO内建 `read -t` 定时等待，无 sleep fork；日志保持事件触发。真机充电回归73秒/均19.33W/峰22.82W，待机CPU息屏≈0.25%、亮屏≈0.35%单核。 / Power-saving rework: charger-gated charge daemon, screen-off non-charging performance enforcement pause, adaptive patrol and forkless FIFO timed waits; verified real session and measured ~0.25% one-core screen-off / ~0.35% awake idle.
* v1.4.1：修正充电守护启动日志的版本号；明确功率在每个控制循环采样一次（实测约1–2秒）且平均按实际经过时间加权；补充 v1.4 真实充电回归记录。 / Fixed the charge daemon startup log version string; clarified per-control-loop sampling (~1–2s in practice) and actual-elapsed-time weighting; added the v1.4 real-charge regression record.
* v1.4.0：新增「本次充电」统计卡片：用时、USB 输入与电池侧时间加权平均功率、峰值及峰值时刻/电量/温度、电池侧与输入能量（Wh）、估算净充入电量（mAh）、电量变化与采样数；拔线后保留最近一次会话，守护重启不丢。WebUI 加载加固：CSS 内联进 HTML、布局前绘制主题根基色、移除 `background-attachment:fixed`、初始化异常显示顶部提示。 / Added the "This charge" statistics card (duration, time-weighted average USB/battery power, peak with time/SOC/temp, input and battery-side energy Wh, estimated net charge mAh, SOC change, sample count; last session retained and persisted across restarts) and WebUI loading hardening (inlined CSS, themed root background before layout, removed fixed background attachment, setup-error banner).
* v1.3.2：修复已知问题。 / Fixed known issues.
* v1.3.1：项目文档双语化——默认 [README.md](README.md) 为英文，简体中文为 `README.zh-CN.md`，两页顶部都提供 `English (default) | 简体中文` 切换；模块包内同步收录两份文档。运行逻辑无改动。
* v1.3.0：新增**性能去温控**（`bin/perfboostd.sh`，刷入即启用，无开关）：持续解除 CPU/GPU/DDR/UFS/display-fps 性能冷却状态、修正 GPU `thermal_pwrlevel=0`、Android ThermalService 状态锁 0、自动压回 vivo 动态 `peak_profile` 墙；保留充电与电池安全兜底。校正引用：同时注明**原版 Extreme GT（嘟嘟ski & SCENE）** 与 vivo 参考实现 `helloklf/extreme_gt_vivo`。
* v1.2.0：全新简洁卡片式 WebUI；新增深色/浅色双主题并默认跟随系统，右上角可切换 自动/浅色/深色；新增游戏旁路供电三态开关（关闭/开启/自动）；`auto` 自动识别系统游戏模式并启用 vivo 原生直驱，旁路生效时自动释放强制大电流；WebUI 显示旁路/game flag/原生 director 状态；安全兜底改为可调并实时读取本机电池循环/SOH 给参考建议（因机而异，不再写死电池状态）。
* v1.1.0：新增模块内 WebUI；手动 6 档 + 500~9800mA 自定义；新增自动档（按电量阶段自动调节，阶段可增删/逐项修改）；配置热重载；作者改为 FuXiang / 二改ExtremeGT。
* v1.0.0：初版，固定 `FCC_MA=6000`，实测约 50W 电池侧。

## 开源许可

本项目以 **GPL-3.0-only** 许可证开源，版权归 FuXiang 所有，完整条款见仓库根目录 `LICENSE`。
本模块是 FuXiang 的二改作品（【FuXiang 二改ExtremeGT】），与原版 Extreme GT 及 vivo 参考实现的作者均无隶属或背书关系；不含原版及其他项目的闭源/加密代码。
合并的 battctl 内核模块与源码署名 **Desperado**（原始 `battctl_20261218`）。每个内核对象声明 `license=GPL`；原整理包没有为用户态 UI/脚本单独提供 LICENSE 文件。源码在 `src/battctl/`，对象哈希见 `src/battctl/SHA256SUMS`。

**参考项目（原版与 vivo 参考分别注明）**

* 原版 **Extreme GT**（作者嘟嘟ski & SCENE，SCENE 生成）：官方更新源 <https://vtools.oss-cn-beijing.aliyuncs.com/addin/extreme_gt.json>（原版 module.prop 的 `updateJson` 即此地址；原版主要面向 OPPO/Realme/OnePlus）。本项目感谢其整机去温控思路的启发。
* vivo 充电调速工具集 / 参考实现：[helloklf/extreme_gt_vivo](https://github.com/helloklf/extreme_gt_vivo)（不是原版 Extreme GT 的官方仓库；其 README 也致谢过原版与社区项目）。
