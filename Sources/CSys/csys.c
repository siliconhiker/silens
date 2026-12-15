// 见 include/csys.h。IOReport 的用法照 mac-perf-dashboard 的 power_helper.c、thermal_helper.c，那两份已在 M5、M1 上跑通。
#include "csys.h"

#include <CoreFoundation/CoreFoundation.h>
#include <IOKit/IOKitLib.h>
#include <dlfcn.h>
#include <libproc.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>

// ---- 应用组 -------------------------------------------------------------------------
// struct coalition_resource_usage 的字段顺序（XNU osfmk/mach/coalition.h，macOS 27 共 45 个 uint64_t）。
// 调用时传一块更大的清零缓冲区，内核以后在末尾加字段也不会失败；只按下标取用到的字段
enum {
    CRU_tasks_started, CRU_tasks_exited, CRU_time_nonempty, CRU_cpu_time, CRU_interrupt_wakeups, CRU_platform_idle_wakeups,
    CRU_bytesread, CRU_byteswritten, CRU_gpu_time, CRU_cpu_time_billed_to_me, CRU_cpu_time_billed_to_others, CRU_energy,
    CRU_logical_immediate_writes, CRU_logical_deferred_writes, CRU_logical_invalidated_writes, CRU_logical_metadata_writes,
    CRU_logical_immediate_writes_to_external, CRU_logical_deferred_writes_to_external,
    CRU_logical_invalidated_writes_to_external, CRU_logical_metadata_writes_to_external,
    CRU_energy_billed_to_me, CRU_energy_billed_to_others, CRU_cpu_ptime, CRU_cpu_time_eqos_len,
    CRU_cpu_time_eqos_0, CRU_cpu_instructions = CRU_cpu_time_eqos_0 + 7, CRU_cpu_cycles, CRU_fs_metadata_writes, CRU_pm_writes,
    CRU_cpu_pinstructions, CRU_cpu_pcycles, CRU_conclave_mem, CRU_ane_mach_time, CRU_ane_energy_nj, CRU_phys_footprint,
    CRU_gpu_energy_nj, CRU_gpu_energy_nj_billed_to_me, CRU_gpu_energy_nj_billed_to_others, CRU_swapins, CRU_COUNT
};
_Static_assert(CRU_COUNT == 45, "coalition_resource_usage 字段数");

typedef int (*coal_fn)(uint64_t, void *, size_t);
static coal_fn coal_usage_fn(void) {
    static coal_fn fn;
    static int tried;
    if (!tried) { tried = 1; fn = (coal_fn)dlsym(RTLD_DEFAULT, "coalition_info_resource_usage"); }
    return fn;
}

int csys_coalition_available(void) { return coal_usage_fn() != NULL; }

int csys_coalition_usage(uint64_t cid, csys_coal_usage *out) {
    coal_fn fn = coal_usage_fn();
    if (!fn || !out) return -1;
    uint64_t u[64];
    memset(u, 0, sizeof u);
    if (fn(cid, u, CRU_COUNT * sizeof(uint64_t)) != 0) return -1;
    out->cpu_time = u[CRU_cpu_time];
    out->cpu_ptime = u[CRU_cpu_ptime];
    out->energy = u[CRU_energy];
    out->energy_billed_to_me = u[CRU_energy_billed_to_me];
    out->energy_billed_to_others = u[CRU_energy_billed_to_others];
    out->gpu_time = u[CRU_gpu_time];
    out->gpu_energy_nj = u[CRU_gpu_energy_nj];
    out->gpu_energy_nj_billed_to_me = u[CRU_gpu_energy_nj_billed_to_me];
    out->gpu_energy_nj_billed_to_others = u[CRU_gpu_energy_nj_billed_to_others];
    out->ane_energy_nj = u[CRU_ane_energy_nj];
    out->interrupt_wakeups = u[CRU_interrupt_wakeups];
    out->platform_idle_wakeups = u[CRU_platform_idle_wakeups];
    out->cpu_instructions = u[CRU_cpu_instructions];
    out->cpu_cycles = u[CRU_cpu_cycles];
    out->cpu_pinstructions = u[CRU_cpu_pinstructions];
    out->cpu_pcycles = u[CRU_cpu_pcycles];
    out->bytesread = u[CRU_bytesread];
    out->byteswritten = u[CRU_byteswritten];
    out->phys_footprint = u[CRU_phys_footprint];
    return 0;
}

// struct proc_pidcoalitioninfo：coalition_id[2]（资源组、jetsam 组）+ 保留
#define CSYS_PROC_PIDCOALITIONINFO 20
uint64_t csys_pid_coalition(pid_t pid) {
    uint64_t info[5] = {0};
    return proc_pidinfo(pid, CSYS_PROC_PIDCOALITIONINFO, 0, info, sizeof info) > 0 ? info[0] : 0;
}

// ---- KERN_PROCARGS2 -------------------------------------------------------------------
int csys_proc_exec_path(pid_t pid, char *buf, size_t size) {
    int mib[3] = {CTL_KERN, KERN_PROCARGS2, pid};
    char args[4096];
    size_t n = sizeof args;
    if (sysctl(mib, 3, args, &n, NULL, 0) != 0 || n <= sizeof(int)) return -1;
    const char *p = args + sizeof(int);            // 前面是 argc
    size_t len = strnlen(p, n - sizeof(int));
    if (len == 0 || len >= size || p[0] != '/') return -1;
    memcpy(buf, p, len);
    buf[len] = 0;
    return 0;
}

// ---- IOReport（私有库，运行时加载）-------------------------------------------------------
typedef struct IOReportSubscription *IOReportSubscriptionRef;
static struct {
    CFDictionaryRef (*CopyChannelsInGroup)(CFStringRef, CFStringRef, uint64_t, uint64_t, uint64_t);
    void (*MergeChannels)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
    IOReportSubscriptionRef (*CreateSubscription)(void *, CFMutableDictionaryRef, CFMutableDictionaryRef *, uint64_t, CFTypeRef);
    CFDictionaryRef (*CreateSamples)(IOReportSubscriptionRef, CFMutableDictionaryRef, CFTypeRef);
    CFDictionaryRef (*CreateSamplesDelta)(CFDictionaryRef, CFDictionaryRef, CFTypeRef);
    CFStringRef (*ChannelGetChannelName)(CFDictionaryRef);
    CFStringRef (*ChannelGetUnitLabel)(CFDictionaryRef);
    int64_t (*SimpleGetIntegerValue)(CFDictionaryRef, int32_t);
    int32_t (*StateGetCount)(CFDictionaryRef);
    CFStringRef (*StateGetNameForIndex)(CFDictionaryRef, int32_t);
    int64_t (*StateGetResidency)(CFDictionaryRef, int32_t);
} ior;

static int ior_load(void) {
    static int state;      // 0 没试过，1 可用，-1 不可用
    if (state) return state > 0;
    void *h = dlopen("/usr/lib/libIOReport.dylib", RTLD_LAZY);
    state = -1;
    if (!h) return 0;
#define SYM(f) if (!(*(void **)&ior.f = dlsym(h, "IOReport" #f))) return 0
    SYM(CopyChannelsInGroup); SYM(MergeChannels); SYM(CreateSubscription); SYM(CreateSamples); SYM(CreateSamplesDelta);
    SYM(ChannelGetChannelName); SYM(ChannelGetUnitLabel); SYM(SimpleGetIntegerValue); SYM(StateGetCount);
    SYM(StateGetNameForIndex); SYM(StateGetResidency);
#undef SYM
    state = 1;
    return 1;
}

typedef struct {
    IOReportSubscriptionRef sub;
    CFMutableDictionaryRef subbed;
    CFDictionaryRef prev;
} sub_t;

static sub_t s_res, s_clpc, s_bw, s_pmp;
static int bw_is_bytes;

static const char *cstr(CFStringRef s, char *buf, size_t n) {
    if (!s || !CFStringGetCString(s, buf, (CFIndex)n, kCFStringEncodingUTF8)) buf[0] = 0;
    return buf;
}

// 子组不存在时返回的是空字典而不是 NULL，要看里面有没有通道
static CFDictionaryRef channels_in(CFStringRef group, CFStringRef sub) {
    CFDictionaryRef ch = ior.CopyChannelsInGroup(group, sub, 0, 0, 0);
    CFArrayRef arr = ch ? CFDictionaryGetValue(ch, CFSTR("IOReportChannels")) : NULL;
    if (arr && CFGetTypeID(arr) == CFArrayGetTypeID() && CFArrayGetCount(arr) > 0) return ch;
    if (ch) CFRelease(ch);
    return NULL;
}

// IOReport 会往通道字典里写缓存，传进去的必须是可变的
static int subscribe(sub_t *s, CFMutableDictionaryRef want) {
    if (!want) return 0;
    s->sub = ior.CreateSubscription(NULL, want, &s->subbed, 0, NULL);
    if (!s->sub) return 0;
    s->prev = ior.CreateSamples(s->sub, s->subbed, NULL);
    return s->prev != NULL;
}

// 和上次相减；返回 delta（调用方释放），第一次或失败返回 NULL
static CFDictionaryRef take(sub_t *s) {
    if (!s->sub) return NULL;
    CFDictionaryRef cur = ior.CreateSamples(s->sub, s->subbed, NULL);
    CFDictionaryRef d = s->prev && cur ? ior.CreateSamplesDelta(s->prev, cur, NULL) : NULL;
    if (s->prev) CFRelease(s->prev);
    s->prev = cur;
    return d;
}

static CFArrayRef channels_of(CFDictionaryRef d) {
    CFArrayRef arr = d ? CFDictionaryGetValue(d, CFSTR("IOReportChannels")) : NULL;
    return arr && CFGetTypeID(arr) == CFArrayGetTypeID() ? arr : NULL;
}

static CFNumberRef num64(int64_t v) { return CFNumberCreate(NULL, kCFNumberSInt64Type, &v); }

// CLPC 驱动里不出现在通道列表里的能耗通道：知道通道号就能订阅。通道号 = (表内序号 << 32) | 32 位标识，
// 每种芯片、每个系统大版本都不一样，由芯片配置给出。做法来自 macmon（src/clpc.rs）
static CFMutableDictionaryRef clpc_channels(const char *bundle_want, int os_major, const uint64_t ids[6]) {
    static const char *NAMES[6] = {"cpu", "gpu", "ane", "dram", "dcs", "pkg"};
    if (!bundle_want || !bundle_want[0] || !ids) return NULL;
    char os[32] = "";
    size_t n = sizeof os;
    sysctlbyname("kern.osproductversion", os, &n, NULL, 0);
    if (atoi(os) != os_major) return NULL;
    io_service_t svc = IOServiceGetMatchingService(0, IOServiceMatching("AppleCLPC"));
    if (!svc) return NULL;
    char bundle[128] = "";
    CFStringRef b = IORegistryEntryCreateCFProperty(svc, CFSTR("CFBundleIdentifier"), NULL, 0);
    if (b && CFGetTypeID(b) == CFStringGetTypeID()) CFStringGetCString(b, bundle, sizeof bundle, kCFStringEncodingUTF8);
    if (b) CFRelease(b);
    uint64_t driver = 0;
    int bad = IORegistryEntryGetRegistryEntryID(svc, &driver) || strcmp(bundle, bundle_want);
    IOObjectRelease(svc);
    if (bad) return NULL;
    CFMutableArrayRef arr = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    for (int i = 0; i < 6; i++) {
        // IOReportTypes.h：简单整数、功率类、一个元素；单位 nJ
        CFNumberRef id = num64((int64_t)ids[i]), fmt = num64(1LL | (2LL << 16) | (1LL << 32)), unit = num64((3LL << 56) | (118LL << 32));
        CFStringRef nm = CFStringCreateWithCString(NULL, NAMES[i], kCFStringEncodingUTF8);
        CFNumberRef drv = num64((int64_t)driver);
        CFTypeRef leg[3] = {id, fmt, nm};
        CFArrayRef legend = CFArrayCreate(NULL, leg, 3, &kCFTypeArrayCallBacks);
        CFTypeRef ik[1] = {CFSTR("IOReportChannelUnit")}, iv[1] = {unit};
        CFDictionaryRef info = CFDictionaryCreate(NULL, ik, iv, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFTypeRef k[6] = {CFSTR("DriverID"), CFSTR("DriverName"), CFSTR("IOReportGroupName"), CFSTR("IOReportSubGroupName"),
                          CFSTR("IOReportChannelInfo"), CFSTR("LegendChannel")};
        CFTypeRef v[6] = {drv, CFSTR("AppleCLPC"), CFSTR("CLPC"), CFSTR("Energy Counters"), info, legend};
        CFDictionaryRef d = CFDictionaryCreate(NULL, k, v, 6, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        CFMutableDictionaryRef md = CFDictionaryCreateMutableCopy(NULL, 0, d);
        CFArrayAppendValue(arr, md);
        CFRelease(md); CFRelease(d); CFRelease(info); CFRelease(legend);
        CFRelease(id); CFRelease(fmt); CFRelease(unit); CFRelease(nm); CFRelease(drv);
    }
    CFMutableDictionaryRef want = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(want, CFSTR("IOReportChannels"), arr);
    CFRelease(arr);
    return want;
}

static CFMutableDictionaryRef mutable_copy(CFDictionaryRef ch) {
    if (!ch) return NULL;
    CFMutableDictionaryRef m = CFDictionaryCreateMutableCopy(NULL, 0, ch);
    CFRelease(ch);
    return m;
}

int csys_ior_open(const char *clpc_bundle, int clpc_os_major, const uint64_t clpc_ids[6]) {
    static int opened, result;
    if (opened) return result;
    opened = 1;
    if (!ior_load()) return 0;
    // 各簇和各核的档位停留（CPU Stats 的两个子组），加上 GPU 的 GPUPH
    CFDictionaryRef cpu = channels_in(CFSTR("CPU Stats"), CFSTR("CPU Complex Performance States"));
    if (cpu) {
        CFMutableDictionaryRef ch = mutable_copy(cpu);
        CFDictionaryRef core = channels_in(CFSTR("CPU Stats"), CFSTR("CPU Core Performance States"));
        if (core) { ior.MergeChannels(ch, core, NULL); CFRelease(core); }
        CFDictionaryRef gpu = channels_in(CFSTR("GPU Stats"), CFSTR("GPU Performance States"));
        if (gpu) { ior.MergeChannels(ch, gpu, NULL); CFRelease(gpu); }
        if (subscribe(&s_res, ch)) result |= 1;
    }
    if (subscribe(&s_clpc, clpc_channels(clpc_bundle, clpc_os_major, clpc_ids))) result |= 2;
    // 内存带宽：M1 的 “DRAM Bandwidth”（字节计数）→ M5 的 “DCS BW” 直方图 → “Bandwidth” 直方图
    CFDictionaryRef bw = channels_in(CFSTR("PMP"), CFSTR("DRAM Bandwidth"));
    if (bw) bw_is_bytes = 1;
    else if (!(bw = channels_in(CFSTR("PMP"), CFSTR("DCS BW")))) bw = channels_in(CFSTR("PMP"), CFSTR("Bandwidth"));
    if (subscribe(&s_bw, mutable_copy(bw))) result |= 4;
    if (subscribe(&s_pmp, mutable_copy(channels_in(CFSTR("PMP"), CFSTR("Energy Counters"))))) result |= 8;
    return result;
}

static double unit_scale_nj(CFDictionaryRef it) {
    char unit[16];
    cstr(ior.ChannelGetUnitLabel(it), unit, sizeof unit);
    return unit[0] == 'm' ? 1e6 : unit[0] == 'u' ? 1e3 : unit[0] == 'n' ? 1 : 0;
}

// 直方图档名形如 "  4GB/s"，是这一档的上沿。轻载时各访问方（每档 1 GB/s）分别求平均再相加、最低一档按 0；
// 总量（AMCC、DCS）每档 4 GB/s，平均超过 8 GB/s 或档够细时用总量。照 power_helper.c 的 bw_rate
static void bw_histogram(CFArrayRef arr, double *rd, double *wr) {
    double tot[2] = {-1, -1}, agents[2] = {0, 0};
    int tot_fine = 0, have_agents = 0;
    for (CFIndex i = 0; arr && i < CFArrayGetCount(arr); i++) {
        CFDictionaryRef it = CFArrayGetValueAtIndex(arr, i);
        char name[64], st[64];
        cstr(ior.ChannelGetChannelName(it), name, sizeof name);
        size_t len = strlen(name);
        if (len < 4 || strstr(name, "RD+") || strstr(name, " RT ")) continue;
        int dir = !strcmp(name + len - 3, " RD") ? 0 : !strcmp(name + len - 3, " WR") ? 1 : -1;
        if (dir < 0) continue;
        int amcc = !strncmp(name, "AMCC ", 5) || !strncmp(name, "DCS ", 4);
        double hits = 0, sum = 0, width = 0;
        for (int32_t k = 0; k < ior.StateGetCount(it); k++) {
            if (!cstr(ior.StateGetNameForIndex(it, k), st, sizeof st)[0]) continue;
            double top = atof(st);
            if (k == 0) width = top;
            double c = (double)ior.StateGetResidency(it, k);
            hits += c;
            sum += c * (k == 0 && (!amcc || top <= 1.0) ? 0 : top - width / 2);
        }
        if (hits <= 0) continue;
        if (amcc) { tot[dir] = sum / hits; if (width > 0 && width <= 1.0) tot_fine = 1; }
        else { agents[dir] += sum / hits; have_agents = 1; }
    }
    int use_tot = tot_fine || !have_agents;
    *rd = use_tot || tot[0] > 8 ? (tot[0] < 0 ? 0 : tot[0]) : agents[0];
    *wr = use_tot || tot[1] > 8 ? (tot[1] < 0 ? 0 : tot[1]) : agents[1];
}

int csys_ior_sample_take(double dt, csys_ior_sample *out) {
    if (!out || !ior_load()) return -1;
    memset(out, 0, sizeof *out);
    int first = 1;
    CFDictionaryRef d = take(&s_res);
    CFArrayRef arr = channels_of(d);
    if (arr) first = 0;
    for (CFIndex i = 0; arr && i < CFArrayGetCount(arr) && out->n_res < CSYS_MAX_RES; i++) {
        CFDictionaryRef it = CFArrayGetValueAtIndex(arr, i);
        csys_res_channel *c = &out->res[out->n_res];
        cstr(ior.ChannelGetChannelName(it), c->name, sizeof c->name);
        // ECPU / PCPU 是按核的口径；ECPM / PCPM 是簇电源域的口径，不要；GPUPH 是 GPU 的档位
        if (!strstr(c->name, "CPU") && strcmp(c->name, "GPUPH")) continue;
        int32_t ns = ior.StateGetCount(it);
        if (ns > CSYS_MAX_STATES) ns = CSYS_MAX_STATES;
        c->nstates = ns;
        for (int32_t k = 0; k < ns; k++) {
            cstr(ior.StateGetNameForIndex(it, k), c->state[k], sizeof c->state[k]);
            c->residency[k] = ior.StateGetResidency(it, k);
        }
        out->n_res++;
    }
    if (d) CFRelease(d);

    d = take(&s_clpc);
    arr = channels_of(d);
    if (arr) {
        first = 0;
        static const char *NAMES[6] = {"cpu", "gpu", "ane", "dram", "dcs", "pkg"};
        for (CFIndex i = 0; i < CFArrayGetCount(arr); i++) {
            CFDictionaryRef it = CFArrayGetValueAtIndex(arr, i);
            char name[32];
            cstr(ior.ChannelGetChannelName(it), name, sizeof name);
            int64_t v = ior.SimpleGetIntegerValue(it, 0);
            for (int k = 0; k < 6; k++)
                if (!strcmp(name, NAMES[k])) out->clpc_nj[k] = v > 0 ? (double)v : 0;     // 计数器复位时增量是负的
        }
        out->have_clpc = 1;
    }
    if (d) CFRelease(d);

    d = take(&s_bw);
    arr = channels_of(d);
    if (arr && dt > 0) {
        first = 0;
        double r = 0, w = 0;
        if (bw_is_bytes) {
            for (CFIndex i = 0; i < CFArrayGetCount(arr); i++) {
                CFDictionaryRef it = CFArrayGetValueAtIndex(arr, i);
                char name[64];
                cstr(ior.ChannelGetChannelName(it), name, sizeof name);
                size_t len = strlen(name);
                int64_t v = ior.SimpleGetIntegerValue(it, 0);
                if (v <= 0 || len < 3) continue;
                if (!strcmp(name + len - 3, " RD")) r += (double)v / 1e9 / dt;
                else if (!strcmp(name + len - 3, " WR")) w += (double)v / 1e9 / dt;
            }
        } else {
            bw_histogram(arr, &r, &w);
        }
        out->bw_rd_gbs = r;
        out->bw_wr_gbs = w;
        out->have_bw = 1;
    }
    if (d) CFRelease(d);

    d = take(&s_pmp);
    arr = channels_of(d);
    for (CFIndex i = 0; arr && i < CFArrayGetCount(arr) && out->n_pmp < CSYS_MAX_PMP; i++) {
        first = 0;
        CFDictionaryRef it = CFArrayGetValueAtIndex(arr, i);
        char *name = out->pmp_name[out->n_pmp];
        cstr(ior.ChannelGetChannelName(it), name, sizeof out->pmp_name[0]);
        if (!name[0] || !strncmp(name, "ECORE", 5) || !strncmp(name, "PCORE", 5)) continue;     // 每核的细分不要
        double scale = unit_scale_nj(it);
        if (!scale) continue;
        int64_t v = ior.SimpleGetIntegerValue(it, 0);
        out->pmp_nj[out->n_pmp++] = v > 0 ? (double)v * scale : 0;
    }
    if (d) CFRelease(d);
    return first ? 1 : 0;
}

// ---- HID 温度（私有接口，运行时加载）-----------------------------------------------------
typedef void *HIDClient;
typedef void *HIDService;
typedef void *HIDEvent;
static struct {
    HIDClient (*Create)(CFAllocatorRef);
    int (*SetMatching)(HIDClient, CFDictionaryRef);
    CFArrayRef (*CopyServices)(HIDClient);
    CFTypeRef (*CopyProperty)(HIDService, CFStringRef);
    HIDEvent (*CopyEvent)(HIDService, int64_t, int32_t, int64_t);
    double (*GetFloat)(HIDEvent, int32_t);
} hid;

double csys_hid_temperature(const char *prefix) {
    static int state;
    static HIDService svcs[16];
    static int n;
    static char want[64];
    if (!prefix || !prefix[0]) return -1;
    if (state && strcmp(want, prefix)) { state = 0; for (int i = 0; i < n; i++) CFRelease(svcs[i]); n = 0; }
    if (!state) {
        state = -1;
        strlcpy(want, prefix, sizeof want);
        void *h = dlopen("/System/Library/Frameworks/IOKit.framework/IOKit", RTLD_LAZY);
        if (!h) return -1;
        *(void **)&hid.Create = dlsym(h, "IOHIDEventSystemClientCreate");
        *(void **)&hid.SetMatching = dlsym(h, "IOHIDEventSystemClientSetMatching");
        *(void **)&hid.CopyServices = dlsym(h, "IOHIDEventSystemClientCopyServices");
        *(void **)&hid.CopyProperty = dlsym(h, "IOHIDServiceClientCopyProperty");
        *(void **)&hid.CopyEvent = dlsym(h, "IOHIDServiceClientCopyEvent");
        *(void **)&hid.GetFloat = dlsym(h, "IOHIDEventGetFloatValue");
        if (!hid.Create || !hid.SetMatching || !hid.CopyServices || !hid.CopyProperty || !hid.CopyEvent || !hid.GetFloat) return -1;
        int page = 0xff00, usage = 5;
        CFNumberRef pn = CFNumberCreate(NULL, kCFNumberIntType, &page), un = CFNumberCreate(NULL, kCFNumberIntType, &usage);
        const void *ks[2] = {CFSTR("PrimaryUsagePage"), CFSTR("PrimaryUsage")}, *vs[2] = {pn, un};
        CFDictionaryRef match = CFDictionaryCreate(NULL, ks, vs, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        HIDClient client = hid.Create(kCFAllocatorDefault);
        if (client) {
            hid.SetMatching(client, match);
            CFArrayRef all = hid.CopyServices(client);
            for (CFIndex i = 0; all && i < CFArrayGetCount(all) && n < 16; i++) {
                HIDService s = (HIDService)CFArrayGetValueAtIndex(all, i);
                CFTypeRef prod = hid.CopyProperty(s, CFSTR("Product"));
                char buf[96] = "";
                if (prod && CFGetTypeID(prod) == CFStringGetTypeID()) CFStringGetCString(prod, buf, sizeof buf, kCFStringEncodingUTF8);
                if (prod) CFRelease(prod);
                if (!strncmp(buf, prefix, strlen(prefix))) { CFRetain(s); svcs[n++] = s; }
            }
            if (all) CFRelease(all);
        }
        CFRelease(match); CFRelease(pn); CFRelease(un);
        state = 1;
    }
    if (state < 0) return -1;
    double best = -1;
    for (int i = 0; i < n; i++) {
        HIDEvent ev = hid.CopyEvent(svcs[i], 15, 0, 0);       // kIOHIDEventTypeTemperature
        if (!ev) continue;
        double v = hid.GetFloat(ev, 15 << 16);
        CFRelease(ev);
        if (v > 1 && v < 150 && v > best) best = v;
    }
    return best;
}
