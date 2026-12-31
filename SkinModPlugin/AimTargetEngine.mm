#import "AimTargetEngine.h"
#import "MindzeBridge.h"
#include <math.h>
#include <vector>
#include <sys/stat.h>

struct Quat4 { float x, y, z, w; };

static inline bool isFiniteVec3(const MindzeVec3 &v) {
    return isfinite(v.x) && isfinite(v.y) && isfinite(v.z) &&
           (fabsf(v.x) > 0.001f || fabsf(v.y) > 0.001f || fabsf(v.z) > 0.001f);
}

static inline float vec3Dist(const MindzeVec3 &a, const MindzeVec3 &b) {
    float dx = a.x - b.x, dy = a.y - b.y, dz = a.z - b.z;
    return sqrtf(dx * dx + dy * dy + dz * dz);
}

// Unity left-handed LookRotation(forward, up=(0,1,0)) -> Quaternion (x, y, z, w)
static Quat4 lookRotationUnity(const MindzeVec3 &dir) {
    float len = sqrtf(dir.x * dir.x + dir.y * dir.y + dir.z * dir.z);
    if (len < 1e-5f) return {0.f, 0.f, 0.f, 1.f};
    float fx = dir.x / len, fy = dir.y / len, fz = dir.z / len;

    // right = normalize(cross(up(0,1,0), forward)) = (fz, 0, -fx)
    float rx = fz, ry = 0.f, rz = -fx;
    float rlen = sqrtf(rx * rx + rz * rz);
    if (rlen < 1e-5f) { rx = 1.f; rz = 0.f; }
    else { rx /= rlen; rz /= rlen; }

    // ortho up = cross(forward, right)
    float ux = fy * rz - fz * ry;
    float uy = fz * rx - fx * rz;
    float uz = fx * ry - fy * rx;

    float m00 = rx, m01 = ux, m02 = fx;
    float m10 = ry, m11 = uy, m12 = fy;
    float m20 = rz, m21 = uz, m22 = fz;

    float trace = m00 + m11 + m22;
    Quat4 q;
    if (trace > 0.f) {
        float s = sqrtf(trace + 1.f) * 2.f;
        q.w = 0.25f * s;
        q.x = (m21 - m12) / s;
        q.y = (m02 - m20) / s;
        q.z = (m10 - m01) / s;
    } else if (m00 > m11 && m00 > m22) {
        float s = sqrtf(1.f + m00 - m11 - m22) * 2.f;
        q.w = (m21 - m12) / s;
        q.x = 0.25f * s;
        q.y = (m01 + m10) / s;
        q.z = (m02 + m20) / s;
    } else if (m11 > m22) {
        float s = sqrtf(1.f + m11 - m00 - m22) * 2.f;
        q.w = (m02 - m20) / s;
        q.x = (m01 + m10) / s;
        q.y = 0.25f * s;
        q.z = (m12 + m21) / s;
    } else {
        float s = sqrtf(1.f + m22 - m00 - m11) * 2.f;
        q.w = (m10 - m01) / s;
        q.x = (m02 + m20) / s;
        q.y = (m12 + m21) / s;
        q.z = 0.25f * s;
    }
    return q;
}

static MindzeVec3 quatForward(const Quat4 &q) {
    return {
        2.f * (q.x * q.z + q.w * q.y),
        2.f * (q.y * q.z - q.w * q.x),
        1.f - 2.f * (q.x * q.x + q.y * q.y)
    };
}

@interface AimTargetEngine ()
@property (nonatomic, assign, readwrite) BOOL isLocked;
@property (nonatomic, copy, readwrite) NSString *liveStatus;
@end

@implementation AimTargetEngine {
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    uint64_t _lastLockedEnemy;
    int _reloadTickCounter;
}

+ (instancetype)shared {
    static AimTargetEngine *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [[AimTargetEngine alloc] init]; });
    return inst;
}

- (NSString *)configFilePath {
    // Shared world-readable/writable path so both Main App (mobile) and HUD Overlay (root) read the exact same config!
    return @"/tmp/mindze_aim_config.json";
}

- (instancetype)init {
    if ((self = [super init])) {
        _queue = dispatch_queue_create("com.skinmod.aimtarget", DISPATCH_QUEUE_SERIAL);
        _liveStatus = @"Tắt (Aim Silent giữ nguyên)";
        [self loadSettings];
        [self startLoop];
    }
    return self;
}

- (void)loadSettings {
    NSData *data = [NSData dataWithContentsOfFile:[self configFilePath]];
    if (data) {
        NSDictionary *d = [NSJSONSerialization JSONObjectWithData:data options:0 error:nil];
        if ([d isKindOfClass:[NSDictionary class]]) {
            _enabled                 = [d[@"enabled"] boolValue];
            _showFovCircle           = d[@"show_fov"] ? [d[@"show_fov"] boolValue] : YES;
            _espProStyle             = d[@"esp_pro"] ? [d[@"esp_pro"] boolValue] : YES;
            _targetBone              = (AimTargetBone)[d[@"bone"] integerValue];
            _priorityMode            = (AimTargetPriority)[d[@"priority"] integerValue];
            _fovDegrees              = d[@"fov"] ? [d[@"fov"] floatValue] : 30.0f;
            _maxDistance             = d[@"dist"] ? [d[@"dist"] floatValue] : 150.0f;
            _smoothness              = d[@"smooth"] ? [d[@"smooth"] floatValue] : 0.45f;
            _ignoreKnocked           = d[@"ign_knock"] ? [d[@"ign_knock"] boolValue] : YES;
            _onlyWhenFiringOrScoping = d[@"fire_only"] ? [d[@"fire_only"] boolValue] : NO;
            return;
        }
    }
    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    _enabled                 = [ud boolForKey:@"at_enabled"];
    _showFovCircle           = [ud objectForKey:@"at_show_fov"] ? [ud boolForKey:@"at_show_fov"] : YES;
    _espProStyle             = [ud objectForKey:@"at_esp_pro"] ? [ud boolForKey:@"at_esp_pro"] : YES;
    _targetBone              = (AimTargetBone)[ud integerForKey:@"at_bone"];
    _priorityMode            = (AimTargetPriority)[ud integerForKey:@"at_priority"];
    _fovDegrees              = [ud objectForKey:@"at_fov"] ? [ud floatForKey:@"at_fov"] : 30.0f;
    _maxDistance             = [ud objectForKey:@"at_dist"] ? [ud floatForKey:@"at_dist"] : 150.0f;
    _smoothness              = [ud objectForKey:@"at_smooth"] ? [ud floatForKey:@"at_smooth"] : 0.45f;
    _ignoreKnocked           = [ud objectForKey:@"at_ign_knock"] ? [ud boolForKey:@"at_ign_knock"] : YES;
    _onlyWhenFiringOrScoping = [ud objectForKey:@"at_fire_only"] ? [ud boolForKey:@"at_fire_only"] : NO;
}

- (void)saveSettings {
    NSDictionary *d = @{
        @"enabled": @(_enabled),
        @"show_fov": @(_showFovCircle),
        @"esp_pro": @(_espProStyle),
        @"bone": @(_targetBone),
        @"priority": @(_priorityMode),
        @"fov": @(_fovDegrees),
        @"dist": @(_maxDistance),
        @"smooth": @(_smoothness),
        @"ign_knock": @(_ignoreKnocked),
        @"fire_only": @(_onlyWhenFiringOrScoping),
    };
    NSData *json = [NSJSONSerialization dataWithJSONObject:d options:0 error:nil];
    if (json) {
        NSString *path = [self configFilePath];
        [json writeToFile:path atomically:YES];
        chmod(path.UTF8String, 0666);
    }

    NSUserDefaults *ud = [NSUserDefaults standardUserDefaults];
    [ud setBool:_enabled forKey:@"at_enabled"];
    [ud setBool:_showFovCircle forKey:@"at_show_fov"];
    [ud setBool:_espProStyle forKey:@"at_esp_pro"];
    [ud setInteger:_targetBone forKey:@"at_bone"];
    [ud setInteger:_priorityMode forKey:@"at_priority"];
    [ud setFloat:_fovDegrees forKey:@"at_fov"];
    [ud setFloat:_maxDistance forKey:@"at_dist"];
    [ud setFloat:_smoothness forKey:@"at_smooth"];
    [ud setBool:_ignoreKnocked forKey:@"at_ign_knock"];
    [ud setBool:_onlyWhenFiringOrScoping forKey:@"at_fire_only"];
    [ud synchronize];
}

- (NSString *)boneDisplayName {
    switch (_targetBone) {
        case AimTargetBoneNeck:  return @"Cổ (0x728)";
        case AimTargetBoneChest: return @"Ngực (0x758)";
        default:                 return @"Đầu (0x720)";
    }
}

- (void)startLoop {
    _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, 16 * NSEC_PER_MSEC),
                              16 * NSEC_PER_MSEC, 2 * NSEC_PER_MSEC);
    __weak AimTargetEngine *weakSelf = self;
    dispatch_source_set_event_handler(_timer, ^{
        [weakSelf tick];
    });
    dispatch_resume(_timer);
}

- (void)tick {
    if (++_reloadTickCounter >= 30) {
        _reloadTickCounter = 0;
        [self loadSettings];
    }
    if (!_enabled) {
        _lastLockedEnemy = 0;
        self.isLocked = NO;
        self.liveStatus = [NSString stringWithFormat:@"Tắt | Xương chọn: %@", [self boneDisplayName]];
        return;
    }

    // Mutual exclusion: turn off Aim Silent & KillGameAA so native Aim Assist stays active
    MindzeBridge::enforceAimTargetExclusivity();

    if (!MindzeBridge::isReady()) {
        self.isLocked = NO;
        self.liveStatus = @"Chờ KRW kích hoạt...";
        return;
    }

    uint64_t mg = MindzeBridge::liveMatchGame();
    uint64_t lp = MindzeBridge::liveLocalPlayer();
    if (!mg || !lp) {
        _lastLockedEnemy = 0;
        self.isLocked = NO;
        self.liveStatus = @"Đang chờ vào trận đấu...";
        return;
    }

    // Optional trigger check: firing (GO+0x1b0 = 0x48b4) or scoping (GO+0x1b8 = 0x48b5)
    if (_onlyWhenFiringOrScoping) {
        uint8_t firing = 0, scoping = 0;
        uint64_t offFire  = MindzeBridge::gameOffset(0x1b0);
        uint64_t offScope = MindzeBridge::gameOffset(0x1b8);
        if (offFire > 0 && offFire < 0x10000)  MindzeBridge::readMemory(lp + offFire, &firing, 1);
        if (offScope > 0 && offScope < 0x10000) MindzeBridge::readMemory(lp + offScope, &scoping, 1);
        if (!firing && !scoping) {
            _lastLockedEnemy = 0;
            self.isLocked = NO;
            self.liveStatus = [NSString stringWithFormat:@"Chờ bắn/ngắm | Mục tiêu: %@", [self boneDisplayName]];
            return;
        }
    }

    // Read LocalPlayer head position & current aim quaternion
    uint64_t lpHeadTr = MindzeBridge::getBoneTransform(lp, 0);
    MindzeVec3 camPos = MindzeBridge::getTransformPos(lpHeadTr);
    if (!isFiniteVec3(camPos)) {
        self.isLocked = NO;
        self.liveStatus = @"Chưa đọc được vị trí LocalPlayer";
        return;
    }

    Quat4 curQuat = {0.f, 0.f, 0.f, 1.f};
    uint64_t quatOff = MindzeBridge::gameOffset(0x140); // 0x68c
    if (!MindzeBridge::readMemory(lp + quatOff, &curQuat, sizeof(curQuat))) {
        return;
    }
    MindzeVec3 curFwd = quatForward(curQuat);

    // Traverse MatchGame Entity Dictionary: MatchGame + GO[0x298] (= 0x128) -> Dictionary<uint, Player>
    uint64_t dictOff = MindzeBridge::gameOffset(0x298); // 0x128
    uint64_t entriesOff = MindzeBridge::gameOffset(0x2a0); // 0x18
    uint64_t countOff = MindzeBridge::gameOffset(0x2a8); // 0x20
    uint64_t itemsDataOff = MindzeBridge::gameOffset(0x2b8); // 0x20
    uint64_t dictPtr = 0;
    uint64_t entriesPtr = 0;
    uint32_t entryCount = 0;

    uint64_t candidates[2] = { mg, MindzeBridge::liveMatchOuter() };
    for (int c = 0; c < 2; c++) {
        if (!MindzeBridge::isCanonicalUserAddr(candidates[c])) continue;
        uint64_t dp = 0;
        if (!MindzeBridge::readMemory(candidates[c] + dictOff, &dp, 8) || !MindzeBridge::isCanonicalUserAddr(dp)) continue;
        uint64_t ep = 0;
        uint32_t cnt = 0;
        MindzeBridge::readMemory(dp + entriesOff, &ep, 8);
        MindzeBridge::readMemory(dp + countOff, &cnt, 4);
        if (MindzeBridge::isCanonicalUserAddr(ep) && cnt > 0 && cnt <= 512) {
            dictPtr = dp;
            entriesPtr = ep;
            entryCount = cnt;
            break;
        }
    }
    if (!dictPtr || !MindzeBridge::isCanonicalUserAddr(entriesPtr) || entryCount == 0) {
        self.isLocked = NO;
        self.liveStatus = @"Đang tìm danh sách địch (0x128)...";
        return;
    }
    if (entryCount > 128) entryCount = 128;

    // LocalPlayer team check (GO+0x338 = 0x294)
    uint64_t teamOff = MindzeBridge::gameOffset(0x338);
    int32_t myTeam = -1;
    if (teamOff > 0 && teamOff < 0x4000) MindzeBridge::readMemory(lp + teamOff, &myTeam, 4);

    uint64_t bestEnemy = 0;
    MindzeVec3 bestPos = {0, 0, 0};
    float bestScore = 1e9f;
    float bestDist = 0.f;
    int scannedEnemies = 0;

    float cosMaxFov = cosf(_fovDegrees * (float)M_PI / 180.0f);

    for (uint32_t i = 0; i < entryCount; i++) {
        // IL2CPP Dictionary<K,V>.Entry stride = 0x18, key/hashCode >= 0 at +0x0, value at +0x10
        int32_t hashCode = -1;
        uint64_t enemy = 0;
        uint64_t entryBase = entriesPtr + itemsDataOff + (uint64_t)i * 0x18;
        if (!MindzeBridge::readMemory(entryBase, &hashCode, 4) || hashCode < 0) continue;
        if (!MindzeBridge::readMemory(entryBase + 0x10, &enemy, 8)) continue;
        if (!MindzeBridge::isCanonicalUserAddr(enemy) || enemy == lp) continue;

        if (myTeam >= 0 && teamOff > 0 && teamOff < 0x4000) {
            int32_t eTeam = -1;
            if (MindzeBridge::readMemory(enemy + teamOff, &eTeam, 4) && eTeam == myTeam) continue;
        }

        uint64_t tr = MindzeBridge::getBoneTransform(enemy, (int)_targetBone);
        if (!tr) continue;
        MindzeVec3 pos = MindzeBridge::getTransformPos(tr);
        if (!isFiniteVec3(pos)) continue;

        float dist = vec3Dist(camPos, pos);
        if (dist < 0.8f || dist > _maxDistance) continue;

        scannedEnemies++;
        MindzeVec3 dir = { pos.x - camPos.x, pos.y - camPos.y, pos.z - camPos.z };
        float dlen = sqrtf(dir.x * dir.x + dir.y * dir.y + dir.z * dir.z);
        if (dlen < 1e-4f) continue;
        float dot = (dir.x * curFwd.x + dir.y * curFwd.y + dir.z * curFwd.z) / dlen;
        if (dot < cosMaxFov) continue;

        float score = (_priorityMode == AimTargetPriorityCrosshair) ? (1.0f - dot) : dist;
        if (score < bestScore) {
            bestScore = score;
            bestEnemy = enemy;
            bestPos = pos;
            bestDist = dist;
        }
    }

    if (!bestEnemy) {
        _lastLockedEnemy = 0;
        self.isLocked = NO;
        self.liveStatus = [NSString stringWithFormat:@"Đang quét (%d địch) | %@", scannedEnemies, [self boneDisplayName]];
        return;
    }

    _lastLockedEnemy = bestEnemy;
    self.isLocked = YES;
    MindzeVec3 aimDir = { bestPos.x - camPos.x, bestPos.y - camPos.y, bestPos.z - camPos.z };
    Quat4 targetQ = lookRotationUnity(aimDir);
    float smooth = fminf(fmaxf(_smoothness, 0.05f), 0.74f);
    MindzeBridge::writeAimQuat(lp, targetQ.x, targetQ.y, targetQ.z, targetQ.w, smooth);

    self.liveStatus = [NSString stringWithFormat:@"ĐÃ KHÓA: %@ (%.1fm) | AA gốc: BẬT",
                       [self boneDisplayName], bestDist];
}

@end
