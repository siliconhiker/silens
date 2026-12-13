// AppleSMC 的最小读取接口。不需要 root，但进程不能开 App Sandbox。
#ifndef CSMC_H
#define CSMC_H
#include <stdint.h>

typedef struct { uint32_t dataSize, dataType; char dataAttributes; } smc_keyinfo_t;

/// 打开 AppleSMC。成功返回 0。重复调用没有副作用。
int smc_open(void);
/// SMC 里一共有多少个键（读 #KEY）。失败返回 0。
uint32_t smc_key_count(void);
/// 第 index 个键的四字符码。成功返回 0。
int smc_key_at(uint32_t index, uint32_t *key);
/// 键的类型和长度。成功返回 0。
int smc_key_info(uint32_t key, smc_keyinfo_t *info);
/// 读一个键的原始字节（最多 32 字节）。成功返回 0。
int smc_read(uint32_t key, const smc_keyinfo_t *info, uint8_t out[32]);
#endif
