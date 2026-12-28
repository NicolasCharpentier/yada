// Brings the model files to this Mac: one at a time, resumed where it stopped, checked, then renamed. A file
// under its final name is always whole. Everything that can come back by itself (network, disk space) is
// waited for; `ym_models_state` says what is going on.
#import <CommonCrypto/CommonDigest.h>
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <stdatomic.h>
#include <sys/clonefile.h>
#include <sys/file.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>
#include "bridge.h"

#ifndef RETRY_S
#define RETRY_S 2.0          // first wait, doubled up to eight times as long
#endif
#ifndef IDLE_S
#define IDLE_S 30.0          // without a byte for this long, the connection is given up and taken again
#endif
#ifndef SPARE
#define SPARE 500000000ull   // left free on the disk
#endif

enum { NOTHING, RUNNING, CHECKING, OFFLINE, LOW_DATA, FULL, BROKEN, HERE };   // mirrored in src/engine/download.blood

static atomic_int gStage;
static _Atomic uint64_t gDone, gTotal, gShort;   // bytes; gShort: to free on the disk
static _Atomic double gSpeed;                    // bytes per second, smoothed
static atomic_bool gBusy;

static void say(NSString *s) { yp_log_c([@"models: " stringByAppendingString:s].UTF8String); }
static void stage(int s) { if (atomic_exchange(&gStage, s) != s) yp_wake_up(); }
static void progress(uint64_t done) {
    uint64_t before = atomic_exchange(&gDone, done);
    if (before / 100000000 != done / 100000000) yp_wake_up();   // the menu shows tenths of a GB
}

@interface YadaModel : NSObject
@property NSString *path, *url, *sha;
@property uint64_t size;
@end
@implementation YadaModel
@end

typedef enum { WHOLE, CUT, CONSTRAINED, NO_SPACE, IMPOSSIBLE } Outcome;

// One request, from the end of what is already here.
@interface YadaTransfer : NSObject <NSURLSessionDataDelegate>
@property YadaModel *model;
@property int fd;
@property uint64_t have, base, received;   // base: bytes of the files before this one
@property Outcome outcome;
@property NSString *reason;
@property dispatch_semaphore_t end;
@end
@implementation YadaTransfer {
    double _since;
    uint64_t _window;
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)task didReceiveResponse:(NSURLResponse *)r completionHandler:(void (^)(NSURLSessionResponseDisposition))go {
    NSHTTPURLResponse *h = (NSHTTPURLResponse *)r;
    NSInteger code = h.statusCode;
    NSString *range = [h valueForHTTPHeaderField:@"Content-Range"];
    bool ok = code == 206 && [range hasPrefix:[NSString stringWithFormat:@"bytes %llu-", self.have]];
    if (code == 200 && (uint64_t)r.expectedContentLength == self.model.size) {   // no resuming here: from the start
        ok = ftruncate(self.fd, 0) == 0;
        self.have = 0;
    }
    if (!ok) self.reason = [NSString stringWithFormat:@"unexpected answer, HTTP %ld", (long)code];
    go(ok ? NSURLSessionResponseAllow : NSURLSessionResponseCancel);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data {
    if (self.outcome != CUT) return;
    if (self.have + data.length > self.model.size) {
        self.reason = @"more bytes than expected";
        ftruncate(self.fd, 0);
        [task cancel];
        return;
    }
    __block int error = 0;
    [data enumerateByteRangesUsingBlock:^(const void *p, NSRange r, BOOL *stop) {
        size_t written = 0;
        while (written < r.length) {
            ssize_t n = pwrite(self.fd, (const char *)p + written, r.length - written, (off_t)self.have);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) { error = errno ?: EIO; *stop = YES; return; }
            written += (size_t)n;
            self.have += (uint64_t)n;
        }
    }];
    if (error) {
        self.outcome = error == ENOSPC || error == EDQUOT ? NO_SPACE : IMPOSSIBLE;
        self.reason = @(strerror(error));
        [task cancel];
        return;
    }
    self.received += data.length;
    double t = NSProcessInfo.processInfo.systemUptime;
    if (_since == 0) _since = t;
    else _window += data.length;
    if (t - _since >= 1) {
        double now = (double)_window / (t - _since), before = atomic_load(&gSpeed);
        atomic_store(&gSpeed, before > 0 ? before * 0.85 + now * 0.15 : now);
        _since = t;
        _window = 0;
    }
    progress(self.base + self.have);
    stage(RUNNING);
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)e {
    if (self.outcome == CUT) {
        if (!e && self.have == self.model.size) self.outcome = WHOLE;
        else if ([e.userInfo[NSURLErrorNetworkUnavailableReasonKey] integerValue] == NSURLErrorNetworkUnavailableReasonConstrained && e.userInfo[NSURLErrorNetworkUnavailableReasonKey]) self.outcome = CONSTRAINED;
        // Never the URL: the redirected one is signed.
        if (!self.reason) self.reason = e ? [NSString stringWithFormat:@"%@ %ld", e.domain, (long)e.code] : @"cut short";
    }
    dispatch_semaphore_signal(self.end);
}
@end

static Outcome transfer(YadaModel *m, int fd, uint64_t have, uint64_t base, uint64_t *received) {
    NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    c.URLCache = nil;
    c.timeoutIntervalForRequest = IDLE_S;
    c.allowsConstrainedNetworkAccess = NO;   // Low Data Mode is a choice: 3 GB would ignore it
    YadaTransfer *t = [YadaTransfer new];
    t.model = m, t.fd = fd, t.have = have, t.base = base, t.outcome = CUT, t.end = dispatch_semaphore_create(0);
    NSURLSession *s = [NSURLSession sessionWithConfiguration:c delegate:t delegateQueue:nil];
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:m.url]];
    [r setValue:[NSString stringWithFormat:@"bytes=%llu-", have] forHTTPHeaderField:@"Range"];
    [r setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
    [[s dataTaskWithRequest:r] resume];
    dispatch_semaphore_wait(t.end, DISPATCH_TIME_FOREVER);
    [s finishTasksAndInvalidate];
    *received = t.received;
    if (t.outcome != WHOLE) say([NSString stringWithFormat:@"stopped at %llu MB (%@)", t.have / 1000000, t.reason]);
    return t.outcome;
}

static bool genuine(int fd, NSString *sha) {
    CC_SHA256_CTX c;
    CC_SHA256_Init(&c);
    size_t n = 4 << 20;
    char *b = malloc(n);
    off_t at = 0;
    ssize_t got;
    while ((got = pread(fd, b, n, at)) > 0) {
        CC_SHA256_Update(&c, b, (CC_LONG)got);
        at += got;
    }
    free(b);
    unsigned char d[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256_Final(d, &c);
    NSMutableString *s = [NSMutableString string];
    for (int i = 0; i < CC_SHA256_DIGEST_LENGTH; i++) [s appendFormat:@"%02x", d[i]];
    return got == 0 && [s isEqualToString:sha];
}

// What the disk lacks to hold `needed` more bytes. macOS empties its own caches if it has to; that count is 0
// on some external volumes, hence the plain one too.
static uint64_t lacking(NSString *folder, uint64_t needed) {
    NSNumber *n = nil;
    [[NSURL fileURLWithPath:folder] getResourceValue:&n forKey:NSURLVolumeAvailableCapacityForImportantUsageKey error:nil];
    struct statfs v;
    if (statfs(folder.fileSystemRepresentation, &v) != 0) return 0;
    uint64_t room = MAX(n.unsignedLongLongValue, (uint64_t)v.f_bavail * v.f_bsize);
    return room >= needed + SPARE ? 0 : needed + SPARE - room;
}

// 3 GB that can be downloaded again have no business in Time Machine.
static void spare_backups(NSString *folder) { [[NSURL fileURLWithPath:folder isDirectory:YES] setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil]; }

// Takes a model from the folder of earlier versions: an APFS clone, so at once, without using the disk twice, and
// without taking the file from whoever still reads it there. `size`: the one it must have, 0 for any.
uint32_t ym_models_adopt(const uint8_t *from, size_t nf, const uint8_t *to, size_t nt, uint64_t size) {
    @autoreleasepool {
        NSString *a = [[NSString alloc] initWithBytes:from length:nf encoding:NSUTF8StringEncoding], *b = [[NSString alloc] initWithBytes:to length:nt encoding:NSUTF8StringEncoding];
        struct stat f;
        if (stat(a.fileSystemRepresentation, &f) != 0 || !S_ISREG(f.st_mode) || (size && (uint64_t)f.st_size != size)) return 0;
        NSString *folder = b.stringByDeletingLastPathComponent;
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
        spare_backups(folder);
        if (clonefile(a.fileSystemRepresentation, b.fileSystemRepresentation, 0) != 0) return 0;
        say([b.lastPathComponent stringByAppendingString:@" taken from the former folder"]);
        return 1;
    }
}

// Until the file is here. False: it cannot be. `remaining`: bytes of the files after this one.
static bool bring(YadaModel *m, uint64_t base, uint64_t remaining) {
    NSString *folder = m.path.stringByDeletingLastPathComponent, *part = [m.path stringByAppendingString:@".part"];
    [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
    spare_backups(folder);
    double wait = RETRY_S;
    int damaged = 0;
    for (;;) {
        @autoreleasepool {
            if (access(m.path.fileSystemRepresentation, R_OK) == 0) return true;
            int fd = open(part.fileSystemRepresentation, O_RDWR | O_CREAT | O_CLOEXEC, 0644);
            if (fd < 0 && errno != ENOSPC) {
                say([NSString stringWithFormat:@"cannot write (%s)", strerror(errno)]);
                return false;
            }
            struct stat f = {0};
            if (fd >= 0) fstat(fd, &f);
            uint64_t have = (uint64_t)f.st_size, received = 0;
            if (fd >= 0 && flock(fd, LOCK_EX | LOCK_NB) != 0) {   // another Yada is at it
                close(fd);
                progress(base + have);
                [NSThread sleepForTimeInterval:RETRY_S];
                continue;
            }
            // Renamed by that other Yada between the two lines above: this is the finished file.
            if (fd >= 0 && access(m.path.fileSystemRepresentation, R_OK) == 0) { close(fd); return true; }
            if (have > m.size) { ftruncate(fd, 0); have = 0; }
            progress(base + have);
            uint64_t missing = lacking(folder, m.size - have + remaining);
            Outcome o = have == m.size ? WHOLE : fd < 0 || missing ? NO_SPACE : transfer(m, fd, have, base, &received);
            if (o == WHOLE) {
                if (!remaining) stage(CHECKING);
                if (genuine(fd, m.sha) && fsync(fd) == 0 && rename(part.fileSystemRepresentation, m.path.fileSystemRepresentation) == 0) {
                    close(fd);
                    say([m.path.lastPathComponent stringByAppendingString:@" is here"]);
                    return true;
                }
                say([m.path.lastPathComponent stringByAppendingString:@" arrived damaged"]);
                ftruncate(fd, 0);
                close(fd);
                if (++damaged == 3) return false;
                stage(RUNNING);
                continue;
            }
            if (fd >= 0) close(fd);
            if (o == IMPOSSIBLE) return false;
            if (received) wait = RETRY_S;
            if (o == NO_SPACE) {
                atomic_store(&gShort, MAX(missing, 100000000ull));
                stage(FULL);
            } else if (o == CONSTRAINED) stage(LOW_DATA);
            else if (!received) stage(OFFLINE);   // a mere cut is not worth a word
            [NSThread sleepForTimeInterval:wait];
            wait = MIN(wait * 2, RETRY_S * 8);
        }
    }
}

// `spec`: "path \t URL \t size \t SHA-256" per line. Returns at once; ignored while a download is under way.
void ym_models_fetch(const uint8_t *spec, size_t n) {
    @autoreleasepool {
        NSMutableArray<YadaModel *> *l = [NSMutableArray array];
        uint64_t total = 0;
        for (NSString *line in [[[NSString alloc] initWithBytes:spec length:n encoding:NSUTF8StringEncoding] componentsSeparatedByString:@"\n"]) {
            NSArray<NSString *> *c = [line componentsSeparatedByString:@"\t"];
            if (c.count != 4) continue;
            YadaModel *m = [YadaModel new];
            m.path = c[0], m.url = c[1], m.size = strtoull(c[2].UTF8String, NULL, 10), m.sha = c[3];
            total += m.size;
            [l addObject:m];
        }
        if (!l.count || atomic_exchange(&gBusy, true)) return;
        atomic_store(&gDone, 0);
        atomic_store(&gTotal, total);
        atomic_store(&gSpeed, 0);
        // What an earlier launch left counts from the first frame.
        struct stat f;
        if (stat([l[0].path stringByAppendingString:@".part"].fileSystemRepresentation, &f) == 0) atomic_store(&gDone, MIN((uint64_t)f.st_size, l[0].size));
        stage(RUNNING);
        say([NSString stringWithFormat:@"%lu to download, %llu MB, %llu already here", (unsigned long)l.count, total / 1000000, atomic_load(&gDone) / 1000000]);
        dispatch_async(dispatch_queue_create("yada.models", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_UTILITY, 0)), ^{
            // The Mac may dim its screen, not fall asleep on a download.
            id awake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiated reason:@"Downloading the speech models"];
            uint64_t base = 0;
            bool ok = true;
            for (YadaModel *m in l) {
                if (!(ok = bring(m, base, total - base - m.size))) break;
                base += m.size;
                progress(base);
            }
            [NSProcessInfo.processInfo endActivity:awake];
            atomic_store(&gBusy, false);
            stage(ok ? HERE : BROKEN);
        });
    }
}

// o: bytes here, bytes in all, bytes per second, bytes to free on the disk. Returns the stage.
uint32_t ym_models_state(double *o, size_t n) {
    if (n >= 4) {
        o[0] = (double)atomic_load(&gDone);
        o[1] = (double)atomic_load(&gTotal);
        o[2] = atomic_load(&gSpeed);
        o[3] = (double)atomic_load(&gShort);
    }
    return (uint32_t)atomic_load(&gStage);
}
