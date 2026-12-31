# 更新日志 / Changelog

> **规范 / Policy：** 从 v1.3.2 起，每个版本的更新日志同时提供简体中文和 English。  
> Every release entry from v1.3.2 onward is provided in both Simplified Chinese and English.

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
