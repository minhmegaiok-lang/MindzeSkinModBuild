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
};

static const char *classifyFFItemId(uint32_t v) {
    if (v >= 203000001U && v <= 205999999U) return "outfit";
    if (v >= 211000001U && v <= 215999999U) return "outfit";
    if (v >= 201000001U && v <= 201999999U) return "bag";
    if (v >= 101000001U && v <= 109999999U) return "weapon";
    if (v >= 907000001U && v <= 907999999U) return "weapon";
    if (v >= 909000001U && v <= 909999999U) return "emote";
    return nullptr;
}

@implementation SkinEngine {
    NSMutableArray<SkinItemModel *> *_mutableItems;
    NSMutableDictionary *_rawConfig;
    std::vector<ScannedSkinSlot> _scannedSlots;
    std::unordered_map<uint64_t, uint32_t> _savedOriginals; // ramAddr -> original uint32_t
    uint64_t _lastLocalPlayerAddr;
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
- (BOOL)offsetsConfigured { return YES; } // Dynamic LocalPlayer RAM scan always ready when KRW is active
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
        // Always refresh if local copy is missing or older schema_version < 2
        BOOL shouldCopy = ![fm fileExistsAtPath:dst];
        if (!shouldCopy) {
            NSData *d = [NSData dataWithContentsOfFile:dst];
            NSDictionary *j = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
            NSInteger ver = [j[@"meta"][@"schema_version"] integerValue];
            if (ver < 2) shouldCopy = YES;
        }
        if (shouldCopy) {
            [fm removeItemAtPath:dst error:nil];
            [fm copyItemAtPath:bundled toPath:dst error:nil];
            return;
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
        if (m.liveRamAddr != 0) continue; // Keep JSON clean with presets only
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

- (void)scanRegion:(uint64_t)baseAddr size:(size_t)size seen:(std::unordered_set<uint64_t> &)seen {
    if (!MindzeBridge::isCanonicalUserAddr(baseAddr) || size == 0) return;
    std::vector<uint8_t> buf(size, 0);
    const size_t chunk = 256;
    for (size_t off = 0; off < size; off += chunk) {
        size_t len = (off + chunk <= size) ? chunk : (size - off);
        MindzeBridge::readMemory(baseAddr + off, buf.data() + off, len);
    }
    for (size_t off = 0; off + 4 <= size; off += 4) {
        uint32_t v = *reinterpret_cast<const uint32_t *>(buf.data() + off);
        const char *cat = classifyFFItemId(v);
        if (!cat) continue;
        uint64_t addr = baseAddr + off;
        if (seen.insert(addr).second) {
            _scannedSlots.push_back({ addr, v, cat });
            if (_scannedSlots.size() >= 192) return;
        }
    }
}

- (NSString *)scanAllLiveSkinsInRAM {
    if (!MindzeBridge::isReady()) {
        return @"KRW chưa sẵn sàng. Hãy bấm Kích hoạt và vào sảnh/trận Free Fire trước.";
    }
    uint64_t lp = MindzeBridge::liveLocalPlayer();
    _lastLocalPlayerAddr = lp;
    if (!lp) {
        return @"Chưa tìm thấy LocalPlayer (hãy vào sảnh hoặc trong trận Free Fire rồi bấm Load All Skin).";
    }

    _scannedSlots.clear();
    std::unordered_set<uint64_t> seenAddrs;
    std::unordered_set<uint64_t> visitedObjs;
    visitedObjs.insert(lp);

    // 3-level BFS pointer walk from LocalPlayer (up to 160 objects, 0x400 bytes each)
    std::vector<std::pair<uint64_t, int>> queue;
    queue.push_back({lp, 0});
    size_t qIdx = 0;

    while (qIdx < queue.size() && visitedObjs.size() < 160 && _scannedSlots.size() < 192) {
        uint64_t obj = queue[qIdx].first;
        int depth = queue[qIdx].second;
        qIdx++;

        size_t scanSz = (depth == 0) ? 0x1400 : 0x400;
        std::vector<uint8_t> buf(scanSz, 0);
        for (size_t off = 0; off < scanSz; off += 256) {
            size_t len = (off + 256 <= scanSz) ? 256 : (scanSz - off);
            MindzeBridge::readMemory(obj + off, buf.data() + off, len);
        }

        for (size_t off = 0; off + 4 <= scanSz; off += 4) {
            uint32_t v = *reinterpret_cast<const uint32_t *>(buf.data() + off);
            const char *cat = classifyFFItemId(v);
            if (cat) {
                uint64_t addr = obj + off;
                if (seenAddrs.insert(addr).second) {
                    _scannedSlots.push_back({ addr, v, cat });
                    if (_scannedSlots.size() >= 192) break;
                }
            }
        }

        if (depth < 2 && visitedObjs.size() < 160) {
            for (size_t off = 0x10; off + 8 <= scanSz; off += 8) {
                if (depth == 0 && (off == 0x508 || off == 0x510)) continue; // Skip nickname strings
                uint64_t ptr = *reinterpret_cast<const uint64_t *>(buf.data() + off);
                if (MindzeBridge::isCanonicalUserAddr(ptr) && visitedObjs.insert(ptr).second) {
                    queue.push_back({ptr, depth + 1});
                    if (visitedObjs.size() >= 160) break;
                }
            }
        }
    }

    // Remove old RAM-discovered rows and append fresh ones
    NSMutableIndexSet *toRemove = [NSMutableIndexSet indexSet];
    [_mutableItems enumerateObjectsUsingBlock:^(SkinItemModel *m, NSUInteger idx, BOOL *stop) {
        if (m.liveRamAddr != 0) [toRemove addIndex:idx];
    }];
    [_mutableItems removeObjectsAtIndexes:toRemove];

    int addedRows = 0;
    for (const auto &slot : _scannedSlots) {
        if (addedRows >= 64) break;
        SkinItemModel *m = [[SkinItemModel alloc] init];
        m.skinKey = [NSString stringWithFormat:@"ram_%llx", slot.ramAddr];
        m.name = [NSString stringWithFormat:@"RAM Live ID %u (0x%llx)", slot.origItemId, slot.ramAddr];
        m.category = [NSString stringWithUTF8String:slot.category];
        m.sourceItemId = slot.origItemId;
        m.targetSkinId = slot.origItemId;
        m.liveRamAddr = slot.ramAddr;
        m.enabled = NO;
        [_mutableItems addObject:m];
        addedRows++;
    }

    return [NSString stringWithFormat:@"Load All Skin xong!\nLocalPlayer: 0x%llx\nTìm thấy %zu slot skin sống trong RAM.",
            lp, _scannedSlots.size()];
}

- (NSString *)loadAllSkinsPresetAndApply {
    NSString *scanMsg = [self scanAllLiveSkinsInRAM];
    if (_scannedSlots.empty()) return scanMsg;

    // Enable top preset of each category if user hasn't enabled any yet
    BOOL anyEnabled = NO;
    for (SkinItemModel *m in _mutableItems) {
        if (m.liveRamAddr == 0 && m.enabled) { anyEnabled = YES; break; }
    }
    if (!anyEnabled) {
        NSMutableSet *pickedCats = [NSMutableSet set];
        for (SkinItemModel *m in _mutableItems) {
            if (m.liveRamAddr != 0) continue;
            if (![pickedCats containsObject:m.category]) {
                m.enabled = YES;
                [pickedCats addObject:m.category];
            }
        }
        [self saveConfig];
    }
    NSString *applyMsg = [self applyEnabledSkins];
    return [NSString stringWithFormat:@"%@\n%@", scanMsg, applyMsg];
}

- (NSString *)applyEnabledSkins {
    if (!MindzeBridge::isReady()) {
        return @"KRW chưa sẵn sàng (hãy bấm Kích hoạt & vào game trước).";
    }
    if (_scannedSlots.empty()) {
        [self scanAllLiveSkinsInRAM];
    }
    if (_scannedSlots.empty()) {
        return @"Chưa quét được slot skin nào trong RAM (hãy vào sảnh/trận Free Fire rồi bấm Load All Skin trước).";
    }

    std::unordered_map<uint32_t, uint32_t> exactMap;
    std::unordered_map<std::string, uint32_t> categoryFallback;
    for (SkinItemModel *m in _mutableItems) {
        if (!m.enabled || m.targetSkinId == 0) continue;
        if (m.sourceItemId != 0) exactMap[m.sourceItemId] = m.targetSkinId;
        if (m.category.length > 0 && m.liveRamAddr == 0) {
            categoryFallback[std::string(m.category.UTF8String)] = m.targetSkinId;
        }
    }
    if (exactMap.empty() && categoryFallback.empty()) {
        return @"Chưa bật skin nào trong danh sách.";
    }

    int applied = 0;
    for (const auto &slot : _scannedSlots) {
        uint32_t desired = 0;
        auto it = exactMap.find(slot.origItemId);
        if (it != exactMap.end()) {
            desired = it->second;
        } else {
            auto cit = categoryFallback.find(std::string(slot.category));
            if (cit != categoryFallback.end()) desired = cit->second;
        }
        if (desired == 0 || desired == slot.origItemId) continue;

        if (_savedOriginals.find(slot.ramAddr) == _savedOriginals.end()) {
            _savedOriginals[slot.ramAddr] = slot.origItemId;
        }
        if (MindzeBridge::writeMemory(slot.ramAddr, &desired, sizeof(desired))) {
            applied++;
        }
    }
    return [NSString stringWithFormat:@"Đã áp dụng %d/%zu slot skin trong RAM thành công.",
            applied, _scannedSlots.size()];
}

- (NSString *)restoreOriginalSkins {
    if (_savedOriginals.empty()) return @"Không có skin nào cần khôi phục.";
    if (!MindzeBridge::isReady()) return @"KRW chưa sẵn sàng để khôi phục.";
    int restored = 0;
    for (const auto &kv : _savedOriginals) {
        uint32_t orig = kv.second;
        if (MindzeBridge::writeMemory(kv.first, &orig, sizeof(orig))) restored++;
    }
    _savedOriginals.clear();
    return [NSString stringWithFormat:@"Đã khôi phục %d slot skin gốc.", restored];
}

@end
