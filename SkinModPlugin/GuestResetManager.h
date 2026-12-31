#pragma once
#import <Foundation/Foundation.h>

@interface GuestResetResult : NSObject
@property (nonatomic, assign) BOOL success;
@property (nonatomic, assign) BOOL sandboxBlocked;
@property (nonatomic, copy) NSString *summary;
@property (nonatomic, copy) NSString *backupDirectory;
@end

@interface GuestResetManager : NSObject
+ (BOOL)isFreeFireRunning;
+ (GuestResetResult *)resetFreeFireGuestAccount;
@end
