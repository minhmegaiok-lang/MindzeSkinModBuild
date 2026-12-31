#import "GuestResetManager.h"
#include <sys/sysctl.h>
#include <errno.h>

@implementation GuestResetResult
@end

@implementation GuestResetManager

+ (BOOL)isFreeFireRunning {
    int mib[4] = { CTL_KERN, KERN_PROC, KERN_PROC_ALL, 0 };
    size_t size = 0;
    if (sysctl(mib, 4, NULL, &size, NULL, 0) != 0 || size == 0) return NO;

    struct kinfo_proc *procs = (struct kinfo_proc *)malloc(size);
    if (!procs) return NO;

    BOOL running = NO;
    if (sysctl(mib, 4, procs, &size, NULL, 0) == 0) {
        size_t count = size / sizeof(struct kinfo_proc);
        for (size_t i = 0; i < count; i++) {
            const char *name = procs[i].kp_proc.p_comm;
            if (strcasestr(name, "freefire") != NULL) {
                running = YES;
                break;
            }
        }
    }
    free(procs);
    return running;
}

+ (NSArray<NSString *> *)findFreeFireDataContainers:(BOOL *)outSandboxBlocked {
    NSFileManager *fm = [NSFileManager defaultManager];
    NSString *appsRoot = @"/var/mobile/Containers/Data/Application";
    NSError *err = nil;
    NSArray<NSString *> *uuids = [fm contentsOfDirectoryAtPath:appsRoot error:&err];
    if (!uuids) {
        if (outSandboxBlocked && (err.code == NSFileReadNoPermissionError || errno == EPERM || errno == EACCES)) {
            *outSandboxBlocked = YES;
        }
        return @[];
    }

    NSSet<NSString *> *targets = [NSSet setWithArray:@[
        @"com.dts.freefireth",
        @"com.dts.freefiremax"
    ]];
    NSMutableArray<NSString *> *found = [NSMutableArray array];
    for (NSString *uuid in uuids) {
        NSString *container = [appsRoot stringByAppendingPathComponent:uuid];
        NSString *metaPath = [container stringByAppendingPathComponent:@".com.apple.mobile_container_manager.metadata.plist"];
        NSDictionary *meta = [NSDictionary dictionaryWithContentsOfFile:metaPath];
        NSString *bundleId = meta[@"MCMMetadataIdentifier"];
        if (bundleId && [targets containsObject:bundleId]) {
            [found addObject:container];
        }
    }
    return found;
}

+ (GuestResetResult *)resetFreeFireGuestAccount {
    GuestResetResult *res = [[GuestResetResult alloc] init];

    if ([self isFreeFireRunning]) {
        res.success = NO;
        res.summary = @"Free Fire dang chay! Vui long vuot tat han game Free Fire truoc khi Reset Acc Khach.";
        return res;
    }

    BOOL sandboxBlocked = NO;
    NSArray<NSString *> *containers = [self findFreeFireDataContainers:&sandboxBlocked];
    if (sandboxBlocked) {
        res.success = NO;
        res.sandboxBlocked = YES;
        res.summary = @"Bi chan boi iOS Sandbox (app cai dang Jailed/Sideload khong duoc phep truy cap thu muc app khac).\n"
                      @"Giai phap: Cai Mindze bang TrollStore / Dopamine hoac chay script reset_ff_guest.sh trong Filza/NewTerm.";
        return res;
    }

    if (containers.count == 0) {
        res.success = NO;
        res.summary = @"Khong tim thay thu muc du lieu cua Free Fire (com.dts.freefireth / com.dts.freefiremax).";
        return res;
    }

    NSFileManager *fm = [NSFileManager defaultManager];
    NSDateFormatter *df = [[NSDateFormatter alloc] init];
    df.dateFormat = @"yyyyMMdd_HHmmss";
    NSString *docs = NSSearchPathForDirectoriesInDomains(NSDocumentDirectory, NSUserDomainMask, YES).firstObject;
    NSString *backupDir = [docs stringByAppendingPathComponent:[NSString stringWithFormat:@"FFGuestBackup_%@", [df stringFromDate:[NSDate date]]]];
    [fm createDirectoryAtPath:backupDir withIntermediateDirectories:YES attributes:nil error:nil];
    res.backupDirectory = backupDir;

    NSMutableArray<NSString *> *log = [NSMutableArray array];
    int removedFiles = 0;
    int cleanedKeys = 0;

    for (NSString *container in containers) {
        NSString *docDir = [container stringByAppendingPathComponent:@"Documents"];
        NSArray<NSString *> *docFiles = [fm contentsOfDirectoryAtPath:docDir error:nil];
        for (NSString *fname in docFiles) {
            if ([fname.lowercaseString hasPrefix:@"guest"] && [fname.lowercaseString hasSuffix:@".dat"]) {
                NSString *src = [docDir stringByAppendingPathComponent:fname];
                NSString *bak = [backupDir stringByAppendingPathComponent:fname];
                [fm copyItemAtPath:src toPath:bak error:nil];
                NSError *rmErr = nil;
                if ([fm removeItemAtPath:src error:&rmErr]) {
                    removedFiles++;
                    [log addObject:[NSString stringWithFormat:@"[OK] Da xoa %@", fname]];
                } else {
                    [log addObject:[NSString stringWithFormat:@"[ERR] %@: %@", fname, rmErr.localizedDescription]];
                }
            }
        }

        // Clean guest-related keys inside Free Fire preferences plist (with backup)
        NSString *prefsDir = [container stringByAppendingPathComponent:@"Library/Preferences"];
        NSArray<NSString *> *plists = [fm contentsOfDirectoryAtPath:prefsDir error:nil];
        for (NSString *pf in plists) {
            if (![pf hasPrefix:@"com.dts.freefire"] || ![pf hasSuffix:@".plist"]) continue;
            NSString *pPath = [prefsDir stringByAppendingPathComponent:pf];
            NSMutableDictionary *dict = [NSMutableDictionary dictionaryWithContentsOfFile:pPath];
            if (!dict) continue;

            [fm copyItemAtPath:pPath toPath:[backupDir stringByAppendingPathComponent:pf] error:nil];
            NSMutableArray<NSString *> *toRemove = [NSMutableArray array];
            for (NSString *k in dict.allKeys) {
                NSString *lk = k.lowercaseString;
                if ([lk containsString:@"guest"] || [lk containsString:@"open_id"] || [lk containsString:@"garena_uid"]) {
                    [toRemove addObject:k];
                }
            }
            if (toRemove.count > 0) {
                [dict removeObjectsForKeys:toRemove];
                if ([dict writeToFile:pPath atomically:YES]) {
                    cleanedKeys += (int)toRemove.count;
                    [log addObject:[NSString stringWithFormat:@"[OK] Xoa %lu key khach trong %@", (unsigned long)toRemove.count, pf]];
                }
            }
        }
    }

    res.success = (removedFiles > 0 || cleanedKeys > 0);
    if (log.count == 0) {
        res.summary = @"Khong tim thay file guest*.dat hoac key khach nao (co the acc khach da sach).";
    } else {
        res.summary = [NSString stringWithFormat:@"%@\n\nBackup luu tai:\n%@", [log componentsJoinedByString:@"\n"], backupDir];
    }
    return res;
}

@end
