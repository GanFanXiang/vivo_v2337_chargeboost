# v1.3.2

Event-driven logging; control fallback loops remain.

- Removed the periodic `perfboostd` heartbeat log (was about every 30 seconds).
- `chargeboostd` heartbeat is now opt-in debugging only: `HEARTBEAT_SEC=0` by default; positive values (minimum 5 seconds) are honored only if explicitly set.
- Logs now record only real events: startup/stop, config reload, charge/bypass/safety state transitions, actual cooling-state corrections (aggregated to at most one line per ~60 seconds), dynamic `peak_profile` wall resets and errors. No periodic status heartbeat, no logcat writes.
- Log rotation is triggered by event writes (128KB -> last 200 lines), so long uptime stays bounded without heartbeat lines.
- Runtime control loops stay resident (1s charge loop, 0.2s performance fallback); thermal/charging behavior otherwise unchanged.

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

## v1.3.2 中文说明

日志改为事件触发：`perfboostd` 每30秒 heartbeat 已删除；`chargeboostd` 默认 `HEARTBEAT_SEC=0` 不再写充电心跳（仅手动设 >0 调试时才启用）。常驻轮询仍保留做控制兜底，但只在启动/停止、状态变化、配置重载、实际校正/错误时写日志。
