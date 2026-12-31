#pragma once
#import <Foundation/Foundation.h>
#include <stdint.h>
#include <stddef.h>
#include <stdbool.h>
#include <pthread.h>
#include <mach-o/dyld.h>

// Verified unslid virtual addresses from Mindze.app/Mindze (ARM64)
static const uintptr_t kMindze_mem_read        = 0x100252690ULL;
static const uintptr_t kMindze_mem_write       = 0x10025278cULL;
static const uintptr_t kMindze_krw_is_ready    = 0x1002551ccULL;
static const uintptr_t kMindze_get_target_pid  = 0x10024c2acULL;
static const uintptr_t kMindze_get_base_addr   = 0x10024c430ULL;
static const uintptr_t kMindze_rw_mutex        = 0x1015b1e48ULL;

// Verified Mindze 1.135.1 GameOffsets table, live pointers, flags & bone helpers
static const uintptr_t kMindze_GameOffsets      = 0x1013d8338ULL;
static const uintptr_t kMindze_LocalPlayer_ptr  = 0x10154a930ULL;
static const uintptr_t kMindze_Flag_KillGameAA  = 0x1016d1c9fULL;
static const uintptr_t kMindze_Flag_Aimbot      = 0x1016d1ca0ULL;
static const uintptr_t kMindze_Flag_AimSilent   = 0x1016d1ca1ULL;
static const uintptr_t kMindze_Flag_AimSilent2  = 0x1016d1ca2ULL;

static const uintptr_t kMindze_GetMatchGame     = 0x10024a454ULL;
static const uintptr_t kMindze_GetMatchInner    = 0x10024a6b8ULL;
static const uintptr_t kMindze_GetLocalPlayer   = 0x10024a744ULL;
static const uintptr_t kMindze_GetHeadTransform = 0x10024add4ULL;
static const uintptr_t kMindze_GetNeckTransform = 0x10024ae00ULL;
static const uintptr_t kMindze_GetChestTransform= 0x10024ae2cULL;
static const uintptr_t kMindze_GetTransformPos  = 0x100252b84ULL;
static const uintptr_t kMindze_WriteAimQuat     = 0x100222a98ULL;

struct MindzeVec3 {
    float x;
    float y;
    float z;
};

typedef bool       (*MindzeMemReadFn)(uint64_t addr, void *buf, size_t len);
typedef bool       (*MindzeMemWriteFn)(uint64_t addr, const void *buf, size_t len);
typedef bool       (*MindzeBoolFn)(void);
typedef int        (*MindzePidFn)(void);
typedef uint64_t   (*MindzeU64Fn)(void);
typedef uint64_t   (*MindzeU64ArgFn)(uint64_t arg);
typedef MindzeVec3 (*MindzeTransformPosFn)(uint64_t transform);
typedef void       (*MindzeWriteAimQuatFn)(uint64_t localPlayer, int instant, int force,
                                           float qx, float qy, float qz, float qw, float smooth);

struct MindzeBridge {
    static intptr_t slide() {
        static intptr_t cached = 0;
        static dispatch_once_t onceToken;
        dispatch_once(&onceToken, ^{
            cached = _dyld_get_image_vmaddr_slide(0);
        });
        return cached;
    }

    static bool isCanonicalUserAddr(uint64_t addr) {
        return addr > 0x100000000ULL && addr < 0x0000800000000000ULL;
    }

    static bool isReady() {
        auto fn = reinterpret_cast<MindzeBoolFn>(kMindze_krw_is_ready + slide());
        return fn ? fn() : false;
    }

    static int targetPid() {
        auto fn = reinterpret_cast<MindzePidFn>(kMindze_get_target_pid + slide());
        return fn ? fn() : 0;
    }

    static uint64_t baseAddr() {
        auto fn = reinterpret_cast<MindzeU64Fn>(kMindze_get_base_addr + slide());
        return fn ? fn() : 0;
    }

    static uint64_t gameOffset(size_t byteOffset) {
        auto base = reinterpret_cast<const uint8_t *>(kMindze_GameOffsets + slide());
        return *reinterpret_cast<const uint64_t *>(base + byteOffset);
    }

    static uint64_t liveMatchGame() {
        if (!isReady()) return 0;
        uint64_t base = baseAddr();
        if (!isCanonicalUserAddr(base)) return 0;
        auto fn = reinterpret_cast<MindzeU64ArgFn>(kMindze_GetMatchGame + slide());
        uint64_t outer = fn ? fn(base) : 0;
        if (!isCanonicalUserAddr(outer)) return 0;
        auto fnInner = reinterpret_cast<MindzeU64ArgFn>(kMindze_GetMatchInner + slide());
        uint64_t inner = fnInner ? fnInner(outer) : 0;
        return isCanonicalUserAddr(inner) ? inner : outer;
    }

    static uint64_t liveMatchOuter() {
        if (!isReady()) return 0;
        uint64_t base = baseAddr();
        if (!isCanonicalUserAddr(base)) return 0;
        auto fn = reinterpret_cast<MindzeU64ArgFn>(kMindze_GetMatchGame + slide());
        uint64_t outer = fn ? fn(base) : 0;
        return isCanonicalUserAddr(outer) ? outer : 0;
    }

    static uint64_t liveLocalPlayer() {
        if (!isReady()) return 0;
        uint64_t lp = *reinterpret_cast<const volatile uint64_t *>(kMindze_LocalPlayer_ptr + slide());
        if (isCanonicalUserAddr(lp)) return lp;
        uint64_t mg = liveMatchGame();
        if (!mg) return 0;
        auto fn = reinterpret_cast<MindzeU64ArgFn>(kMindze_GetLocalPlayer + slide());
        lp = fn ? fn(mg) : 0;
        return isCanonicalUserAddr(lp) ? lp : 0;
    }

    static void setFlag(uintptr_t unslidAddr, uint8_t val) {
        *reinterpret_cast<volatile uint8_t *>(unslidAddr + slide()) = val;
    }

    static uint8_t getFlag(uintptr_t unslidAddr) {
        return *reinterpret_cast<const volatile uint8_t *>(unslidAddr + slide());
    }

    static void enforceAimTargetExclusivity() {
        // Keep native Free Fire Aim Assist ON (KillGameAA = 0) and disable Aim Silent / native Aimbot
        setFlag(kMindze_Flag_KillGameAA, 0);
        setFlag(kMindze_Flag_Aimbot, 0);
        setFlag(kMindze_Flag_AimSilent, 0);
        setFlag(kMindze_Flag_AimSilent2, 0);
    }

    static uint64_t getBoneTransform(uint64_t player, int boneIndex) {
        if (!isCanonicalUserAddr(player) || !isReady()) return 0;
        uintptr_t targetFn = kMindze_GetHeadTransform;
        if (boneIndex == 1) targetFn = kMindze_GetNeckTransform;
        else if (boneIndex == 2) targetFn = kMindze_GetChestTransform;
        auto fn = reinterpret_cast<MindzeU64ArgFn>(targetFn + slide());
        uint64_t tr = fn ? fn(player) : 0;
        return isCanonicalUserAddr(tr) ? tr : 0;
    }

    static MindzeVec3 getTransformPos(uint64_t transform) {
        MindzeVec3 zero = {0.f, 0.f, 0.f};
        if (!isCanonicalUserAddr(transform) || !isReady()) return zero;
        auto fn = reinterpret_cast<MindzeTransformPosFn>(kMindze_GetTransformPos + slide());
        return fn ? fn(transform) : zero;
    }

    static void writeAimQuat(uint64_t localPlayer, float qx, float qy, float qz, float qw, float smooth) {
        if (!isCanonicalUserAddr(localPlayer) || !isReady()) return;
        auto fn = reinterpret_cast<MindzeWriteAimQuatFn>(kMindze_WriteAimQuat + slide());
        if (fn) fn(localPlayer, 0, 0, qx, qy, qz, qw, smooth);
    }

    static bool readMemory(uint64_t addr, void *buf, size_t len) {
        if (!buf || len == 0 || !isCanonicalUserAddr(addr) || !isReady()) return false;
        auto mtx = reinterpret_cast<pthread_mutex_t *>(kMindze_rw_mutex + slide());
        auto fn  = reinterpret_cast<MindzeMemReadFn>(kMindze_mem_read + slide());
        pthread_mutex_lock(mtx);
        bool ok = fn(addr, buf, len);
        pthread_mutex_unlock(mtx);
        return ok;
    }

    static bool writeMemory(uint64_t addr, const void *buf, size_t len) {
        if (!buf || len == 0 || !isCanonicalUserAddr(addr) || !isReady()) return false;
        auto mtx = reinterpret_cast<pthread_mutex_t *>(kMindze_rw_mutex + slide());
        auto fn  = reinterpret_cast<MindzeMemWriteFn>(kMindze_mem_write + slide());
        pthread_mutex_lock(mtx);
        bool ok = fn(addr, buf, len);
        pthread_mutex_unlock(mtx);
        return ok;
    }
};
