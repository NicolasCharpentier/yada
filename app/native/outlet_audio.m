// Optional diagnostics for the outlet. The client chooses no path and receives no audio.
// The French names "audio-prise" and "Prise-…" are the on-disk format.
#import <Foundation/Foundation.h>
#include <sys/stat.h>
#include "bridge.h"

NSData *ym_mic_copy(uint64_t dictation);

static NSString *folder;
static dispatch_queue_t writing;

void yr_audio_folder(NSString *base) {
    folder = [base stringByAppendingPathComponent:@"audio-prise"];
    writing = dispatch_queue_create("yada.outlet-audio", DISPATCH_QUEUE_SERIAL);
}

// Mono 16 kHz PCM WAV, same levels as in the microphone ring. Apple Silicon Mac, little-endian.
static NSData *wav(NSData *pcm) {
    const float *sound = pcm.bytes;
    uint32_t n = (uint32_t)(pcm.length / sizeof(float));
    struct {
        char riff[4]; uint32_t size;
        char wave[4], fmt[4]; uint32_t sizeFmt;
        uint16_t format, channels;
        uint32_t rate, flow;
        uint16_t alignment, bits;
        char data[4]; uint32_t octets;
    } header = { "RIFF", 36 + n * 2, "WAVE", "fmt ", 16, 1, 1, 16000, 32000, 2, 16, "data", n * 2 };
    static_assert(sizeof header == 44);
    NSMutableData *audio = [NSMutableData dataWithLength:sizeof header + n * 2];
    memcpy(audio.mutableBytes, &header, sizeof header);
    int16_t *output = (int16_t *)((uint8_t *)audio.mutableBytes + sizeof header);
    for (uint32_t i = 0; i < n; i++)
        output[i] = (int16_t)lrintf(fmaxf(-32768, fminf(32767, sound[i] * 32768)));
    return audio;
}

static BOOL save(NSData *pcm, NSDate *date) {
    NSFileManager *fm = NSFileManager.defaultManager;
    const char *file_path = folder.fileSystemRepresentation;
    if (mkdir(file_path, 0700) && errno != EEXIST) return NO;
    struct stat st;
    if (lstat(file_path, &st) || !S_ISDIR(st.st_mode) || st.st_uid != getuid() || (st.st_mode & 0077)) return NO;
    NSURL *base = [NSURL fileURLWithPath:folder isDirectory:YES];
    [base setResourceValue:@YES forKey:NSURLIsExcludedFromBackupKey error:nil];

    NSDateFormatter *format = [NSDateFormatter new];
    format.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    format.dateFormat = @"'Prise-'yyyy-MM-dd HH.mm.ss.SSS'.wav'";
    NSString *name = [format stringFromDate:date];
    NSString *output = [folder stringByAppendingPathComponent:name];
    if ([fm fileExistsAtPath:output] ||
        ![fm createFileAtPath:output contents:wav(pcm) attributes:@{NSFilePosixPermissions:@0600}]) return NO;

    // Only touch files that follow our naming convention, never the folder's other files.
    NSArray *names = [fm contentsOfDirectoryAtPath:folder error:nil];
    if (!names) return NO;
    NSPredicate *outlet = [NSPredicate predicateWithFormat:@"SELF MATCHES %@", @"Prise-[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}\\.[0-9]{2}\\.[0-9]{2}\\.[0-9]{3}\\.wav"];
    NSArray *sorted_list = [[names filteredArrayUsingPredicate:outlet] sortedArrayUsingSelector:@selector(compare:)];
    for (NSUInteger i = 0; i + 30 < sorted_list.count; i++) {
        NSString *old = [folder stringByAppendingPathComponent:sorted_list[i]];
        if (unlink(old.fileSystemRepresentation)) return NO;
    }
    return YES;
}

void yr_record(uint64_t dictation) {
    NSData *pcm = ym_mic_copy(dictation);
    if (!pcm.length) return;
    NSDate *date = NSDate.date;
    dispatch_async(writing, ^{
        @autoreleasepool {
            if (!save(pcm, date)) yp_log_c("outlet: could not keep the last 30 WAV files");
        }
    });
}
