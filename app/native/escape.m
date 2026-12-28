// Escape while loading. The panel does not have the keyboard during dictation (the target app
// keeps it), so Escape becomes a global shortcut for as long as a load or an error lasts, and no
// longer. It does the same thing as "Annuler la dictée" in the menu.
#import <Carbon/Carbon.h>
#include "bridge.h"

extern uint32_t ys_is_headless(void);
static EventHotKeyRef gRef;
static BOOL gIsActive;

static OSStatus pressed(EventHandlerCallRef h, EventRef e, void *c) {
    EventHotKeyID id;
    if (GetEventParameter(e, kEventParamDirectObject, typeEventHotKeyID, NULL, sizeof id, NULL, &id) || id.signature != 'YaEc') return eventNotHandledErr;
    if (gIsActive) yp_event(YP_MENU, 0, "cancel");
    return noErr;
}
void ys_escape(uint32_t is_active) {
    static EventHandlerRef placer;
    if (!placer) {
        EventTypeSpec t = {kEventClassKeyboard, kEventHotKeyPressed};
        InstallEventHandler(GetApplicationEventTarget(), pressed, 1, &t, NULL, &placer);
    }
    if (gRef) { UnregisterEventHotKey(gRef); gRef = NULL; }
    gIsActive = is_active != 0;
    // Headless means a trial: do not take the key away from the user.
    if (is_active && !ys_is_headless() && RegisterEventHotKey(kVK_Escape, 0, (EventHotKeyID){'YaEc', 1}, GetApplicationEventTarget(), 0, &gRef)) yp_log_c("Escape already taken by another app: cancel from the menu");
}
uint32_t ys_escape_active(void) { return gIsActive; }
// Trial: the Carbon event macOS would send, posted to our app only.
void ys_escape_simulate(void) {
    EventRef e;
    EventHotKeyID id = {'YaEc', 1};
    if (CreateEvent(NULL, kEventClassKeyboard, kEventHotKeyPressed, GetCurrentEventTime(), kEventAttributeNone, &e)) return;
    SetEventParameter(e, kEventParamDirectObject, typeEventHotKeyID, sizeof id, &id);
    SendEventToEventTarget(e, GetApplicationEventTarget());
    ReleaseEvent(e);
}
