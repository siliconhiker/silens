// 读内核和私有库的几样东西：应用组（coalition）的资源账、IOReport 的档位停留和能耗计数、HID 温度传感器。
// 不需要 root。私有符号全部在运行时用 dlopen / dlsym 找，找不到时对应函数返回“不可用”，App 照常启动。
// 这里没有任何芯片相关的常量：CLPC 的驱动包名、系统大版本、通道号，HID 传感器的产品名，都由调用方从芯片配置传进来。
#ifndef CSYS_H
#define CSYS_H
#include <stdint.h>
#include <sys/types.h>

// ---- 应用组的资源账 ---------------------------------------------------------------
// 内核的 struct coalition_resource_usage（osfmk/mach/coalition.h）里用到的字段。
// 内核结构体只在 csys.c 里按 XNU 的字段顺序定义，Swift 不碰它的布局。
typedef struct {
    uint64_t cpu_time;              // mach 时间单位，组里已退出的进程也算
    uint64_t cpu_ptime;             // 其中在 P 核上的
    uint64_t energy;                // CPU 模型能耗，nJ
    uint64_t energy_billed_to_me, energy_billed_to_others;
    uint64_t gpu_time;              // ns
    uint64_t gpu_energy_nj, gpu_energy_nj_billed_to_me, gpu_energy_nj_billed_to_others;
    uint64_t ane_energy_nj;
    uint64_t interrupt_wakeups, platform_idle_wakeups;
    uint64_t cpu_instructions, cpu_cycles, cpu_pinstructions, cpu_pcycles;
    uint64_t bytesread, byteswritten;
    uint64_t phys_footprint;        // 当前值，不是累计
} csys_coal_usage;

/// 系统有没有 coalition_info_resource_usage
int csys_coalition_available(void);
/// 一个应用组的累计账。成功返回 0
int csys_coalition_usage(uint64_t cid, csys_coal_usage *out);
/// 进程所在的资源应用组 id；读不到返回 0
uint64_t csys_pid_coalition(pid_t pid);

// ---- IOReport --------------------------------------------------------------------
#define CSYS_MAX_RES 64        // 档位停留通道：各簇（ECPU、PCPU）、各核（ECPU0…）、GPUPH
#define CSYS_MAX_STATES 40
#define CSYS_MAX_PMP 32

typedef struct {
    char name[32];
    int32_t nstates;
    char state[CSYS_MAX_STATES][16];
    int64_t residency[CSYS_MAX_STATES];     // 这段时间里在每个档位停留的时间，单位各通道自己一致，只用来算比例
} csys_res_channel;

typedef struct {
    int n_res;
    csys_res_channel res[CSYS_MAX_RES];
    int have_clpc;
    double clpc_nj[6];              // 顺序：cpu gpu ane dram dcs pkg
    int have_bw;
    double bw_rd_gbs, bw_wr_gbs;    // 内存控制器统计的读、写带宽，GB/s
    int n_pmp;                      // PMP / Energy Counters（有的芯片才有），nJ
    char pmp_name[CSYS_MAX_PMP][24];
    double pmp_nj[CSYS_MAX_PMP];
} csys_ior_sample;

/// 打开订阅。clpc_bundle 为空或 os_major 不等于当前系统大版本时不订阅 CLPC。
/// 返回值：bit0 档位停留可用，bit1 CLPC 可用，bit2 内存带宽可用，bit3 PMP 能耗可用；0 表示 IOReport 整个不可用
int csys_ior_open(const char *clpc_bundle, int clpc_os_major, const uint64_t clpc_ids[6]);
/// 取样，和上次相减。dt 是两次取样之间的秒数（调用方用单调时钟算），只用于把带宽换成 GB/s。
/// 第一次调用只记起点，返回 1；成功返回 0；不可用返回 -1
int csys_ior_sample_take(double dt, csys_ior_sample *out);

// ---- HID 温度传感器 ---------------------------------------------------------------
/// 产品名以 product_prefix 开头的所有温度传感器里的最高值，℃；读不到返回 -1
double csys_hid_temperature(const char *product_prefix);

// ---- 进程启动时的可执行文件路径 -------------------------------------------------------
/// KERN_PROCARGS2 里记的 exec 路径（进程启动时的路径，可执行文件被替换后仍在）。成功返回 0
int csys_proc_exec_path(pid_t pid, char *buf, size_t size);
#endif
