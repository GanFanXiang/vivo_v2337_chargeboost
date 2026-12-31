# battctl（电池电压调节·内存版）整理包

整理时间：2026-12-18
设备：vivo X Fold3 Pro（V2337A / PD2337），内核 6.1.172-android14-11-maybe-dirty
临时 Root：KernelSU（ksud 3.3.1 / uapi 5）

## 目录结构
- `module/`：可直接放到 `/data/adb/modules/battctl/` 的 KSU 模块（已含 45 个预编译内核模块、WebUI、service.sh）
- `src/battctl.c`、`src/tables.h`：内核模块源码（仅内存修改；退出时按嵌入的原厂表还原）
- `src/build_all.sh`：重新生成 45 个变体的编译脚本（需 aarch64-linux-gnu-gcc）
- `src/probes/`：调研阶段只读/试写探测模块源码
- `battctl_module_v1.0.zip`（同级 Download 目录）：可交给 KernelSU/Magisk 安装的模块 zip

## 功能
- `bin/k_<top>_<cut>.o`：top 为 d / 0..7，cut 为 0/50/100/150/200
  - top：将第 2~7 档 FFC、foolproof、普通 CV 电压列替换为所选 stage 的原厂值；d 为恢复各档原厂
  - cut：底部关机阈值/term 档位整体下移 cut mV，下限 2900mV
- WebUI：顶部显示系统默认/修改后的顶部 CV、FFC、底部阈值/term 与预期等效容量估算；下方模块开关、顶部/底部档位选择、应用并启用、还原系统默认
- 状态文件：`/data/adb/battctl/state.conf`

## 使用
1. KernelSU 管理器刷新模块列表，打开“电池电压调节（内存）”的 WebUI；或手动把 `module/` 拷贝到 `/data/adb/modules/battctl/`。
2. 选顶部/底部档位，点“应用并启用”；关闭开关或“还原系统默认”会 rmmod 并还原内存表。
3. 纯内存补丁重启后失效；每次重启/重新拿临时 root 后需重新加载。

## 已验证关键点
- 内核配置 CONFIG_CFI_CLANG / SHADOW_CALL_STACK / MODVERSIONS / SCMVERSION；模块手工补齐 KCFI 入口 hash（init 0x36b1c5a6，exit 0xa540670c）和 vermagic 后缀 vivo。
- 初版 GCC 模块因缺 KCFI 曾触发 Oops-CFI panic 重启；修复后加载/卸载/切换均正常。
- 运行时验证：CMS vfloat 目标 4500mV、FG EOC 约 4467/4483mV、RawDOD0 约 2.7%；FG A30 power_off_voltage_flag 150、term_min_cell_voltage 3000/term_voltage 6000、shutdown threshold 2900、min_shutdown_mv 5800（微电精灵关闭后 last_mode=0）。
- 注意：低电循环中驱动可能把 A30 flag=150 写入 FG 数据闪存（非系统分区，不影响开机校验）；如需严格纯内存需注意此副作用。

## 当前实测参考（2026-12-17）
- cycle_count=766，charge_full/TrueFullChgQ ≈ 2192mAh/芯（等效约 4.38Ah）
- 满充一次实测输入约 17.2Wh，折算 2S 平均 7.85V×2.192Ah≈17.2Wh，与电量计一致
- Qmax=2882/2892mAh/芯（等效约 5.75Ah）基本未衰减；soh=81 为算法/学习口径，非实验室容量
