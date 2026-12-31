@ guard_unload32 - unload ONLY android_lkm_module_guard via AArch32 compat syscall.
@ Why: native __arm64_sys_delete_module is kretprobe-hooked by the guard; the compat
@ 32-bit delete_module entry on this kernel is not hooked. Calls normal kernel API.
@ This file documents the hand-built ELF; build is optional (no toolchain needed for
@ the shipped binary). Syscalls: ARM EABI __NR_delete_module=129, __NR_exit=1.
    .text
    .global _start
_start:
    ldr r0, =guard_name        @ module name
    mov r1, #0                 @ flags
    mov r7, #129               @ __NR_delete_module
    svc #0                     @ returns 0 on success, negative errno
    mov r7, #1                 @ __NR_exit, exit with low byte of r0
    svc #0
guard_name:
    .asciz "android_lkm_module_guard"