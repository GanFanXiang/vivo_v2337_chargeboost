# 更新日志 / Changelog

> **规范 / Policy：** 从 v1.3.2 起，每个版本的更新日志同时提供简体中文和 English。  
> Every release entry from v1.3.2 onward is provided in both Simplified Chinese and English.

## v1.7.4

- 安全/一致性：WebUI 状态后端 `chargeboostctl.sh load_cfg()` 不再 `. "$CONF"` 执行配置，改用与 daemon 相同的逐行 `KEY=value` 解析和字段清洗；损坏/含命令恶意配置不会执行或崩溃，缺失配置 fail-safe ENABLE=0。新增18项 ctl 配置解析单测。
- 优化：`service.sh` 在 battctl 已加载且无 LKM guard 时，不再重复排队30秒后的延迟 boot（避免重复 unload/reload）；真正需要加载或 guard需处理时仍会调度。真机重新部署/重启验证。
- Security/consistency: WebUI backend `chargeboostctl.sh load_cfg()` no longer sources config; it uses the same non-executing line parser/sanitizers as the daemon. Broken or command-injection configs neither execute nor crash; missing config fails safe ENABLE=0. 18 new ctl config-parser assertions.
- Optimization: `service.sh` no longer queues a redundant delayed battctl boot when battctl is already loaded and no LKM guard is active (avoids repeat unload/reload); it still schedules when loading is needed or guard handling is required. Verified by redeploy/restart on phone.

## v1.7.3

- 旁路残留flag同源修复（会话统计）：`session_tick` 不再仅凭 `game_bypass_charge_flag=1` 保持“本次充电”active；只有 `BYPASS_MODE=on`，或 `auto` 且 `LAST_GAME_STATE=1` 时才把flag当旁路充电，off/auto无游戏残留flag走正常5 tick桥接后结束会话。新增实际session_tick单测10项，会话单测合计67/67。旁路状态机单测25/25、WebUI46/46、安全26/26、shell/JS语法通过；ADB离线，手机待部署。
- Fixed the same stale bypass flag in session statistics: `session_tick` no longer keeps “This charge” active merely because `game_bypass_charge_flag=1`. It treats the flag as bypass charging only for `BYPASS_MODE=on` or `auto` with `LAST_GAME_STATE=1`; in off/auto-no-game, a stale flag ends the session after the normal 5-tick bridge. Added 10 actual-session_tick assertions; session unit total 67/67. Bypass state-machine 25/25, WebUI 46/46, safety 26/26, shell/JS syntax pass; ADB offline, phone deployment pending.

## v1.7.2

- 修复“BYPASS_MODE 已关闭但仍一直旁路”：旧逻辑 `bypass_desired=1 || game_bypass_charge_flag=1` 会被残留/外部原生flag永久劫持，且关闭时只在 LAST_BYPASS_APPLIED 变化时写一次 director=0。现在 OFF/自动退出时清 `settings_battery_charge_director`、`..._game_cube`、`gamecube_force_bypass_mode` 三个原生请求；flag 仍为1则每2秒重申并在5秒硬件宽限内继续释放强制电流。宽限后仍为1只记一次 WARN、按残留处理恢复电流控制，随后重申降为每30秒。若 director=0 写入失败则保持保守释放，绝不提前把flag判残留。新增实际代码路径的旁路状态机单测25/25（含残留flag、快速清零、on、LAST=0重申、auto退出、settings写入失败场景）；ADB离线，手机端待部署实测。
- Fixed “BYPASS_MODE off but bypass remains active”: the old `bypass_desired=1 || game_bypass_charge_flag=1` was permanently hijacked by a stale/external native flag, and OFF only wrote director=0 when LAST_BYPASS_APPLIED changed. OFF/auto-exit now clears all three native request keys (`settings_battery_charge_director`, `settings_battery_charge_director_game_cube`, `gamecube_force_bypass_mode`); if the CMS flag remains 1 it reasserts every2s and keeps forced current released during a 5s hardware grace. After grace it logs one WARN, treats the flag as stale and resumes charge current control, reasserting only every30s. If director=0 write itself fails it stays conservative and never declares the flag stale. Actual-code bypass state-machine unit tests 25/25 (stuck flag, fast clear, on, LAST=0 reassert, auto exit, settings write failure); ADB offline, phone deployment still pending.

## v1.7.1

- 修复重复守护实例累积：旧版 `chargeboostd` cleanup 会无条件删除 PID 文件，可能误删新 daemon 的 PID 文件，导致下次 service 再启动一份。现在两个 daemon 只在自己的 PID 仍匹配时才删 PID 文件；`service.sh` 加自身互斥锁，用 ps 一次找出**所有**本模块旧 daemon 实例并等待退出（约1秒），不重复启动。真机实测同一开机周期曾累积4对旧实例，修复后清理为唯一一对；连续3次及2并发重启后仍 charge=1/perf=1、FIFO2、lock已释放。
- Fixed accumulation of duplicate daemon instances: old `chargeboostd` cleanup removed the PID file unconditionally and could delete a newer daemon's PID file, causing the next service run to start another instance. Both daemons now remove the PID file only when it still matches their own PID. `service.sh` serializes itself with a lock, uses one `ps` call to find all our live daemon instances, waits for them to exit (~1s), and never starts duplicates. On the phone four stale pairs from one boot were cleaned to exactly one; after three sequential and two concurrent service starts it stayed charge=1/perf=1, FIFO2, lock released.

## v1.7.0

- 取消充电器类型白名单：任意真实有线充电器（PD_PPS/PD/DCP/QC 等）在 online + Charging 时都能接管；SDP、Unknown、空类型仍排除。旧 `ALLOWED_TYPES` 配置被忽略/兼容保留。温度安全兜底与手动档≥90%限流保留。离线安全单测26/26、WebUI 46/46、会话57/57、shell/JS语法通过；ADB离线，手机未部署。
- Removed the charger-type whitelist: any real wired charger (PD_PPS/PD/DCP/QC/…) is accepted when online + Charging; SDP/Unknown/empty stay excluded. Legacy `ALLOWED_TYPES` config is ignored. Temperature safety guard and manual ≥90% current cap are retained. Offline safety 26/26, WebUI 46/46, session 57/57, shell/JS syntax pass; ADB offline, phone deployment pending.

## v1.6.0

- 「本次充电」统计卡新增实时**满充容量**：读取电量计 `battery/charge_full` 与 `charge_full_design`，沿用原 battctl 估算的单芯×2/整包µAh判断规则折算全机等效mAh，显示设计容量与占比；ctl status 保留原始µAh。新增**电池侧能量占比**（电池侧能量/输入能量，附两者Wh）。提示：满充容量是电量计学习值，不是本次充入量；能量占比包含系统耗电，不是严格库仑效率。离线WebUI运行时测试46/46、shell/JS语法检查通过；ADB离线，手机实屏待验证。
- Added live **full-charge capacity** to the “This charge” statistics card: reads fuel-gauge `battery/charge_full` and `charge_full_design`, normalizes equivalent whole-device mAh with the original battctl per-cell×2 / whole-pack heuristic, shows design capacity and percentage; ctl status retains raw µAh. Added **battery-side energy ratio** (battery-side energy / input energy with both Wh). Notes clarify gauge capacity is learned and the ratio is not strict Coulombic efficiency. Offline WebUI runtime tests 46/46 and shell/JS syntax checks passed; phone display pending ADB.

## v1.5.1

- 更正 battctl 原项目署名：原作者为 Desperado。无运行逻辑变更。
- Corrected battctl original author attribution to Desperado. No runtime behavior change.

## v1.5.0

- 合并 battctl 电池电压内存调节：45个原始 `k_<top>_<cut>.o` 与源码；同一 WebUI 新卡片（顶部CV/FFC、底部关机/term、容量估算与风险提示）；新 `bin/battctlctl.sh` 后端（原子状态、互斥锁、insmod/rmmod校验、事件日志）；默认关闭，切关闭/卸载会 rmmod 还原原厂电压表，重启由 service 按已保存启用状态延迟30秒重载。原作者 Desperado 署名。
- 安全修复：`config.conf` 改为不执行的逐行安全解析，缺失/不可读/损坏时 fail-safe `ENABLE=0`；手动档满电保护默认90%起≤2500mA（`SOC_SAFE_START`/`SOC_SAFE_MA`）；空 `usb_real_type` 不再可能匹配；负温度正确解析；`force_active`/`force_val` 被清或改写自动 REARM；perf 写失败每10分钟记录 WARN；service/uninstall/ctl 校验 PID cmdline；卸载停守护、rmmod battctl、复位 ThermalService/director、释放覆盖、卸载自建 debugfs、清理状态/PID/FIFO/日志；V2337A 机型护栏（`SKIP_MODEL_CHECK=1` 可覆盖）；WebUI 轮询 2s→4s。
- LKM Guard：检测 `android_lkm_module_guard` 默认拒绝并提示；显式 opt-in marker `/data/adb/battctl/allow_guard_bypass` 存在时，backend 用内置309字节 AArch32 helper 走32位 compat `delete_module` 仅临时卸载该 guard（不改内核内存；不创建 marker 不绕过）。真机已验证 guard 卸载后 root 正常、battctl 默认档加载/卸载成功、用户原设置 d/200 成功应用（sysfs shutdown 3100→2900mV）并能卸载还原。
- Merged battctl memory-only battery voltage controller: 45 original `k_<top>_<cut>.o` variants plus source; unified WebUI card for top CV/FFC, bottom shutdown/term cutoff, capacity estimate and warnings; new `bin/battctlctl.sh` backend with atomic state, lock, insmod/rmmod verification and event-only log. Disabled by default; switching off/uninstall runs rmmod to restore factory voltage tables; on reboot the service re-applies saved enabled state after ~30s. Original author Desperado credited.
- Safety fixes: non-executing line parser for `config.conf`; missing/unreadable/malformed config fails safe to `ENABLE=0`; manual high-SOC guard default 90%→≤2500mA (`SOC_SAFE_START`/`SOC_SAFE_MA`); empty `usb_real_type` can no longer match; signed negative temperatures parsed; auto-REARM when `force_active`/`force_val` is cleared/rewritten; perf write failures logged as WARN at most every 10min; PID cmdline validation in service/uninstall/ctl; uninstall stops daemons, rmmods battctl, resets ThermalService/director, releases override, unmounts self-created debugfs, cleans state/PID/FIFO/logs; V2337A model guard (`SKIP_MODEL_CHECK=1` expert override); WebUI poll 2s→4s.
- LKM Guard: detects `android_lkm_module_guard` and refuses by default; with explicit opt-in marker `/data/adb/battctl/allow_guard_bypass`, the backend uses a bundled 309-byte AArch32 helper calling 32-bit compat `delete_module` to temporarily unload ONLY that guard (no kernel-memory patch; no marker = no bypass). Real device verified: root intact after guard unload, battctl default load/unload, user's saved d/200 applied (sysfs shutdown 3100→2900mV) and restored on unload.

## v1.4.2

- 省电重构：未接真实充电器/PC SDP 时充电守护挂起完整循环（每4秒仅内置读监听，≤4秒恢复）；性能去温控在息屏且未充电时完全暂停清理（只留背光/充电监听），亮屏立即恢复；亮屏空闲1秒、校正后约100轮0.2秒快速、息屏充电3秒；每轮查CPU/GPU热点，全量每5轮；两守护用 FIFO 内建 `read -t` 无 fork 等待；日志保持事件触发。
- Power-saving rework: charger-gated charge loop (4s builtin-only watch when unplugged/SDP, resumes ≤4s), perf enforcement fully paused when screen is off and not charging (backlight/charger watch only) and resumes on screen-on; awake idle patrol 1s, 0.2s fast for ~100 ticks after a real correction, screen-off charging 3s; hot-node checks each tick, full scan every 5 ticks; forkless FIFO `read -t` waits for both daemons; event-only logs unchanged.
- 实测真机充电：73秒、36采样、平均输入19.33W、峰值22.82W、净充入39mAh（91%→93%）；待机全树CPU：息屏约0.25%单核、亮屏约0.35%单核。
- Verified real session: 73s, 36 samples, avg input 19.33W, peak 22.82W, net charge 39mAh (91→93%); measured standby CPU ≈0.25% one core screen-off / ≈0.35% awake idle.

## v1.4.1

- 修正充电守护启动日志的版本号；明确功率在每个控制循环采样一次（实测约 1–2 秒），平均按实际经过时间加权；补充真实充电回归记录。
- Fixed the charge daemon startup log version string; clarified per-control-loop sampling (~1–2 seconds in practice) and actual-elapsed-time weighting; added the real-charge regression record.

## v1.4.0

- 新增「本次充电」统计：用时、USB 输入与电池侧时间加权平均功率、峰值及出现时刻/电量/温度、电池侧与输入能量（Wh）、估算净充入电量（mAh）、电量变化、采样数；拔线后保留最近一次，守护重启不丢。
- WebUI 加载加固：完整 CSS 内联进 HTML、布局前设置主题根底色、移除 `background-attachment:fixed`、初始化错误顶部提示。
- Added the "This charge" statistics card: duration, time-weighted average USB/battery power, peak with time/SOC/temperature, input and battery-side energy (Wh), estimated net charge (mAh), SOC change and sample count; last session retained after unplug and persisted across daemon restarts.
- WebUI loading hardening: full CSS inlined into HTML, themed root background set before layout, removed `background-attachment:fixed`, and setup errors shown in the banner.

## v1.3.2

- 修复已知问题。
- Fixed known issues.

## v1.3.1

Documentation update only — runtime logic is unchanged from v1.3.0.

- The project README now defaults to **English** (`README.md`); **Simplified Chinese** is available in `README.zh-CN.md`. Both pages have an `English (default) | 简体中文` language switch at the top.
- The module ZIP now bundles both language versions (`README.md` and `README.zh-CN.md`).
- Original Extreme GT (嘟嘟ski & SCENE) and the vivo reference `helloklf/extreme_gt_vivo` remain credited separately; all v1.3.0 performance thermal-bypass and charging features are unchanged.

## v1.3.0

作者：FuXiang · 二改ExtremeGT · 仅适配 vivo X Fold3 Pro（V2337A）

新增 **性能去温控**（`bin/perfboostd.sh`）：**刷入即启用，无用户开关**。

- 约每 0.2 秒自动解除 CPU / GPU / DDR / UFS / display-fps 的性能冷却状态，并保持 GPU `thermal_pwrlevel=0`。
- `cmd thermalservice override-status 0` 锁定 Android 框架热状态为 0，避免高温时框架继续锁帧/降亮度/限制后台；vivo 动态性能墙 `peak_profile` 非 0 时自动压回 0。
- 实测原厂把 CPU 上限压到 1.57/2.19/2.19/1.48GHz、GPU 578MHz；模块接管后恢复硬件上限 2.27/3.15/2.96/3.30GHz 与 GPU 903MHz 档位。62~150 秒 8 核满载仍保持性能上限。
- 只做性能：不写 battery 冷却、不改充电协议与 `DCHG_FCC`、不伪造温度，保留充电安全兜底与硬件温控关断。
- 停止/卸载守护进程会 `ThermalService reset` 交还原厂热状态；越狱/late-load 机请用软重启，硬重启会掉 root 需重新越狱。
- 校正引用出处：原版 Extreme GT（作者 嘟嘟ski & SCENE，vtools 官方更新源）与 vivo 充电参考实现 `helloklf/extreme_gt_vivo` 分别注明。

## v1.2.0

作者：FuXiang · 二改ExtremeGT · 仅适配 vivo X Fold3 Pro（V2337A）

- 全新简洁卡片式 WebUI，深色 / 浅色双主题，默认跟随系统（右上角可切 自动 / 浅色 / 深色）。
- 手动档：2500 / 3500 / 4500 / 6000 / 7800 / 9800 mA 六档 + 500~9800 mA 自定义。
- 自动档：按电量阶段自动切换目标电流，阶段默认以紧凑标签展示；每个阶段的起始电量和电流都可手动增删改。
- 游戏旁路供电三态开关（关闭 / 开启 / 自动）：自动识别系统游戏模式，启用 vivo 原生直驱供电；旁路生效时自动释放强制大电流。
- 安全兜底可调：WebUI 实时读取本机电池循环次数 / SOH / 健康度并给出参考建议，可在 35~55°C 调节触发温度；不再是通用固定值。
- 配置实时热重载（约 1 秒生效），无需重启。
- 实测：原装充电器输入稳定约 54W / 电池侧约 50W；自动档跨越电量阶段时按预期切换；旁路三态与退出自动复位均验证通过。

更早版本：v1.1.0（WebUI 手动/自动档位）、v1.0.0（固定 6000mA 初版）。

## v1.3.1 中文说明

本次仅更新文档，运行逻辑与 v1.3.0 相同：默认英文 README、简体中文 `README.zh-CN.md`，页首可切换语言；发布包内同时包含两份文档。
