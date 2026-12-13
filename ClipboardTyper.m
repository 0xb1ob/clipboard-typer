#import <Cocoa/Cocoa.h>
#import <Carbon/Carbon.h>
#import <ApplicationServices/ApplicationServices.h>

typedef struct {
    CGKeyCode key;
    BOOL shifted;
} Stroke;

// Reverse the current hardware layout using only keys a remote PC can receive
// directly. Option compositions and macOS text insertion have no portable scan code.
static NSDictionary<NSString *, NSData *> *keyboardMap(void) {
    TISInputSourceRef input = TISCopyCurrentKeyboardLayoutInputSource();
    if (!input) return nil;
    CFDataRef data = TISGetInputSourceProperty(input, kTISPropertyUnicodeKeyLayoutData);
    NSMutableDictionary *map = [NSMutableDictionary dictionary];
    if (data) {
        const UCKeyboardLayout *layout = (const void *)CFDataGetBytePtr(data);
        UInt32 keyboardType = LMGetKbdType();
        for (int shift = 0; shift <= 1; shift++) {
            for (CGKeyCode key = 0; key < 128; key++) {
                // Main typing block, ISO extra key, and the two JIS punctuation keys.
                if (!(key == kVK_ISO_Section || (key <= kVK_Space && key != kVK_Tab &&
                      key != kVK_Return) || key == kVK_ANSI_Grave ||
                      key == kVK_JIS_Yen || key == kVK_JIS_Underscore)) continue;
                // ISO/JIS-only positions may translate even on an ANSI keyboard.
                if (key == kVK_ISO_Section && KBGetLayoutType((SInt16)keyboardType) != kKeyboardISO) continue;
                if ((key == kVK_JIS_Yen || key == kVK_JIS_Underscore) &&
                    KBGetLayoutType((SInt16)keyboardType) != kKeyboardJIS) continue;
                UInt32 dead = 0;
                UniChar chars[4];
                UniCharCount count = 0;
                OSStatus err = UCKeyTranslate(layout, key, kUCKeyActionDown,
                    shift ? shiftKey >> 8 : 0, keyboardType, 0, &dead, 4, &count, chars);
                if (err || dead || count != 1 || chars[0] < 32) continue;
                NSString *ch = [NSString stringWithCharacters:chars length:count];
                Stroke stroke = {key, (BOOL)shift};
                if (!map[ch]) map[ch] = [NSData dataWithBytes:&stroke length:sizeof stroke];
            }
        }
    }
    CFRelease(input);
    if (!map.count) return nil;
    Stroke enter = {kVK_Return, NO}, tab = {kVK_Tab, NO};
    map[@"\n"] = [NSData dataWithBytes:&enter length:sizeof enter];
    map[@"\t"] = [NSData dataWithBytes:&tab length:sizeof tab];
    return map;
}

static NSData *strokesForText(NSString *text, NSDictionary *map, NSString **error) {
    NSString *plain = [[text stringByReplacingOccurrencesOfString:@"\r\n" withString:@"\n"]
                       stringByReplacingOccurrencesOfString:@"\r" withString:@"\n"];
    NSMutableData *result = [NSMutableData data];
    for (NSUInteger i = 0; i < plain.length; ) {
        NSRange range = [plain rangeOfComposedCharacterSequenceAtIndex:i];
        NSData *stroke = map[[[plain substringWithRange:range] precomposedStringWithCanonicalMapping]];
        if (!stroke) {
            *error = [NSString stringWithFormat:@"Character %lu needs more than a plain or Shift-modified key on the current Mac layout. Typing was canceled before sending any keys.", (unsigned long)i + 1];
            return nil;
        }
        [result appendData:stroke];
        i = NSMaxRange(range);
    }
    return result;
}

typedef void (^EventSink)(CGEventRef);
static void sendKey(CGEventSourceRef source, CGKeyCode key, BOOL down, CGEventFlags flags, EventSink sink) {
    CGEventRef event = CGEventCreateKeyboardEvent(source, key, down);
    if (!event) return;
    if (key == kVK_Shift) CGEventSetType(event, kCGEventFlagsChanged);
    CGEventSetFlags(event, flags);
    sink(event);
    CFRelease(event);
}

static void sendStroke(CGEventSourceRef source, Stroke stroke, EventSink sink) {
    CGEventFlags flags = stroke.shifted ? kCGEventFlagMaskShift : 0;
    if (stroke.shifted) sendKey(source, kVK_Shift, YES, flags, sink);
    sendKey(source, stroke.key, YES, flags, sink);
    sendKey(source, stroke.key, NO, flags, sink);
    if (stroke.shifted) sendKey(source, kVK_Shift, NO, 0, sink);
}

static void notice(NSString *message) {
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Clipboard Typer";
    alert.informativeText = message;
    [alert runModal];
}

// Using letter positions lets Carbon register the shortcut even when the current
// input source is an IME. The settings menu labels the US physical key positions.
static const UInt32 letters[] = {
    kVK_ANSI_A,kVK_ANSI_B,kVK_ANSI_C,kVK_ANSI_D,kVK_ANSI_E,kVK_ANSI_F,kVK_ANSI_G,
    kVK_ANSI_H,kVK_ANSI_I,kVK_ANSI_J,kVK_ANSI_K,kVK_ANSI_L,kVK_ANSI_M,kVK_ANSI_N,
    kVK_ANSI_O,kVK_ANSI_P,kVK_ANSI_Q,kVK_ANSI_R,kVK_ANSI_S,kVK_ANSI_T,kVK_ANSI_U,
    kVK_ANSI_V,kVK_ANSI_W,kVK_ANSI_X,kVK_ANSI_Y,kVK_ANSI_Z
};
static const UInt32 modifiers[] = {controlKey|optionKey, controlKey|shiftKey,
    cmdKey|shiftKey, cmdKey|optionKey, cmdKey|controlKey, cmdKey|optionKey|shiftKey};
static NSArray *modifierNames(void) { return @[@"⌃⌥", @"⌃⇧", @"⌘⇧", @"⌘⌥", @"⌃⌘", @"⌘⌥⇧"]; }

@interface Typer : NSObject <NSApplicationDelegate>
- (void)hotKeyChanged:(BOOL)pressed;
@end

static OSStatus hotKeyHandler(EventHandlerCallRef next, EventRef event, void *context) {
    EventHotKeyID hotKey;
    if (GetEventParameter(event, kEventParamDirectObject, typeEventHotKeyID, NULL,
                          sizeof hotKey, NULL, &hotKey) || hotKey.signature != 'ClTy')
        return eventNotHandledErr;
    [(__bridge Typer *)context hotKeyChanged:GetEventKind(event) == kEventHotKeyPressed];
    return noErr;
}

@implementation Typer {
    NSStatusItem *_status;
    NSMenuItem *_shortcutItem;
    EventHotKeyRef _hotKey;
    UInt32 _hotKeyID;
    NSInteger _letter, _modifier;
    CGEventSourceRef _source;
    NSTimer *_timer;
    NSData *_strokes;
    NSUInteger _index;
    pid_t _target;
    BOOL _waiting, _dialogOpen, _shortcutDown;
    NSTimeInterval _releaseDeadline;
}

- (BOOL)registerLetter:(NSInteger)letter modifier:(NSInteger)modifier {
    if (_hotKey && letter == _letter && modifier == _modifier) return YES;
    EventHotKeyRef replacement = NULL;
    EventHotKeyID identifier = {'ClTy', ++_hotKeyID};
    if (RegisterEventHotKey(letters[letter], modifiers[modifier], identifier,
                            GetApplicationEventTarget(), 0, &replacement)) return NO;
    if (_hotKey) UnregisterEventHotKey(_hotKey);
    _hotKey = replacement;
    _letter = letter;
    _modifier = modifier;
    _shortcutItem.title = [NSString stringWithFormat:@"Change Shortcut (%@%c)…",
                           modifierNames()[modifier], (int)('A' + letter)];
    return YES;
}

- (void)applicationDidFinishLaunching:(NSNotification *)notification {
    _source = CGEventSourceCreate(kCGEventSourceStatePrivate);
    _status = [NSStatusBar.systemStatusBar statusItemWithLength:NSVariableStatusItemLength];
    _status.button.image = [NSImage imageWithSystemSymbolName:@"keyboard" accessibilityDescription:@"Clipboard Typer"];
    _status.button.toolTip = @"Clipboard Typer";
    NSMenu *menu = [NSMenu new];
    _shortcutItem = [menu addItemWithTitle:@"Set Shortcut…" action:@selector(chooseShortcut:) keyEquivalent:@""];
    _shortcutItem.target = self;
    [menu addItem:[NSMenuItem separatorItem]];
    [menu addItemWithTitle:@"Quit Clipboard Typer" action:@selector(terminate:) keyEquivalent:@""].target = NSApp;
    _status.menu = menu;
    NSUserDefaults *defaults = NSUserDefaults.standardUserDefaults;
    [defaults registerDefaults:@{@"letter": @21, @"modifier": @0}];
    _letter = [defaults integerForKey:@"letter"];
    _modifier = [defaults integerForKey:@"modifier"];
    if (_letter < 0 || _letter >= 26) _letter = 21;
    if (_modifier < 0 || _modifier >= (NSInteger)modifierNames().count) _modifier = 0;
    EventTypeSpec events[] = {{kEventClassKeyboard, kEventHotKeyPressed},
                              {kEventClassKeyboard, kEventHotKeyReleased}};
    if (InstallApplicationEventHandler(hotKeyHandler, 2, events, (__bridge void *)self, NULL)) {
        notice(@"macOS could not initialize keyboard events.");
        [NSApp terminate:nil];
        return;
    }
    if (![self registerLetter:_letter modifier:_modifier]) notice(@"The shortcut is unavailable. Choose another from the keyboard menu.");
}

- (void)chooseShortcut:(id)sender {
    [self stop];
    _dialogOpen = YES;
    [NSApp activateIgnoringOtherApps:YES];
    NSAlert *alert = [NSAlert new];
    alert.messageText = @"Typing shortcut";
    alert.informativeText = @"Choose modifiers and a letter (US key position).";
    NSPopUpButton *mods = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(0,0,130,28) pullsDown:NO];
    [mods addItemsWithTitles:modifierNames()];
    [mods selectItemAtIndex:_modifier];
    NSPopUpButton *key = [[NSPopUpButton alloc] initWithFrame:NSMakeRect(138,0,76,28) pullsDown:NO];
    for (int i = 'A'; i <= 'Z'; i++) [key addItemWithTitle:[NSString stringWithFormat:@"%c", i]];
    [key selectItemAtIndex:_letter];
    NSView *row = [[NSView alloc] initWithFrame:NSMakeRect(0,0,220,30)];
    [row addSubview:mods];
    [row addSubview:key];
    alert.accessoryView = row;
    [alert addButtonWithTitle:@"Save"];
    [alert addButtonWithTitle:@"Cancel"];
    if ([alert runModal] == NSAlertFirstButtonReturn) {
        if ([self registerLetter:key.indexOfSelectedItem modifier:mods.indexOfSelectedItem]) {
            [NSUserDefaults.standardUserDefaults setInteger:_letter forKey:@"letter"];
            [NSUserDefaults.standardUserDefaults setInteger:_modifier forKey:@"modifier"];
        } else notice(@"That shortcut is unavailable. Choose a different combination.");
    }
    _dialogOpen = NO;
}

- (void)stop {
    [_timer invalidate];
    _timer = nil;
    _strokes = nil;
}

- (void)hotKeyChanged:(BOOL)pressed {
    if (_shortcutDown == pressed) return;
    _shortcutDown = pressed;
    if (!pressed) return;
    if (_dialogOpen) return;
    if (_timer) { [self stop]; return; }
    if (!CGPreflightPostEventAccess()) {
        _dialogOpen = YES;
        CGRequestPostEventAccess();
        notice(@"Allow Clipboard Typer in System Settings → Privacy & Security → Accessibility, then try the shortcut again. Reopen the app if prompted.");
        _dialogOpen = NO;
        return;
    }
    _target = NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier;
    NSString *text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString];
    if (!text.length) { NSBeep(); return; }
    NSDictionary *map = keyboardMap();
    NSString *error = @"The active keyboard layout is unavailable.";
    _strokes = map ? strokesForText(text, map, &error) : nil;
    if (!_strokes) {
        _dialogOpen = YES;
        notice(error);
        _dialogOpen = NO;
        return;
    }
    _index = 0;
    _waiting = YES;
    _releaseDeadline = NSProcessInfo.processInfo.systemUptime + 5;
    _timer = [NSTimer scheduledTimerWithTimeInterval:0.035 target:self selector:@selector(tick:) userInfo:nil repeats:YES];
}

- (void)tick:(NSTimer *)timer {
    if (NSWorkspace.sharedWorkspace.frontmostApplication.processIdentifier != _target) {
        [self stop]; return;
    }
    CGEventFlags flags = CGEventSourceFlagsState(kCGEventSourceStateHIDSystemState);
    CGEventFlags held = kCGEventFlagMaskCommand | kCGEventFlagMaskControl | kCGEventFlagMaskAlternate | kCGEventFlagMaskShift;
    if (_waiting) {
        if ((flags & held) || CGEventSourceKeyState(kCGEventSourceStateHIDSystemState, letters[_letter])) {
            if (NSProcessInfo.processInfo.systemUptime >= _releaseDeadline) [self stop];
            return;
        }
        _waiting = NO;
    }
    if (flags & kCGEventFlagMaskAlphaShift) {
        [self stop];
        _dialogOpen = YES;
        notice(@"Turn off Caps Lock before typing.");
        _dialogOpen = NO;
        return;
    }
    // Pause during any physically held modifier, including a second shortcut.
    if (flags & held) return;
    const Stroke *strokes = _strokes.bytes;
    sendStroke(_source, strokes[_index++], ^(CGEventRef e) { CGEventPost(kCGHIDEventTap, e); });
    if (_index == _strokes.length / sizeof(Stroke)) [self stop];
}
@end

int main(void) {
    @autoreleasepool {
        NSApplication *app = NSApplication.sharedApplication;
        __attribute__((objc_precise_lifetime)) Typer *delegate = [Typer new];
        app.delegate = delegate;
        [app run];
    }
    return 0;
}
