// The life of the app on this Mac: opening at login, where its files are, and leaving without a trace.
#import <AppKit/AppKit.h>
#import <ServiceManagement/ServiceManagement.h>
#include <fcntl.h>
#include <spawn.h>
#include <unistd.h>
#include "bridge.h"

extern char **environ;

// ---- At login --------------------------------------------------------------------------------
// macOS holds the answer: the user can change it in System Settings too. 0 no, 1 yes, 2 to be allowed there.
uint32_t ys_login(void) {
    switch (SMAppService.mainAppService.status) {
    case SMAppServiceStatusEnabled: return 1;
    case SMAppServiceStatusRequiresApproval: return 2;
    default: return 0;
    }
}
void ys_login_set(uint32_t active) {
    @autoreleasepool {
        NSError *e = nil;
        SMAppService *s = SMAppService.mainAppService;
        BOOL ok = active ? [s registerAndReturnError:&e] : [s unregisterAndReturnError:&e];
        if (!ok) yp_log_c([NSString stringWithFormat:@"open at login: %@ %ld", e.domain, (long)e.code].UTF8String);
        if (active && s.status == SMAppServiceStatusRequiresApproval) [SMAppService openSystemSettingsLoginItems];
    }
}

// ---- Files -----------------------------------------------------------------------------------
void ys_show(const uint8_t *path, size_t n) {
    @autoreleasepool {
        NSString *p = [[NSString alloc] initWithBytes:path length:n encoding:NSUTF8StringEncoding];
        if (![NSFileManager.defaultManager fileExistsAtPath:p]) p = p.stringByDeletingLastPathComponent;
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[[NSURL fileURLWithPath:p]]];
    }
}

// ---- Leaving ---------------------------------------------------------------------------------
// Everything Yada or macOS on its behalf writes, all of it under names that are Yada's alone.
static NSArray<NSString *> *belongings(NSString *home, NSString *caches, NSString *ident) {
    NSString *l = [home stringByAppendingPathComponent:@"Library"];
    NSMutableArray *o = [NSMutableArray array];
    for (NSString *p in @[@"Application Support/yada", @"Logs/yada.log", @"Caches/ID", @"HTTPStorages/ID", @"HTTPStorages/ID.binarycookies", @"Preferences/ID.plist", @"Saved Application State/ID.savedState"])
        [o addObject:[l stringByAppendingPathComponent:[p stringByReplacingOccurrencesOfString:@"ID" withString:ident]]];
    if (caches.length) [o addObject:[caches stringByAppendingPathComponent:ident]];   // compiled shaders
    return o;
}

// A helper outlives the process `pid`: a download or a log line of its last moments must not bring a folder
// back. The permissions go before the app: macOS finds them through it.
static bool erase(pid_t pid, NSString *home, NSString *caches, NSString *ident, NSString *bundle) {
    if (!home.isAbsolutePath || home.length < 2 || ![ident hasPrefix:@"dev.yada."] || ![bundle.pathExtension isEqualToString:@"app"]) return false;
    static const char *script =
        "pid=$1 id=$2 app=$3 home=$4; shift 4\n"
        "n=0; while kill -0 \"$pid\" 2>/dev/null && [ $n -lt 100 ]; do sleep 0.1; n=$((n+1)); done\n"
        "/usr/bin/defaults delete \"$id\"\n"
        "/bin/rm -rf -- \"$@\"\n"
        "/usr/bin/tccutil reset All \"$id\"\n"
        "case \"$app\" in\n"
        "  /Applications/*|/Users/*/Applications/*)\n"
        "    /usr/bin/trash \"$app\" 2>/dev/null || /bin/rm -rf -- \"$app\"\n"
        "    ;;\n"
        "  *)\n"
        "    /bin/rm -rf -- \"$app\"\n"
        "    ;;\n"
        "esac\n";
    NSMutableArray<NSString *> *a = [@[@"/bin/sh", @"-c", @(script), @"yada-uninstall", [NSString stringWithFormat:@"%d", pid], ident, bundle, home] mutableCopy];
    [a addObjectsFromArray:belongings(home, caches, ident)];
    const char *argv[a.count + 1];
    for (NSUInteger i = 0; i < a.count; i++) argv[i] = a[i].fileSystemRepresentation;
    argv[2] = script;
    argv[a.count] = NULL;
    posix_spawnattr_t s;
    posix_spawnattr_init(&s);
    posix_spawnattr_setflags(&s, POSIX_SPAWN_SETSID);
    posix_spawn_file_actions_t f;
    posix_spawn_file_actions_init(&f);
    for (int i = 0; i < 3; i++) posix_spawn_file_actions_addopen(&f, i, "/dev/null", i ? O_WRONLY : O_RDONLY, 0);
    int e = posix_spawn(&(pid_t){0}, "/bin/sh", &f, &s, (char *const *)argv, environ);
    posix_spawn_file_actions_destroy(&f);
    posix_spawnattr_destroy(&s);
    return e == 0;
}

static NSString *shader_caches(void) {
    char o[1024];
    size_t n = confstr(_CS_DARWIN_USER_CACHE_DIR, o, sizeof o);
    return n && n <= sizeof o ? @(o) : @"";
}

// The caller quits right after. 0: nothing was touched, this is not an installed app.
uint32_t ys_uninstall(void) {
    @autoreleasepool {
        NSBundle *b = NSBundle.mainBundle;
        NSString *home = @(getenv("HOME") ?: "");
        if (!erase(getpid(), home.length ? home : NSHomeDirectory(), shader_caches(), b.bundleIdentifier ?: @"", b.bundlePath)) return 0;
        [SMAppService.mainAppService unregisterAndReturnError:nil];
        return 1;
    }
}
