// The outlet's WebSocket server (OUTLET.md), on 127.0.0.1 only. It translates JSON <-> requests and
// messages; all the rules are in src/outlet/outlet.blood.
// The protocol is in French (types, fields, codes, messages): other apps depend on it.
#import <AppKit/AppKit.h>
#import <Network/Network.h>
#include "bridge.h"

void yr_audio_folder(NSString *base);

#define SILENCE_MS 1200
#define WAIT_MS 8000
#define MAX_DURATION_MS 600000
#define MAX_SIZE 4096           // of one message; `MAX_TEXT` in outlet.blood
#define TICK_MS 40
#define PENDING_LEVELS 8      // slow client: levels are skipped, never text

@interface YadaClient : NSObject
@property uint64_t id;
@property nw_connection_t link;
@property BOOL admitted;             // has given the right token
@property int pending;
@end
@implementation YadaClient
@end

// Everything except gRequests is only touched from this queue.
static dispatch_queue_t queue(void) {
    static dispatch_queue_t q;
    static dispatch_once_t one;
    dispatch_once(&one, ^{ q = dispatch_queue_create("yada.outlet", dispatch_queue_attr_make_with_qos_class(NULL, QOS_CLASS_USER_INTERACTIVE, 0)); });
    return q;
}
static nw_listener_t gServer;
static NSMutableDictionary<NSNumber *, YadaClient *> *gClients;
static uint64_t gLast;
static NSString *gToken;
static NSMutableArray<NSArray *> *gRequests;
static NSObject *gLock;

__attribute__((constructor)) static void prepare(void) {
    gClients = [NSMutableDictionary dictionary];
    gRequests = [NSMutableArray array];
    gLock = [NSObject new];
}

static void request(uint32_t category, uint64_t client, int64_t silence, int64_t waiting, int64_t fault, NSString *text) {
    NSData *t = [text ?: @"" dataUsingEncoding:NSUTF8StringEncoding] ?: NSData.data;
    @synchronized(gLock) { [gRequests addObject:@[@(category), @(client), @(silence), @(waiting), @(fault), t]]; }
    yp_wake_up();
}
uint32_t yr_next(int64_t *n, size_t nn, uint8_t *o, size_t no) {
    @autoreleasepool {
        NSArray *d;
        @synchronized(gLock) {
            d = gRequests.firstObject;
            if (d) [gRequests removeObjectAtIndex:0];
        }
        if (!d || nn < 5) return 0;
        for (int i = 0; i < 4; i++) n[i] = [d[i + 1] longLongValue];
        NSData *t = d[5];
        n[4] = (int64_t)MIN(t.length, no);
        memcpy(o, t.bytes, (size_t)n[4]);
        return [d[0] unsignedIntValue];
    }
}

static void send_message(YadaClient *c, NSDictionary *m, BOOL then_close) {
    NSData *j = [NSJSONSerialization dataWithJSONObject:m options:NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:nil];
    if (!j) return;
    dispatch_data_t d = dispatch_data_create(j.bytes, j.length, queue(), DISPATCH_DATA_DESTRUCTOR_DEFAULT);
    nw_content_context_t x = nw_content_context_create("text");
    nw_content_context_set_metadata_for_protocol(x, nw_ws_create_metadata(nw_ws_opcode_text));
    c.pending++;
    nw_connection_send(c.link, d, x, true, ^(nw_error_t e) {
        c.pending--;
        if (then_close) nw_connection_cancel(c.link);
    });
}
static NSDictionary *error(NSString *code, NSString *message, BOOL end) { return @{@"type": @"erreur", @"code": code, @"message": message, @"fin": @(end)}; }

// A duration from the message, bounded; absent: `fallback`. -1: unreadable.
static int64_t duration(NSDictionary *m, NSString *name, int64_t fallback) {
    id v = m[name];
    if (!v) return fallback;
    if (![v isKindOfClass:NSNumber.class]) return -1;
    double x = [v doubleValue];
    return x >= 0 && x <= MAX_DURATION_MS ? (int64_t)x : -1;
}

static void read_message(YadaClient *c, NSData *raw) {
    NSDictionary *m = [NSJSONSerialization JSONObjectWithData:raw options:0 error:nil];
    if (![m isKindOfClass:NSDictionary.class]) m = @{};
    if (!c.admitted) {
        c.admitted = [m[@"jeton"] isKindOfClass:NSString.class] && [m[@"jeton"] isEqualToString:gToken];
        if (!c.admitted) { send_message(c, error(@"jeton", @"Jeton absent ou faux", YES), YES); return; }
    }
    NSString *type = [m[@"type"] isKindOfClass:NSString.class] ? m[@"type"] : @"";
    if ([type isEqualToString:@"demarrer"]) {
        int64_t s = duration(m, @"fin_silence_ms", SILENCE_MS), a = duration(m, @"attente_ms", WAIT_MS);
        if (s < 0 || a < 0) send_message(c, error(@"demande", @"Durée invalide", YES), NO);
        else if (m[@"enregistrer"] && m[@"enregistrer"] != @YES && m[@"enregistrer"] != @NO)
            send_message(c, error(@"demande", @"enregistrer doit être un booléen", YES), NO);
        else if (m[@"simuler"] || m[@"simuler_erreur"]) {
            NSString *text = m[@"simuler"] ?: @"", *fault = m[@"simuler_erreur"] ?: @"";
            int64_t p = [@[@"", @"occupe", @"moteur"] indexOfObject:fault];
            if (![text isKindOfClass:NSString.class] || p == NSNotFound) send_message(c, error(@"demande", @"Simulation invalide", YES), NO);
            else request(5, c.id, s, a, p, text);
        } else request(m[@"enregistrer"] == @YES ? 6 : 1, c.id, s, a, 0, nil);
    } else if ([type isEqualToString:@"arreter"]) request(2, c.id, 0, 0, 0, nil);
    else if ([type isEqualToString:@"annuler"]) request(3, c.id, 0, 0, 0, nil);
    else send_message(c, error(@"demande", @"Message inconnu", NO), NO);
}
static void receive(YadaClient *c) {
    nw_connection_receive_message(c.link, ^(dispatch_data_t d, nw_content_context_t x, bool complete, nw_error_t e) {
        nw_protocol_metadata_t p = x ? nw_content_context_copy_protocol_metadata(x, nw_protocol_copy_ws_definition()) : nil;
        if (e || !p || nw_ws_metadata_get_opcode(p) == nw_ws_opcode_close) { nw_connection_cancel(c.link); return; }
        if (nw_ws_metadata_get_opcode(p) == nw_ws_opcode_text) read_message(c, d ? (NSData *)d : NSData.data);
        receive(c);
    });
}
static void welcome_in(nw_connection_t link) {
    YadaClient *c = [YadaClient new];
    c.id = ++gLast;
    c.link = link;
    gClients[@(c.id)] = c;
    nw_connection_set_queue(link, queue());
    nw_connection_set_state_changed_handler(link, ^(nw_connection_state_t s, nw_error_t e) {
        if (s == nw_connection_state_failed) nw_connection_cancel(link);
        if (s != nw_connection_state_cancelled || !gClients[@(c.id)]) return;
        [gClients removeObjectForKey:@(c.id)];
        request(4, c.id, 0, 0, 0, nil);
    });
    nw_connection_start(link);
    receive(c);
}

// The token survives restarts: other programs can keep it in their configuration.
// The French key "jeton" is the on-disk format.
static NSString *token(NSString *file) {
    NSData *d = [NSData dataWithContentsOfFile:file];
    NSDictionary *m = d ? [NSJSONSerialization JSONObjectWithData:d options:0 error:nil] : nil;
    if ([m isKindOfClass:NSDictionary.class] && [m[@"jeton"] isKindOfClass:NSString.class] && [m[@"jeton"] length] >= 32) return m[@"jeton"];
    uint8_t o[24];
    arc4random_buf(o, sizeof o);
    NSMutableString *s = [NSMutableString string];
    for (size_t i = 0; i < sizeof o; i++) [s appendFormat:@"%02x", o[i]];
    return s;
}
static void publish(NSString *file, uint32_t port) {
    NSData *d = [NSJSONSerialization dataWithJSONObject:@{@"url": [NSString stringWithFormat:@"ws://127.0.0.1:%u", port], @"jeton": gToken} options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys | NSJSONWritingWithoutEscapingSlashes error:nil];
    // Created as 0600: at no point can another account read it.
    NSString *fresh = [file stringByAppendingString:@".neuf"];
    [NSFileManager.defaultManager removeItemAtPath:fresh error:nil];
    if (![NSFileManager.defaultManager createFileAtPath:fresh contents:d attributes:@{NSFilePosixPermissions: @0600}] || rename(fresh.fileSystemRepresentation, file.fileSystemRepresentation)) yp_log_c("outlet: could not write the token");
}

void yr_open(uint32_t port, const uint8_t *p, size_t n) {
    NSString *file = [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
    yr_audio_folder(file.stringByDeletingLastPathComponent);
    dispatch_async(queue(), ^{
        gToken = token(file);
        nw_parameters_t r = nw_parameters_create_secure_tcp(NW_PARAMETERS_DISABLE_PROTOCOL, ^(nw_protocol_options_t o) { nw_tcp_options_set_no_delay(o, true); });
        nw_protocol_options_t ws = nw_ws_create_options(nw_ws_version_13);
        nw_ws_options_set_auto_reply_ping(ws, true);
        nw_ws_options_set_maximum_message_size(ws, MAX_SIZE);
        nw_protocol_stack_prepend_application_protocol(nw_parameters_copy_default_protocol_stack(r), ws);
        nw_parameters_set_reuse_local_address(r, true);
        nw_parameters_set_local_endpoint(r, nw_endpoint_create_host("127.0.0.1", [NSString stringWithFormat:@"%u", port].UTF8String));
        gServer = nw_listener_create(r);
        if (!gServer) { yp_log_c("outlet: port refused"); return; }
        nw_listener_set_queue(gServer, queue());
        nw_listener_set_new_connection_handler(gServer, ^(nw_connection_t c) { welcome_in(c); });
        nw_listener_set_state_changed_handler(gServer, ^(nw_listener_state_t s, nw_error_t e) {
            if (s == nw_listener_state_ready) {
                publish(file, port);
                yp_log_c([NSString stringWithFormat:@"outlet: open on ws://127.0.0.1:%u", port].UTF8String);
            } else if (s == nw_listener_state_failed || (s == nw_listener_state_waiting && e)) {
                yp_log_c([NSString stringWithFormat:@"outlet: port %u unavailable (error %d)", port, e ? nw_error_get_error_code(e) : 0].UTF8String);
                nw_listener_cancel(gServer);
            }
        });
        nw_listener_start(gServer);
    });
}

void yr_say(uint64_t client, uint32_t category, const uint8_t *pa, size_t na, const uint8_t *pb, size_t nb, double x) {
    @autoreleasepool {
        NSString *a = [[NSString alloc] initWithBytes:pa length:na encoding:NSUTF8StringEncoding] ?: @"";
        NSString *b = [[NSString alloc] initWithBytes:pb length:nb encoding:NSUTF8StringEncoding] ?: @"";
        NSDictionary *m;           // a JSON boolean comes from @YES or a BOOL; `@(x != 0)` is an int, written as 1
        switch (category) {
            case 1: m = @{@"type": @"ecoute", @"pret": x != 0 ? @YES : @NO}; break;
            case 2: m = @{@"type": @"niveau", @"v": @(round(x * 1000) / 1000)}; break;
            case 3: m = @{@"type": @"parole"}; break;
            case 4: m = @{@"type": @"texte", @"stable": a, @"provisoire": b}; break;
            case 5: m = @{@"type": @"finalisation"}; break;
            case 6: m = @{@"type": @"final", @"texte": a, @"duree_s": @(round(x * 100) / 100)}; break;
            case 7: m = @{@"type": @"annule"}; break;
            default: m = error(a, b, x != 0);
        }
        dispatch_async(queue(), ^{
            YadaClient *c = gClients[@(client)];
            if (c && !(category == 2 && c.pending > PENDING_LEVELS)) send_message(c, m, NO);
        });
    }
}

// Main thread. With no window on screen, App Nap would slow down the loop and the engine.
void yr_wake(uint32_t is_active, uint32_t simulated) {
    static dispatch_source_t tick;
    if (simulated && !tick) {
        tick = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue());
        dispatch_source_set_timer(tick, DISPATCH_TIME_NOW, TICK_MS * NSEC_PER_MSEC, NSEC_PER_MSEC);
        dispatch_source_set_event_handler(tick, ^{ yp_wake_up(); });
        dispatch_resume(tick);
    } else if (!simulated && tick) {
        dispatch_source_cancel(tick);
        tick = nil;
    }
    static id<NSObject> wake;
    if (is_active && !wake) wake = [NSProcessInfo.processInfo beginActivityWithOptions:NSActivityUserInitiatedAllowingIdleSystemSleep | NSActivityLatencyCritical reason:@"Dictation requested by another app"];
    else if (!is_active && wake) {
        [NSProcessInfo.processInfo endActivity:wake];
        wake = nil;
    }
}
void yr_beep(void) { NSBeep(); }
