// Microphone capture through CoreAudio (AudioQueue, 16 kHz float, mixed down to mono). Follows the
// chosen microphone, or the macOS default one while it is unplugged, and restarts if it goes silent.
//
// Everything that opens or closes an audio queue goes through the `worker` dispatch queue: closing
// returns at once, and the next opening waits for the closing to finish.
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>
#include <pthread.h>
#include "bridge.h"

#define RATE 16000
#define AUDIO_FRAME 160                 // 10 ms
#define BUFFERS 8
#define RING (RATE * 120)       // two minutes
#define SILENT_S 3.0                // with no buffer for this long, the microphone is lost

double yp_now(void);

static float gRing[RING];
static uint64_t gWritten, gRead;
static uint64_t gDictation;          // owner of the samples, even after closing
static uint64_t gSession;         // current capture; changes on every opening
static BOOL gIsActive, gLost;       // gLost: to be reported to the reader once
static double gReceived;              // last buffer received
static pthread_mutex_t gM = PTHREAD_MUTEX_INITIALIZER;
static pthread_cond_t gC = PTHREAD_COND_INITIALIZER;

// Only touched from `worker`.
static AudioQueueRef gQueue;
static UInt32 gChannels;
static AudioObjectID gMic;
static dispatch_source_t gSleeping;
static BOOL gFaulted;

// Trials: a WAV in place of the microphone, at real-time pace.
static float *gFake;
static size_t gFakeN;
static double gFakeEnd;           // time its last sample was delivered, 0 before that

static dispatch_queue_t worker(void) {
    static dispatch_queue_t q;
    static dispatch_once_t one;
    dispatch_once(&one, ^{ q = dispatch_queue_create("yada.mic", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INTERACTIVE, 0)); });
    return q;
}

// `p`: `n` frames of `channels` interleaved samples.
static void push_by(uint64_t session, const float *p, size_t n, UInt32 channels) {
    pthread_mutex_lock(&gM);
    if (gIsActive && session == gSession) {
        for (size_t i = 0; i < n; i++) {
            float x = 0;
            for (UInt32 c = 0; c < channels; c++) x += p[i * channels + c];
            gRing[gWritten++ % RING] = x / channels;
        }
        if (gWritten - gRead > RING) gRead = gWritten - RING;
        gReceived = yp_now();
        pthread_cond_broadcast(&gC);
    }
    pthread_mutex_unlock(&gM);
}
static void received(void *u, AudioQueueRef q, AudioQueueBufferRef b, const AudioTimeStamp *t, UInt32 np, const AudioStreamPacketDescription *d) {
    AudioStreamBasicDescription f;
    UInt32 n = sizeof f;
    if (AudioQueueGetProperty(q, kAudioQueueProperty_StreamDescription, &f, &n) == 0 && f.mBytesPerFrame) push_by((uint64_t)u, b->mAudioData, b->mAudioDataByteSize / f.mBytesPerFrame, f.mChannelsPerFrame);
    AudioQueueEnqueueBuffer(q, b, 0, NULL);
}

static AudioObjectID default_mic(void) {
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectID id = kAudioObjectUnknown;
    UInt32 n = sizeof id;
    return AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &n, &id) ? kAudioObjectUnknown : id;
}
static NSString *text_of(AudioObjectID id, AudioObjectPropertySelector what) {
    AudioObjectPropertyAddress a = {what, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    CFStringRef s = NULL;
    UInt32 n = sizeof s;
    return AudioObjectGetPropertyData(id, &a, 0, NULL, &n, &s) || !s ? @"" : CFBridgingRelease(s);
}
static UInt32 channels_of(AudioObjectID id) {
    AudioObjectPropertyAddress a = {kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput, kAudioObjectPropertyElementMain};
    UInt32 n = 0, total = 0;
    if (AudioObjectGetPropertyDataSize(id, &a, 0, NULL, &n) || !n) return 0;
    AudioBufferList *l = malloc(n);
    if (AudioObjectGetPropertyData(id, &a, 0, NULL, &n, l) == 0) for (UInt32 i = 0; i < l->mNumberBuffers; i++) total += l->mBuffers[i].mNumberChannels;
    free(l);
    return total;
}

// The microphone chosen in the settings, by its permanent identifier; nil: the default one.
// Only touched from `worker`.
static NSString *gChosen;
static AudioObjectID chosen_mic(void) {
    if (!gChosen) return kAudioObjectUnknown;
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectID id = kAudioObjectUnknown;
    UInt32 n = sizeof id;
    CFStringRef uid = (__bridge CFStringRef)gChosen;
    if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof uid, &uid, &n, &id)) return kAudioObjectUnknown;
    return id != kAudioObjectUnknown && channels_of(id) ? id : kAudioObjectUnknown;
}
static AudioObjectID wanted_mic(void) {
    AudioObjectID id = chosen_mic();
    return id == kAudioObjectUnknown ? default_mic() : id;
}
// Empty: the default one. Applies at once, even during a dictation.
void ym_mic_choose(const uint8_t *p, size_t n) {
    NSString *s = n ? [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding] : nil;
    dispatch_async(worker(), ^{ gChosen = s; });
}
// One "identifier \t name" line per microphone, after a first line with the name of the default one.
size_t ym_mic_list(uint8_t *o, size_t no) {
    @autoreleasepool {
        AudioObjectPropertyAddress a = {kAudioHardwarePropertyDevices, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        UInt32 n = 0;
        NSString *(^clean)(NSString *) = ^(NSString *s) { return [[s componentsSeparatedByCharactersInSet:NSCharacterSet.controlCharacterSet] componentsJoinedByString:@" "]; };
        AudioObjectID d = default_mic();
        NSMutableArray<NSString *> *l = [NSMutableArray arrayWithObject:d == kAudioObjectUnknown ? @"" : clean(text_of(d, kAudioObjectPropertyName))];
        if (!AudioObjectGetPropertyDataSize(kAudioObjectSystemObject, &a, 0, NULL, &n) && n) {
            NSMutableData *ids = [NSMutableData dataWithLength:n];
            AudioObjectID *id = ids.mutableBytes;
            if (AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &n, id)) n = 0;
            for (UInt32 i = 0; i < n / sizeof *id; i++) {
                AudioObjectPropertyAddress h = {kAudioDevicePropertyIsHidden, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
                UInt32 hidden = 0, t = sizeof hidden;
                AudioObjectGetPropertyData(id[i], &h, 0, NULL, &t, &hidden);
                NSString *uid = text_of(id[i], kAudioDevicePropertyDeviceUID), *name = clean(text_of(id[i], kAudioObjectPropertyName));
                // macOS makes temporary aggregates of its own.
                if (hidden || !channels_of(id[i]) || !uid.length || !name.length || [name hasPrefix:@"CADefaultDevice"] || ![clean(uid) isEqualToString:uid]) continue;
                [l addObject:[NSString stringWithFormat:@"%@\t%@", uid, name]];
            }
        }
        // Whole lines only.
        size_t k = 0;
        for (NSString *s in l) {
            size_t m = strlen(s.UTF8String);
            if (k + m + 1 > no) break;
            if (s != l.firstObject) o[k++] = '\n';
            memcpy(o + k, s.UTF8String, m);
            k += m;
        }
        return k;
    }
}

static void close_queue(void) {
    if (!gQueue) return;
    AudioQueueStop(gQueue, true);
    AudioQueueDispose(gQueue, true);
    gQueue = NULL;
}
// `uid`: nil for the default microphone.
static OSStatus open_channels(uint64_t session, UInt32 channels, NSString *uid) {
    AudioStreamBasicDescription f = {.mSampleRate = RATE, .mFormatID = kAudioFormatLinearPCM, .mFormatFlags = kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, .mBytesPerPacket = 4 * channels, .mFramesPerPacket = 1, .mBytesPerFrame = 4 * channels, .mChannelsPerFrame = channels, .mBitsPerChannel = 32};
    OSStatus s = AudioQueueNewInput(&f, received, (void *)session, NULL, NULL, 0, &gQueue);
    if (s) { gQueue = NULL; return s; }
    if (uid) {
        CFStringRef u = (__bridge CFStringRef)uid;
        s = AudioQueueSetProperty(gQueue, kAudioQueueProperty_CurrentDevice, &u, sizeof u);
    }
    for (int i = 0; i < BUFFERS && !s; i++) {
        AudioQueueBufferRef b;
        s = AudioQueueAllocateBuffer(gQueue, AUDIO_FRAME * f.mBytesPerFrame, &b);
        if (!s) s = AudioQueueEnqueueBuffer(gQueue, b, 0, NULL);
    }
    if (!s) s = AudioQueueStart(gQueue, NULL);
    if (s) close_queue();
    return s;
}
// Opens the wanted microphone. Averages its two channels; a single one otherwise, or if macOS refuses.
static OSStatus open_queue(uint64_t session) {
    gMic = wanted_mic();
    if (gMic == kAudioObjectUnknown) return kAudioHardwareBadDeviceError;
    gChannels = channels_of(gMic);
    NSString *uid = gMic == chosen_mic() ? gChosen : nil;
    OSStatus s = gChannels == 2 ? open_channels(session, 2, uid) : -1;
    if (s) s = open_channels(session, 1, uid);
    // The chosen one is there but does not open: better the default one than nothing.
    return s && uid ? open_channels(session, 1, nil) : s;
}

// Twice a second during capture: has the wanted microphone changed, or gone silent?
static void stay_awake(uint64_t session) {
    pthread_mutex_lock(&gM);
    BOOL live_one = gIsActive && session == gSession;
    BOOL silent = yp_now() - gReceived > SILENT_S;
    pthread_mutex_unlock(&gM);
    if (!live_one) return;
    AudioObjectID id = wanted_mic();
    if (!gFaulted && !silent && (id == gMic || id == kAudioObjectUnknown)) return;
    close_queue();
    BOOL was = gFaulted;
    gFaulted = open_queue(session) != 0;
    pthread_mutex_lock(&gM);
    gReceived = yp_now();
    if (gFaulted && !was && session == gSession) gLost = YES;
    pthread_cond_broadcast(&gC);
    pthread_mutex_unlock(&gM);
    if (!gFaulted) yp_log_c("mic: resumed");
}
static void start_sleep_watch(uint64_t session, void (^gesture)(void), double period) {
    gSleeping = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, worker());
    dispatch_source_set_timer(gSleeping, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(period * NSEC_PER_SEC)), (uint64_t)(period * NSEC_PER_SEC), NSEC_PER_MSEC);
    dispatch_source_set_event_handler(gSleeping, gesture);
    dispatch_resume(gSleeping);
}

// 0: capture started. -1: permission missing (nothing is requested here). Otherwise: OSStatus.
int32_t ym_mic_start(uint64_t dictation) {
    BOOL fake = gFake != NULL;
    if (!fake && [AVCaptureDevice authorizationStatusForMediaType:AVMediaTypeAudio] != AVAuthorizationStatusAuthorized) return -1;
    pthread_mutex_lock(&gM);
    if (gIsActive) { pthread_mutex_unlock(&gM); return 0; }
    uint64_t session = ++gSession;
    gDictation = dictation;
    gWritten = gRead = 0;
    gIsActive = YES;
    gLost = NO;
    gReceived = yp_now();
    gFakeEnd = 0;
    pthread_mutex_unlock(&gM);
    __block OSStatus s = 0;
    dispatch_sync(worker(), ^{
        gFaulted = NO;
        if (fake) {
            double start = yp_now();
            __block size_t delivered = 0;
            start_sleep_watch(session, ^{
                size_t of = (size_t)((yp_now() - start) * RATE) / AUDIO_FRAME * AUDIO_FRAME;
                if (of >= gFakeN) of = gFakeN;
                if (of == delivered) return;
                push_by(session, gFake + delivered, of - delivered, 1);
                delivered = of;
                if (delivered == gFakeN) { pthread_mutex_lock(&gM); gFakeEnd = start + (double)gFakeN / RATE; pthread_mutex_unlock(&gM); }
            }, 0.005);
        } else {
            s = open_queue(session);
            if (!s) start_sleep_watch(session, ^{ stay_awake(session); }, 0.5);
        }
    });
    if (s) {
        pthread_mutex_lock(&gM);
        gIsActive = NO;
        pthread_cond_broadcast(&gC);
        pthread_mutex_unlock(&gM);
    }
    return s;
}
// No more sound enters once this returns; the hardware closes just after, without making anyone wait.
void ym_mic_stop(void) {
    pthread_mutex_lock(&gM);
    BOOL is_active = gIsActive;
    gIsActive = NO;
    pthread_cond_broadcast(&gC);
    pthread_mutex_unlock(&gM);
    if (!is_active) return;
    dispatch_async(worker(), ^{
        if (gSleeping) dispatch_source_cancel(gSleeping);
        gSleeping = nil;
        close_queue();
    });
}
uint64_t ym_mic_session(void) {
    pthread_mutex_lock(&gM);
    uint64_t s = gSession;
    pthread_mutex_unlock(&gM);
    return s;
}
// Waits up to `ms` for `n` samples to be there, and returns at most `n`. 0: nothing in time.
// -1: this capture is over. -2: microphone lost (reported once; the capture tries to resume).
int64_t ym_mic_read(uint64_t session, float *o, size_t n, uint32_t ms) {
    double end = yp_now() + ms / 1000.0;
    int64_t k = 0;
    pthread_mutex_lock(&gM);
    while (gIsActive && session == gSession && !gLost && gWritten - gRead < n) {
        double remaining = end - yp_now();
        if (remaining <= 0) break;
        struct timespec d = {(time_t)remaining, (long)((remaining - (time_t)remaining) * 1e9)};
        pthread_cond_timedwait_relative_np(&gC, &gM, &d);
    }
    if (!gIsActive || session != gSession) k = -1;
    else if (gLost) { gLost = NO; k = -2; }
    else while (gRead < gWritten && k < (int64_t)n) o[k++] = gRing[gRead++ % RING];
    pthread_mutex_unlock(&gM);
    return k;
}

// Copy on request after closing, before the next opening. The ring also keeps silences and the
// last frames received since the engine's last read.
NSData *ym_mic_copy(uint64_t dictation) {
    NSData *copied = nil;
    pthread_mutex_lock(&gM);
    if (!gIsActive && dictation && gDictation == dictation && gWritten > 0) {
        size_t n = MIN(gWritten, RING), start = (gWritten - n) % RING;
        NSMutableData *pcm = [NSMutableData dataWithCapacity:n * sizeof(float)];
        [pcm appendBytes:gRing + start length:(n - start) * sizeof(float)];
        if (start) [pcm appendBytes:gRing length:start * sizeof(float)];
        copied = pcm;
    }
    pthread_mutex_unlock(&gM);
    return copied;
}

// ---- Trials -------------------------------------------------------------------------------------

// Later captures will read `pcm`; empty: back to the real microphone. Not during a capture.
void ym_mic_simulate(const float *pcm, size_t n) {
    dispatch_sync(worker(), ^{
        free(gFake);
        gFake = NULL;
        gFakeN = n;
        if (n) { gFake = malloc(n * 4); memcpy(gFake, pcm, n * 4); }
    });
}
// End time of the simulated WAV, 0 if it is not over.
double ym_mic_end(void) {
    pthread_mutex_lock(&gM);
    double f = gFakeEnd;
    pthread_mutex_unlock(&gM);
    return f;
}
// Pretends the microphone has changed: the capture must restart by itself.
void ym_mic_change(void) { dispatch_sync(worker(), ^{ gMic = kAudioObjectUnknown; }); }
