// SMC 没有公开文档。下面这个调用结构体是各家开源工具（smcFanControl、macmon、stats）共用的写法，
// 字段顺序和对齐必须保持原样：内核里的驱动按同一份布局解读这 80 个字节。
#include "smc.h"
#include <IOKit/IOKitLib.h>
#include <string.h>

typedef struct { char major, minor, build, reserved[1]; uint16_t release; } smc_vers_t;
typedef struct { uint16_t version, length; uint32_t cpuPLimit, gpuPLimit, memPLimit; } smc_plimit_t;
typedef struct {
    uint32_t key; smc_vers_t vers; smc_plimit_t pLimitData; smc_keyinfo_t keyInfo;
    char result, status, data8; uint32_t data32; unsigned char bytes[32];
} smc_t;
enum { SMC_READ_BYTES = 5, SMC_READ_INDEX = 8, SMC_READ_KEYINFO = 9 };
#define FOURCC(a, b, c, d) (((uint32_t)(a) << 24) | ((b) << 16) | ((c) << 8) | (d))

static io_connect_t conn;

static int call(smc_t *in, smc_t *out) {
    size_t n = sizeof(*out);
    // 选择子 2 是 kSMCHandleYPCEvent：所有读写都走它，具体做什么由 data8 决定
    return IOConnectCallStructMethod(conn, 2, in, sizeof(*in), out, &n) || out->result;
}

int smc_open(void) {
    if (conn) return 0;
    io_service_t svc = IOServiceGetMatchingService(0, IOServiceMatching("AppleSMC"));
    if (!svc) return -1;
    kern_return_t kr = IOServiceOpen(svc, mach_task_self(), 0, &conn);
    IOObjectRelease(svc);
    if (kr) { conn = 0; return -1; }
    return 0;
}

int smc_key_info(uint32_t key, smc_keyinfo_t *info) {
    smc_t in = {0}, out = {0};
    in.key = key;
    in.data8 = SMC_READ_KEYINFO;
    if (!conn || call(&in, &out)) return -1;
    *info = out.keyInfo;
    return 0;
}

int smc_read(uint32_t key, const smc_keyinfo_t *info, uint8_t buf[32]) {
    smc_t in = {0}, out = {0};
    in.key = key;
    in.keyInfo = *info;
    in.data8 = SMC_READ_BYTES;
    if (!conn || call(&in, &out)) return -1;
    memcpy(buf, out.bytes, 32);
    return 0;
}

uint32_t smc_key_count(void) {
    smc_keyinfo_t info;
    uint8_t b[32];
    uint32_t key = FOURCC('#', 'K', 'E', 'Y');
    if (smc_key_info(key, &info) || smc_read(key, &info, b)) return 0;
    return ((uint32_t)b[0] << 24) | (b[1] << 16) | (b[2] << 8) | b[3];
}

int smc_key_at(uint32_t index, uint32_t *key) {
    smc_t in = {0}, out = {0};
    in.data8 = SMC_READ_INDEX;
    in.data32 = index;
    if (!conn || call(&in, &out)) return -1;
    *key = out.key;
    return 0;
}
