#pragma once
#import <Foundation/Foundation.h>

typedef NS_ENUM(NSInteger, AimTargetBone) {
    AimTargetBoneHead  = 0, // 0x720
    AimTargetBoneNeck  = 1, // 0x728
    AimTargetBoneChest = 2, // 0x758
};

typedef NS_ENUM(NSInteger, AimTargetPriority) {
    AimTargetPriorityCrosshair = 0, // Closest angle to crosshair
    AimTargetPriorityDistance  = 1, // Closest 3D distance
};

@interface AimTargetEngine : NSObject

@property (nonatomic, assign) BOOL enabled;
@property (nonatomic, assign) BOOL showFovCircle;
@property (nonatomic, assign) BOOL espProStyle;
@property (nonatomic, assign) AimTargetBone targetBone;
@property (nonatomic, assign) AimTargetPriority priorityMode;
@property (nonatomic, assign) float fovDegrees;
@property (nonatomic, assign) float maxDistance;
@property (nonatomic, assign) float smoothness;
@property (nonatomic, assign) BOOL ignoreKnocked;
@property (nonatomic, assign) BOOL onlyWhenFiringOrScoping;
@property (nonatomic, assign, readonly) BOOL isLocked;
@property (nonatomic, copy, readonly) NSString *liveStatus;

+ (instancetype)shared;
- (void)saveSettings;

@end
