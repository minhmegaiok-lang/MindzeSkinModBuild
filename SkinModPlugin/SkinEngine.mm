#import "SkinEngine.h"
#import "MindzeBridge.h"
#include <unordered_map>
#include <unordered_set>
#include <vector>

@implementation SkinItemModel
@end

struct ScannedSkinSlot {
    uint64_t ramAddr;
    uint32_t origItemId;
    const char *category;
    const char *slotLabel;
};

// Verified Free Fire 1.135.1 offsets from COW.GamePlay.Player & AvatarManager
static const uint64_t kPlayer_AvatarManager     = 0x710ULL;
static const uint64_t kAvatarMgr_NeedRebind     = 0x38ULL;
static const uint64_t kAvatarMgr_PAvatarData    = 0xb0ULL;
static const uint64_t kAvatarMgr_AvatarSuit     = 0x188ULL;
static const uint64_t kPAvatar_ListOffset       = 0x18ULL; // List<uint32_t>
static const uint64_t kList_Items               = 0x10ULL; // uint32_t[]
static const uint64_t kList_Size                = 0x18ULL; // int32_t

@implementation SkinEngine {
    NSMutableArray<SkinItemModel *> *_mutableItems;
    NSMutableDictionary *_rawConfig;
    std::vector<ScannedSkinSlot> _scannedSlots;
    std::unordered_map<uint64_t, uint32_t> _savedOriginals;
    uint64_t _lastLocalPlayerAddr;
    uint64_t _lastAvatarMgrAddr;
}

+ (instancetype)shared {
    static SkinEngine *inst = nil;
    static dispatch_once_t onceToken;
    dispatch_once(&onceToken, ^{ inst = [[SkinEngine alloc] init]; });
    return inst;
}

- (instancetype)init {
    if ((self = [super init])) {
        _mutableItems = [NSMutableArray array];
        [self ensureConfigExists];
        [self reloadConfigWithError:nil];
    }
    return self;
}

- (NSArray<SkinItemModel *> *)items { return [_mutableItems copy]; }
- (BOOL)offsetsConfigured { return YES; }
- (NSUInteger)scannedSlotCount { return _scannedSlots.size(); }
- (uint64_t)lastLocalPlayerAddr { return _lastLocalPlayerAddr; }

- (NSString *)configPath {
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *dir = [docs stringByAppendingPathComponent:@"SkinModPlugin"];
    [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:nil];
    return [dir stringByAppendingPathComponent:@"skins.json"];
}

- (void)ensureConfigExists {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *dst = [self configPath];
    NSString *bundled = [[NSBundle mainBundle] pathForResource:@"skins" ofType:@"json"];
    if (bundled && [fm fileExistsAtPath:bundled]) {
        BOOL shouldCopy = ![fm fileExistsAtPath:dst];
        if (!shouldCopy) {
            NSData *d = [NSData dataWithContentsOfFile:dst];
            NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            if ([j[@"meta"][@"schema_version"] integerValue] < 2) shouldCopy = YES;
        }
        if (shouldCopy) {
            [fm removeItemAtPath:dst error:nil];
            [fm copyItemAtPath:bundled toPath:dst error:nil];
        }
    }
}

- (BOOL)reloadConfigWithError:(NSString **)outError {
    NSData *data = [NSData dataWithContentsOfFile:[self configPath]];
    if (!data) {
        if (outError) *outError = @"Không đọc được file skins.json";
        return NO;
    }
    NSError *err = nil;
    id parsed = [NSJSONSerialization JSONObjectWithData:data options:NSJSONReadingMutableContainers error:&err];
    if (![parsed isKindOfClass:[NSMutableDictionary class]]) {
        if (outError) *outError = err.localizedDescription ?: @"JSON không hợp lệ";
        return NO;
    }
    _rawConfig = (NSMutableDictionary *)parsed;
    [_mutableItems removeAllObjects];
    NSArray *arr = _rawConfig[@"skins"];
    if ([arr isKindOfClass:[NSArray class]]) {
        for (NSDictionary *entry in arr) {
            if (![entry isKindOfClass:[NSDictionary class]]) continue;
            SkinItemModel *m = [[SkinItemModel alloc] init];
            m.skinKey      = [entry[@"id"] isKindOfClass:[NSString class]] ? entry[@"id"] : @"";
            m.name         = [entry[@"name"] isKindOfClass:[NSString class]] ? entry[@"name"] : m.skinKey;
            m.category     = [entry[@"category"] isKindOfClass:[NSString class]] ? entry[@"category"] : @"outfit";
            m.sourceItemId = [entry[@"source_item_id"] unsignedIntValue];
            m.targetSkinId = [entry[@"target_skin_id"] unsignedIntValue];
            m.enabled      = [entry[@"enabled"] boolValue];
            [_mutableItems addObject:m];
        }
    }
    return YES;
}

- (BOOL)saveConfig {
    if (!_rawConfig) return NO;
    NSMutableArray *arr = [NSMutableArray arrayWithCapacity:_mutableItems.count];
    for (SkinItemModel *m in _mutableItems) {
        if (m.liveRamAddr != 0) continue;
        [arr addObject:@{
            @"id": m.skinKey ?: @"",
            @"name": m.name ?: @"",
            @"category": m.category ?: @"outfit",
            @"source_item_id": @(m.sourceItemId),
            @"target_skin_id": @(m.targetSkinId),
            @"enabled": @(m.enabled)
        }];
    }
    _rawConfig[@"skins"] = arr;
    NSData *json = [NSJSONSerialization dataWithJSONObject:_rawConfig options:NSJSONWritingPrettyPrinted error:nil];
    return json && [json writeToFile:[self configPath] atomically:YES];
}

- (void)addSlot:(uint64_t)addr val:(uint32_t)val cat:(const char *)cat label:(const char *)lbl seen:(std::unordered_set<uint64_t> &)seen {
    if (val < 100000000U || val > 999999999U) return;
    if (seen.insert(addr).second) {
        _scannedSlots.push_back({ addr, val, cat, lbl });
    }
}

- (NSString *)scanAllLiveSkinsInRAM {
    if (!MindzeBridge::isReady()) {
        return @"KRW chưa sẵn sàng. Hãy bấm Kích hoạt và vào trận/đảo chờ Free Fire trước.";
    }
    uint64_t lp = MindzeBridge::liveLocalPlayer();
    _lastLocalPlayerAddr = lp;
    if (!lp) {
        return @"Chưa tìm thấy LocalPlayer (hãy vào trận hoặc đảo chờ Free Fire trước).";
    }

    _scannedSlots.clear();
    _lastAvatarMgrAddr = 0;
    std::unordered_set<uint64_t> seen;

    uint64_t avatarMgr = 0;
    MindzeBridge::readMemory(lp + kPlayer_AvatarManager, &avatarMgr, 8);
    if (MindzeBridge::isCanonicalUserAddr(avatarMgr)) {
        _lastAvatarMgrAddr = avatarMgr;

        // 1. Read m_AvatarSuit (AvatarManager + 0x188)
        uint64_t suitPtr = 0;
        MindzeBridge::readMemory(avatarMgr + kAvatarMgr_AvatarSuit, &suitPtr, 8);
        if (MindzeBridge::isCanonicalUserAddr(suitPtr)) {
            struct { uint64_t off; const char *lbl; } suitFields[] = {
                {0x24, "HeadSlot"}, {0x28, "ChestSlot"}, {0x2c, "LegsSlot"},
                {0x30, "FeetSlot"}, {0x34, "HeadAdd"},   {0x10, "SuitID"}
            };
            for (auto &sf : suitFields) {
                uint32_t v = 0;
                if (MindzeBridge::readMemory(suitPtr + sf.off, &v, 4)) {
                    [self addSlot:(suitPtr + sf.off) val:v cat:"outfit" label:sf.lbl seen:seen];
                }
            }
        }

        // 2. Read m_PAvatarData (AvatarManager + 0xb0) -> List<uint32_t> at +0x18 & +0x20
        uint64_t pAvatar = 0;
        MindzeBridge::readMemory(avatarMgr + kAvatarMgr_PAvatarData, &pAvatar, 8);
        if (MindzeBridge::isCanonicalUserAddr(pAvatar)) {
            uint64_t listOffs[2] = { 0x18, 0x20 };
            for (uint64_t lo : listOffs) {
                uint64_t listPtr = 0;
                if (!MindzeBridge::readMemory(pAvatar + lo, &listPtr, 8) || !MindzeBridge::isCanonicalUserAddr(listPtr)) continue;
                uint64_t itemsArr = 0;
                uint32_t count = 0;
                MindzeBridge::readMemory(listPtr + kList_Items, &itemsArr, 8);
                MindzeBridge::readMemory(listPtr + kList_Size, &count, 4);
                if (!MindzeBridge::isCanonicalUserAddr(itemsArr) || count == 0 || count > 64) continue;
                for (uint32_t i = 0; i < count; i++) {
                    uint64_t elemAddr = itemsArr + 0x20 + (uint64_t)i * 4;
                    uint32_t itemId = 0;
                    if (MindzeBridge::readMemory(elemAddr, &itemId, 4)) {
                        const char *cat = (itemId >= 201000000U && itemId <= 201999999U) ? "bag" : "outfit";
                        [self addSlot:elemAddr val:itemId cat:cat label:"PAvatarItem" seen:seen];
                    }
                }
            }
        }
    }

    // Remove old RAM rows & append newly discovered slots
    NSMutableIndexSet *toRemove = [NSMutableIndexSet indexSet];
    [_mutableItems enumerateObjectsUsingBlock:^(SkinItemModel *m, NSUInteger idx, BOOL *stop) {
        if (m.liveRamAddr != 0) [toRemove addIndex:idx];
    }];
    [_mutableItems removeObjectsAtIndexes:toRemove];

    for (const auto &slot : _scannedSlots) {
        SkinItemModel *m = [[SkinItemModel alloc] init];
        m.skinKey = [NSString stringWithFormat:@"ram_%llx", slot.ramAddr];
        m.name = [NSString stringWithFormat:@"%s: %u (0x%llx)", slot.slotLabel, slot.origItemId, slot.ramAddr];
        m.category = [NSString stringWithUTF8String:slot.category];
        m.sourceItemId = slot.origItemId;
        m.targetSkinId = slot.origItemId;
        m.liveRamAddr = slot.ramAddr;
        m.enabled = NO;
        [_mutableItems addObject:m];
    }

    return [NSString stringWithFormat:@"Quét xong!\nLocalPlayer: 0x%llx\nAvatarManager: 0x%llx\nTìm thấy %zu slot đồ sống trong RAM.",
            lp, _lastAvatarMgrAddr, _scannedSlots.size()];
}

- (NSString *)loadAllSkinsPresetAndApply {
    NSString *scanMsg = [self scanAllLiveSkinsInRAM];
    if (_scannedSlots.empty()) return scanMsg;
    return [NSString stringWithFormat:@"%@\n%@", scanMsg, [self applyEnabledSkins]];
}

- (NSString *)applyEnabledSkins {
    if (!MindzeBridge::isReady()) return @"KRW chưa sẵn sàng.";
    if (_scannedSlots.empty()) [self scanAllLiveSkinsInRAM];
    if (_scannedSlots.empty()) return @"Chưa tìm thấy slot AvatarManager trong RAM (hãy vào đảo chờ/trận trước).";

    std::unordered_map<std::string, uint32_t> catDesired;
    std::unordered_map<uint32_t, uint32_t> exactDesired;
    for (SkinItemModel *m in _mutableItems) {
        if (!m.enabled || m.targetSkinId == 0) continue;
        if (m.sourceItemId != 0) exactDesired[m.sourceItemId] = m.targetSkinId;
        if (m.category.length > 0 && m.liveRamAddr == 0) {
            catDesired[std::string(m.category.UTF8String)] = m.targetSkinId;
        }
    }
    if (exactDesired.empty() && catDesired.empty()) return @"Chưa bật skin nào trong danh sách.";

    int applied = 0;
    for (const auto &slot : _scannedSlots) {
        uint32_t desired = 0;
        auto it = exactDesired.find(slot.origItemId);
        if (it != exactDesired.end()) desired = it->second;
        else {
            auto cit = catDesired.find(std::string(slot.category));
            if (cit != catDesired.end()) desired = cit->second;
        }
        if (desired == 0 || desired == slot.origItemId) continue;
        if (_savedOriginals.find(slot.ramAddr) == _savedOriginals.end()) {
            _savedOriginals[slot.ramAddr] = slot.origItemId;
        }
        if (MindzeBridge::writeMemory(slot.ramAddr, &desired, sizeof(desired))) applied++;
    }

    // Trigger AvatarManager->NeedRebindOnCharacterUpdate (+0x38) = 1
    if (applied > 0 && MindzeBridge::isCanonicalUserAddr(_lastAvatarMgrAddr)) {
        uint8_t one = 1;
        MindzeBridge::writeMemory(_lastAvatarMgrAddr + kAvatarMgr_NeedRebind, &one, 1);
    }

    return [NSString stringWithFormat:@"Đã ghi %d/%zu slot vào AvatarManager (+Rebind).", applied, _scannedSlots.size()];
}

- (NSString *)restoreOriginalSkins {
    if (_savedOriginals.empty()) return @"Không có skin nào cần khôi phục.";
    if (!MindzeBridge::isReady()) return @"KRW chưa sẵn sàng.";
    int restored = 0;
    for (const auto &kv : _savedOriginals) {
        uint32_t orig = kv.second;
        if (MindzeBridge::writeMemory(kv.first, &orig, sizeof(orig))) restored++;
    }
    if (restored > 0 && MindzeBridge::isCanonicalUserAddr(_lastAvatarMgrAddr)) {
        uint8_t one = 1;
        MindzeBridge::writeMemory(_lastAvatarMgrAddr + kAvatarMgr_NeedRebind, &one, 1);
    }
    _savedOriginals.clear();
    return [NSString stringWithFormat:@"Đã khôi phục %d slot gốc.", restored];
}

@end
