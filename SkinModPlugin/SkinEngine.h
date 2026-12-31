#pragma once
#import <Foundation/Foundation.h>

@interface SkinItemModel : NSObject
@property (nonatomic, copy) NSString *skinKey;
@property (nonatomic, copy) NSString *name;
@property (nonatomic, copy) NSString *category;
@property (nonatomic, assign) uint32_t sourceItemId;
@property (nonatomic, assign) uint32_t targetSkinId;
@property (nonatomic, assign) uint64_t liveRamAddr; // 0 if preset, non-zero if discovered by RAM scan
@property (nonatomic, assign) BOOL enabled;
@end

@interface SkinEngine : NSObject
@property (nonatomic, readonly) NSArray<SkinItemModel *> *items;
@property (nonatomic, readonly) NSString *configPath;
@property (nonatomic, readonly) BOOL offsetsConfigured;
@property (nonatomic, readonly) NSUInteger scannedSlotCount;
@property (nonatomic, readonly) uint64_t lastLocalPlayerAddr;

+ (instancetype)shared;
- (BOOL)reloadConfigWithError:(NSString **)outError;
- (BOOL)saveConfig;
- (NSString *)scanAllLiveSkinsInRAM;
- (NSString *)loadAllSkinsPresetAndApply;
- (NSString *)applyEnabledSkins;
- (NSString *)restoreOriginalSkins;
@end
