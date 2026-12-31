/* battctl - memory-only battery voltage profile controller for V2337A
 * Compile-time config: TOP_STAGE (-1 = factory default per-stage, 0..7 = force stage profile on stages 2..7)
 *                      CUT_DELTA (0/50/100/150/200 mV, floor 2900mV)
 * init applies config; exit restores factory defaults from embedded DT tables.
 */
typedef unsigned char u8; typedef unsigned short u16; typedef unsigned int u32; typedef unsigned long long u64;
extern void *power_supply_get_by_name(const char *); extern void *power_supply_get_drvdata(void *); extern int _printk(const char *, ...);
static inline u32 r32(u64 a){return *(volatile u32*)a;} static inline u16 r16(u64 a){return *(volatile u16*)a;}
static inline u64 r64(u64 a){return *(volatile u64*)a;}
static inline void w32(u64 a,u32 v){*(volatile u32*)a=v;} static inline void w16(u64 a,u16 v){*(volatile u16*)a=v;}
static inline int ok(u64 p){return p!=0 && (p>>32)>=0xffffff80ULL && (p>>32)<=0xffffffbfULL;}
#include "tables.h"

#ifndef TOP_STAGE
#define TOP_STAGE (-1)
#endif
#ifndef CUT_DELTA
#define CUT_DELTA 0
#endif

#define FLOOR_MV 2900

static int cv_delta(int base, int delta)
{
    int v = base - delta;
    if (v < FLOOR_MV) v = FLOOR_MV;
    return v;
}

/* apply vfcs + cms top profiles. top<0 => factory per-stage; top>=0 => stages 2..7 = stage top */
static void apply_top(int top)
{
    void *p = power_supply_get_by_name("mcu");
    u64 vf, arr;
    int b, s, r;
    if (!p) return;
    vf = (u64)power_supply_get_drvdata(p);
    if (!ok(vf) || (int)r32(vf + 0x1f0) != 2) {
        _printk("battctl: vfcs bad ptr/num\n");
    } else {
        arr = r64(vf + 0x1f8);
        if (!ok(arr)) arr = 0;
    }
    if (ok(vf) && (int)r32(vf + 0x1f0) == 2 && ok(arr)) {
        for (b = 0; b < 2; b++) {
            u64 aging = r64(arr + 8 * b);
            u64 stages, st1;
            u64 d1, fp1;
            if (!ok(aging) || (int)r32(aging) != 8) continue;
            stages = r64(aging + 0x10);
            if (!ok(stages)) continue;
            st1 = r64(stages + 8);
            if (!ok(st1)) continue;
            d1 = r64(st1 + 8);
            fp1 = r64(st1 + 24);
            if (!ok(d1) || !ok(fp1)) continue;
            /* sanity: stage1 first row expected */
            {
                u64 r0 = r64(d1);
                if (!ok(r0) || (int)r32(r0) != -8888 ||
                    (int)r32(r0 + 8) != ffc_vterm[b][1][0]) {
                    _printk("battctl: vfcs b%d stage1 sanity fail\n", b);
                    continue;
                }
            }
            for (s = 0; s < 8; s++) {
                u64 st = r64(stages + 8 * s);
                u64 cvrc, cvdata, fpdata;
                int rows, cols, frows;
                if (!ok(st)) continue;
                cvrc = r64(st); cvdata = r64(st + 8); fpdata = r64(st + 24);
                if (!ok(cvrc) || !ok(cvdata) || !ok(fpdata)) continue;
                rows = (int)r32(cvrc); cols = (int)r32(cvrc + 4);
                frows = (int)r32(r64(st + 16));
                if (rows != ffc_rows[b] || cols != 4 || frows != fp_rows[b]) continue;
                for (r = 0; r < rows; r++) {
                    u64 dp = r64(cvdata + 8 * r);
                    int v;
                    if (!ok(dp)) break;
                    v = (top < 0 || s < 2) ? ffc_vterm[b][s][r] : ffc_vterm[b][top][r];
                    w32(dp + 8, (u32)v);
                }
                for (r = 0; r < frows; r++) {
                    u64 dp = r64(fpdata + 8 * r);
                    int v;
                    if (!ok(dp)) break;
                    v = (top < 0 || s < 2) ? fp_vterm[b][s][r] : fp_vterm[b][top][r];
                    w32(dp + 8, (u32)v);
                }
            }
        }
    }
    p = power_supply_get_by_name("cms");
    if (!p) return;
    {
        u64 c = (u64)power_supply_get_drvdata(p);
        u64 tarr;
        int b, s, r, live_st;
        if (!ok(c) || (int)r32(c + 0x69c) != 8 || (int)r32(c + 0x6b4) != 2) {
            _printk("battctl: cms bad ptr/num\n");
            return;
        }
        tarr = r64(c + 0x6c0);
        if (!ok(tarr)) return;
        for (b = 0; b < 2; b++) {
            u64 base = r64(tarr + 8 * b);
            u64 st1;
            int vf1, nrc0, nrc1;
            if (!ok(base)) continue;
            st1 = base + 40;
            vf1 = (int)r32(st1 + 0x10);
            nrc0 = (int)r32(st1 + 0x14);
            nrc1 = (int)r32(st1 + 0x18);
            if (nrc0 != ncv_rows[b] || nrc1 != 4 || vf1 != cms_vfloat[b][1]) {
                _printk("battctl: cms b%d stage1 sanity fail vf=%d rows=%d\n", b, vf1, nrc0);
                continue;
            }
            for (s = 0; s < 8; s++) {
                u64 st = base + 40 * (u64)s;
                u64 ncv = r64(st + 0x20);
                int sn0 = (int)r32(st + 0x14), sn1 = (int)r32(st + 0x18);
                if (sn0 != ncv_rows[b] || sn1 != 4 || !ok(ncv)) continue;
                for (r = 0; r < ncv_rows[b]; r++) {
                    int v = (top < 0 || s < 2) ? ncv_vterm[b][s][r] : ncv_vterm[b][top][r];
                    w32(ncv + 16 * (u64)r + 8, (u32)v);
                }
                w32(st + 0x10, (u32)((top < 0 || s < 2) ? cms_vfloat[b][s] : cms_vfloat[b][top]));
            }
        }
        if (top < 0) {
            live_st = (int)r32(c + 0x6a0);
            if (live_st < 0 || live_st > 7) live_st = 5;
            w32(c + 0x54, (u32)cms_vfloat[1][live_st]);
        } else {
            w32(c + 0x54, (u32)cms_vfloat[1][top]);
        }
    }
}

static void apply_cutoff(int delta)
{
    static const int thr_orig[3] = {3100, 3200, 3300};
    static const int term_orig[3] = {3200, 3280, 3380};
    void *p = power_supply_get_by_name("bq_bms");
    int i, thr0, term0;
    if (!p) return;
    {
        u64 fg = (u64)power_supply_get_drvdata(p);
        if (!ok(fg)) { _printk("battctl: fg bad ptr\n"); return; }
        /* invariants that we never modify */
        if ((int)r32(fg + 0x548c) != 0 || (int)r32(fg + 0x5490) != 399 ||
            (int)r32(fg + 0x5494) != 799) {
            _printk("battctl: fg cycle range mismatch\n");
            return;
        }
        for (i = 0; i < 3; i++) {
            int tv = cv_delta(thr_orig[i], delta);
            int mv = cv_delta(term_orig[i], delta);
            int fl = (mv - 1500) / 10;
            if (fl < 140) fl = 140;
            w32(fg + 0x54b0 + 4 * i, (u32)tv);
            w32(fg + 0x54bc + 4 * i, (u32)mv);
            w32(fg + 0x54a4 + 4 * i, (u32)fl);
            if (i == 0) { thr0 = tv; term0 = mv; }
        }
        w32(fg + 0x218c, (u32)thr0);
        w32(fg + 0x2164, (u32)term0);
        w16(fg + 0x5480, (u16)term0);
        w16(fg + 0x5482, (u16)(term0 * 2));
        w16(fg + 0x5488, (u16)thr0);
        w16(fg + 0x5748, (u16)term0);
        w16(fg + 0x574a, (u16)(term0 * 2));
        w32(fg + 0x54cc, (u32)thr0);
        _printk("battctl: fg cutoff delta=%d thr0=%d term0=%d\n", delta, thr0, term0);
    }
    p = power_supply_get_by_name("cms");
    if (p) {
        u64 c = (u64)power_supply_get_drvdata(p);
        if (ok(c)) {
            int sd = cv_delta(3100, delta);
            int nd = cv_delta(3000, delta);
            w32(c + 0x26c8, (u32)sd);
            w32(c + 0x3238, (u32)nd);
            _printk("battctl: cms cutoff shutdown=%d new=%d\n", sd, nd);
        }
    }
}

int ctl_init(void)
{
    _printk("battctl: init top=%d cut=%d\n", (int)TOP_STAGE, (int)CUT_DELTA);
    apply_top((int)TOP_STAGE);
    apply_cutoff((int)CUT_DELTA);
    _printk("battctl: init done\n");
    return 0;
}

void ctl_exit(void)
{
    _printk("battctl: exit restore defaults\n");
    apply_top(-1);
    apply_cutoff(0);
    _printk("battctl: exit done\n");
}

extern int init_module(void);
extern void cleanup_module(void);
__asm__(
".section .text\n"
".balign 4\n.long 0x36b1c5a6\n.globl init_module\n.type init_module, %function\ninit_module:\nb ctl_init\n.size init_module, .-init_module\n"
".balign 4\n.long 0xa540670c\n.globl cleanup_module\n.type cleanup_module, %function\ncleanup_module:\nb ctl_exit\n.size cleanup_module, .-cleanup_module\n"
".previous\n");
struct module_stub { u8 pn[0x18]; char name[56]; u8 pi[0x170-0x18-56]; int (*init)(void); u8 pe[0x3d8-0x170-8]; void (*exit)(void); u8 pt[0x440-0x3d8-8]; }
__this_module __attribute__((section(".gnu.linkonce.this_module"), aligned(64), used)) = { .name="battctl", .init=init_module, .exit=cleanup_module };
static const char modinfo[] __attribute__((section(".modinfo"), used, aligned(1))) =
 "license=GPL\0name=battctl\0vermagic=6.1.172-android14-11-maybe-dirty SMP preempt mod_unload modversions aarch64 vivo \0depends=\0description=battery voltage memory patch controller\0";
struct mvi { u64 crc; char name[56]; };
static const struct mvi versions[] __attribute__((section("__versions"), used, aligned(8))) = {
 {0xbb3d5225ULL,"module_layout"},{0x92997ed8ULL,"_printk"},{0x3ac4ae47ULL,"power_supply_get_by_name"},{0xe8f23815ULL,"power_supply_get_drvdata"} };
__asm__(".section .plt,\"ax\",@progbits\n.balign 8\n.space 1\n.section .init.plt,\"ax\",@progbits\n.balign 8\n.space 1\n.previous\n");
