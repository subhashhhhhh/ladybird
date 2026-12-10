/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/ScopeGuard.h>
#include <AK/TypeCasts.h>
#include <AK/Utf16View.h>
#include <LibWebCommon/UIEvents/PhysicalKey.h>
#include <UI/SwiftUI/Bridge/InputEvents.h>
#include <UI/SwiftUI/Bridge/LBTabInternal.h>

#include <dlfcn.h>

#import <Carbon/Carbon.h>

namespace Ladybird {

using Web::UIEvents::KeyCode;
using Web::UIEvents::KeyModifier;
using Web::UIEvents::MouseButton;

Web::UIEvents::KeyModifier key_modifiers_from_ns(NSEventModifierFlags flags)
{
    auto modifiers = KeyModifier::Mod_None;
    if (flags & NSEventModifierFlagShift)
        modifiers |= KeyModifier::Mod_Shift;
    if (flags & NSEventModifierFlagControl)
        modifiers |= KeyModifier::Mod_Ctrl;
    if (flags & NSEventModifierFlagOption)
        modifiers |= KeyModifier::Mod_Alt;
    if (flags & NSEventModifierFlagCommand)
        modifiers |= KeyModifier::Mod_Super;
    return modifiers;
}

// The keys that type no character, and the keypad's, by where they are. Keys that type a character are named by the
// character the keyboard layout gives them (see key_code_from_ns).
static KeyCode key_code_from_virtual_key(unsigned short virtual_key, KeyModifier& modifiers)
{
    auto on_keypad = [&](KeyCode key) {
        modifiers |= KeyModifier::Mod_Keypad;
        return key;
    };

    // clang-format off
    switch (virtual_key) {
    case kVK_ANSI_Keypad0: return on_keypad(KeyCode::Key_0);
    case kVK_ANSI_Keypad1: return on_keypad(KeyCode::Key_1);
    case kVK_ANSI_Keypad2: return on_keypad(KeyCode::Key_2);
    case kVK_ANSI_Keypad3: return on_keypad(KeyCode::Key_3);
    case kVK_ANSI_Keypad4: return on_keypad(KeyCode::Key_4);
    case kVK_ANSI_Keypad5: return on_keypad(KeyCode::Key_5);
    case kVK_ANSI_Keypad6: return on_keypad(KeyCode::Key_6);
    case kVK_ANSI_Keypad7: return on_keypad(KeyCode::Key_7);
    case kVK_ANSI_Keypad8: return on_keypad(KeyCode::Key_8);
    case kVK_ANSI_Keypad9: return on_keypad(KeyCode::Key_9);
    case kVK_ANSI_KeypadClear: return on_keypad(KeyCode::Key_Delete);
    case kVK_ANSI_KeypadDecimal: return on_keypad(KeyCode::Key_Period);
    case kVK_ANSI_KeypadDivide: return on_keypad(KeyCode::Key_Slash);
    case kVK_ANSI_KeypadEnter: return on_keypad(KeyCode::Key_Return);
    case kVK_ANSI_KeypadEquals: return on_keypad(KeyCode::Key_Equal);
    case kVK_ANSI_KeypadMinus: return on_keypad(KeyCode::Key_Minus);
    case kVK_ANSI_KeypadMultiply: return on_keypad(KeyCode::Key_Asterisk);
    case kVK_ANSI_KeypadPlus: return on_keypad(KeyCode::Key_Plus);
    case kVK_CapsLock: return KeyCode::Key_CapsLock;
    case kVK_Command: return KeyCode::Key_LeftSuper;
    case kVK_RightCommand: return KeyCode::Key_RightSuper;
    case kVK_Control: return KeyCode::Key_LeftControl;
    case kVK_RightControl: return KeyCode::Key_RightControl;
    case kVK_Option: return KeyCode::Key_LeftAlt;
    case kVK_RightOption: return KeyCode::Key_RightAlt;
    case kVK_Shift: return KeyCode::Key_LeftShift;
    case kVK_RightShift: return KeyCode::Key_RightShift;
    case kVK_Delete: return KeyCode::Key_Backspace;
    case kVK_ForwardDelete: return KeyCode::Key_Delete;
    case kVK_Escape: return KeyCode::Key_Escape;
    case kVK_Return: return KeyCode::Key_Return;
    case kVK_Tab: return KeyCode::Key_Tab;
    case kVK_Space: return KeyCode::Key_Space;
    case kVK_Help: return KeyCode::Key_Insert;
    case kVK_Home: return KeyCode::Key_Home;
    case kVK_End: return KeyCode::Key_End;
    case kVK_PageUp: return KeyCode::Key_PageUp;
    case kVK_PageDown: return KeyCode::Key_PageDown;
    case kVK_LeftArrow: return KeyCode::Key_Left;
    case kVK_RightArrow: return KeyCode::Key_Right;
    case kVK_UpArrow: return KeyCode::Key_Up;
    case kVK_DownArrow: return KeyCode::Key_Down;
    case kVK_F1: return KeyCode::Key_F1;
    case kVK_F2: return KeyCode::Key_F2;
    case kVK_F3: return KeyCode::Key_F3;
    case kVK_F4: return KeyCode::Key_F4;
    case kVK_F5: return KeyCode::Key_F5;
    case kVK_F6: return KeyCode::Key_F6;
    case kVK_F7: return KeyCode::Key_F7;
    case kVK_F8: return KeyCode::Key_F8;
    case kVK_F9: return KeyCode::Key_F9;
    case kVK_F10: return KeyCode::Key_F10;
    case kVK_F11: return KeyCode::Key_F11;
    case kVK_F12: return KeyCode::Key_F12;
    default: return KeyCode::Key_Invalid;
    }
    // clang-format on
}

static KeyCode key_code_from_character(u32 character)
{
    if (character >= 'a' && character <= 'z')
        character -= 'a' - 'A';
    if ((character >= 'A' && character <= 'Z') || (character >= '0' && character <= '9'))
        return static_cast<KeyCode>(character);

    // clang-format off
    switch (character) {
    case ')': return KeyCode::Key_RightParen;
    case '!': return KeyCode::Key_ExclamationPoint;
    case '@': return KeyCode::Key_AtSign;
    case '#': return KeyCode::Key_Hashtag;
    case '$': return KeyCode::Key_Dollar;
    case '%': return KeyCode::Key_Percent;
    case '^': return KeyCode::Key_Circumflex;
    case '&': return KeyCode::Key_Ampersand;
    case '*': return KeyCode::Key_Asterisk;
    case '(': return KeyCode::Key_LeftParen;
    case '+': return KeyCode::Key_Plus;
    case '-': return KeyCode::Key_Minus;
    case '/': return KeyCode::Key_Slash;
    case ',': return KeyCode::Key_Comma;
    case '.': return KeyCode::Key_Period;
    case ':': return KeyCode::Key_Colon;
    case '"': return KeyCode::Key_DoubleQuote;
    case '\'': return KeyCode::Key_Apostrophe;
    case ';': return KeyCode::Key_Semicolon;
    case '<': return KeyCode::Key_LessThan;
    case '=': return KeyCode::Key_Equal;
    case '>': return KeyCode::Key_GreaterThan;
    case '?': return KeyCode::Key_QuestionMark;
    case '[': return KeyCode::Key_LeftBracket;
    case ']': return KeyCode::Key_RightBracket;
    case '\\': return KeyCode::Key_Backslash;
    case '_': return KeyCode::Key_Underscore;
    case '{': return KeyCode::Key_LeftBrace;
    case '}': return KeyCode::Key_RightBrace;
    case '|': return KeyCode::Key_Pipe;
    case '~': return KeyCode::Key_Tilde;
    case '`': return KeyCode::Key_Backtick;
    default: return KeyCode::Key_Invalid;
    }
    // clang-format on
}

static u32 first_code_point(NSString* string)
{
    if (string.length == 0)
        return 0;
    auto first = [string characterAtIndex:0];
    if (CFStringIsSurrogateHighCharacter(first) && string.length > 1)
        return CFStringGetLongCharacterForSurrogatePair(first, [string characterAtIndex:1]);
    return first;
}

// AppKit gives keys that type nothing, such as the arrows, characters from the Private Use Area.
static bool is_function_key_character(u32 code_point)
{
    return code_point >= 0xE000 && code_point <= 0xF8FF;
}

// Like the Qt frontend's key events (WebContentView::enqueue_native_event): a key that types a character is named by
// that character as the layout gives it without modifiers, and physical_key says where it is.
static KeyCode key_code_from_ns(NSEvent* event, KeyModifier& modifiers)
{
    auto key = key_code_from_virtual_key(event.keyCode, modifiers);
    if (key != KeyCode::Key_Invalid || event.type == NSEventTypeFlagsChanged)
        return key;
    auto character = first_code_point(event.charactersIgnoringModifiers);
    if (is_function_key_character(character))
        return KeyCode::Key_Invalid;
    return key_code_from_character(character);
}

}

// The Control-key bindings of AppKit's text system, such as ⌃A to the start of the paragraph, as the editing commands
// they run. Ported from the Qt frontend's NativeTextEditingBindings.mm.
@interface LBTextEditingBindingRecorder : NSResponder
- (void)recordCommandsOfEvent:(NSEvent*)event into:(Web::KeyEvent&)key_event;
@end

namespace Ladybird {

static Optional<Web::TextEditingCommand> text_editing_command_for_selector(SEL selector)
{
    using Type = Web::TextEditingCommand::Type;
    struct SelectorCommand {
        SEL selector;
        SEL selection_selector;
        Type type;
    };
    static SelectorCommand const commands[] = {
        { @selector(moveBackward:), @selector(moveBackwardAndModifySelection:), Type::MoveBackward },
        { @selector(moveForward:), @selector(moveForwardAndModifySelection:), Type::MoveForward },
        { @selector(moveWordBackward:), @selector(moveWordBackwardAndModifySelection:), Type::MoveWordBackward },
        { @selector(moveWordForward:), @selector(moveWordForwardAndModifySelection:), Type::MoveWordForward },
        { @selector(moveUp:), @selector(moveUpAndModifySelection:), Type::MoveUp },
        { @selector(moveDown:), @selector(moveDownAndModifySelection:), Type::MoveDown },
        { @selector(moveToBeginningOfParagraph:), @selector(moveToBeginningOfParagraphAndModifySelection:), Type::MoveToBeginningOfParagraph },
        { @selector(moveToEndOfParagraph:), @selector(moveToEndOfParagraphAndModifySelection:), Type::MoveToEndOfParagraph },
        { @selector(moveToBeginningOfLine:), @selector(moveToBeginningOfLineAndModifySelection:), Type::MoveToBeginningOfLine },
        { @selector(moveToEndOfLine:), @selector(moveToEndOfLineAndModifySelection:), Type::MoveToEndOfLine },
        { @selector(moveToLeftEndOfLine:), @selector(moveToLeftEndOfLineAndModifySelection:), Type::MoveToLeftEndOfLine },
        { @selector(moveToRightEndOfLine:), @selector(moveToRightEndOfLineAndModifySelection:), Type::MoveToRightEndOfLine },
        { @selector(pageUp:), @selector(pageUpAndModifySelection:), Type::PageUp },
        { @selector(pageDown:), @selector(pageDownAndModifySelection:), Type::PageDown },
        { @selector(deleteBackward:), nullptr, Type::DeleteBackward },
        { @selector(deleteForward:), nullptr, Type::DeleteForward },
        { @selector(deleteWordBackward:), nullptr, Type::DeleteWordBackward },
        { @selector(deleteWordForward:), nullptr, Type::DeleteWordForward },
        { @selector(deleteToEndOfParagraph:), nullptr, Type::DeleteToEndOfParagraph },
    };
    for (auto const& command : commands) {
        if (selector == command.selector)
            return Web::TextEditingCommand { command.type, false };
        if (command.selection_selector && selector == command.selection_selector)
            return Web::TextEditingCommand { command.type, true };
    }
    return {};
}

}

@implementation LBTextEditingBindingRecorder {
    Web::KeyEvent* _recording;
    BOOL _unsupported;
}

- (void)recordCommandsOfEvent:(NSEvent*)event into:(Web::KeyEvent&)key_event
{
    _recording = &key_event;
    _unsupported = NO;
    ScopeGuard stop_recording = [&] { _recording = nullptr; };
    [self interpretKeyEvents:@[ event ]];
    if (_unsupported)
        key_event.editing_commands.clear();
}

- (void)doCommandBySelector:(SEL)selector
{
    if (!_recording)
        return;
    _recording->native_editing_binding_resolved = true;
    // Deleting to a boundary, as ⌘⌫ does to the line's start, is selecting to it and deleting the selection: the page has
    // no command of its own for it. With nothing to select, as at the line's start, the delete takes the character before
    // (or after), as in AppKit's own text fields.
    using Type = Web::TextEditingCommand::Type;
    struct DeleteToBoundary {
        SEL selector;
        Type move;
        Type delete_;
    };
    static DeleteToBoundary const deletes_to_boundary[] = {
        { @selector(deleteToBeginningOfLine:), Type::MoveToBeginningOfLine, Type::DeleteBackward },
        { @selector(deleteToEndOfLine:), Type::MoveToEndOfLine, Type::DeleteForward },
        { @selector(deleteToBeginningOfParagraph:), Type::MoveToBeginningOfParagraph, Type::DeleteBackward },
    };
    for (auto const& entry : deletes_to_boundary) {
        if (selector == entry.selector) {
            _recording->editing_commands.append({ entry.move, true });
            _recording->editing_commands.append({ entry.delete_, false });
            return;
        }
    }
    if (auto command = Ladybird::text_editing_command_for_selector(selector); command.has_value())
        _recording->editing_commands.append(*command);
    else
        _unsupported = YES;
}

- (void)insertText:(id)text
{
    if (!_recording)
        return;
    _recording->native_editing_binding_resolved = true;
    _unsupported = YES;
}

@end

namespace Ladybird {

struct AppKitKeyData final : Web::BrowserInputData {
    explicit AppKitKeyData(NSEvent* event)
        : event(event)
    {
    }

    NSEvent* __strong event;
};

Web::KeyEvent key_event_from_ns(Web::KeyEvent::Type type, NSEvent* event)
{
    auto modifiers = key_modifiers_from_ns(event.modifierFlags);
    auto key = key_code_from_ns(event, modifiers);

    u32 code_point = 0;
    bool repeat = false;
    if (event.type == NSEventTypeKeyDown || event.type == NSEventTypeKeyUp) {
        code_point = first_code_point(event.characters);
        repeat = event.isARepeat;
    }
    if (is_function_key_character(code_point))
        code_point = 0;
    // NB: As in the Qt frontend, Return types a newline, whether the system says carriage return or not, and AppKit's
    //     back tab (Shift-Tab) is a Tab with Shift held.
    if (key == KeyCode::Key_Return)
        code_point = '\n';
    else if (key == KeyCode::Key_Tab)
        code_point = '\t';
    else if (key == KeyCode::Key_Backspace)
        code_point = '\b';

    // Text goes into the page from a key that types it, which takes no ⌘ or ⌃: those are shortcuts.
    auto is_shortcut = (event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl)) != 0;
    auto should_insert_text = type == Web::KeyEvent::Type::KeyDown && code_point != 0 && !is_shortcut;

    Web::KeyEvent key_event { type, key, modifiers, code_point, repeat, should_insert_text, make<AppKitKeyData>(event) };
    key_event.physical_key = Web::UIEvents::physical_key_from_macos_virtual_key(event.keyCode);

    // ⌃ keys edit by AppKit's bindings, as ⌃A goes to the line's start. Of the ⌘ keys, only ⌘⌫ and ⌘⌦ do (deleting to
    // the line's start or end): the page handles the others itself, as ⌘← and ⌘C.
    auto flags = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl);
    auto is_command_delete = flags == NSEventModifierFlagCommand && (key == KeyCode::Key_Backspace || key == KeyCode::Key_Delete);
    if (type == Web::KeyEvent::Type::KeyDown && event.type == NSEventTypeKeyDown
        && (flags == NSEventModifierFlagControl || is_command_delete)) {
        static LBTextEditingBindingRecorder* recorder = [LBTextEditingBindingRecorder new];
        [recorder recordCommandsOfEvent:event into:key_event];
    }
    return key_event;
}

NSEvent* ns_event_of_key_event(Web::KeyEvent const& event)
{
    if (auto const* data = as_if<AppKitKeyData>(event.browser_data.ptr()))
        return data->event;
    return nil;
}

static double device_pixel_ratio_of(NSView* view)
{
    return view.window ? view.window.backingScaleFactor : NSScreen.mainScreen.backingScaleFactor;
}

static Web::DevicePixelPoint position_in_view(NSEvent* event, NSView* view)
{
    auto ratio = device_pixel_ratio_of(view);
    auto point = [view convertPoint:event.locationInWindow fromView:nil];
    return { point.x * ratio, point.y * ratio };
}

Web::PinchEvent pinch_event_from_ns(NSEvent* event, NSView* view)
{
    Web::PinchEvent pinch_event;
    pinch_event.position = position_in_view(event, view);
    pinch_event.modifiers = key_modifiers_from_ns(event.modifierFlags);
    pinch_event.scale_delta = event.magnification;
    pinch_event.continues_gesture = event.phase != NSEventPhaseBegan && event.phase != NSEventPhaseMayBegin;
    return pinch_event;
}

// As the Qt frontend measures it: from the top-left of the main screen, in the view's device pixels.
static Web::DevicePixelPoint position_on_screen(NSView* view)
{
    auto ratio = device_pixel_ratio_of(view);
    auto location = NSEvent.mouseLocation;
    auto main_screen_height = NSScreen.screens.count > 0 ? NSHeight(NSScreen.screens.firstObject.frame) : 0;
    return { location.x * ratio, (main_screen_height - location.y) * ratio };
}

static MouseButton pressed_mouse_buttons()
{
    auto pressed = NSEvent.pressedMouseButtons;
    auto buttons = MouseButton::None;
    if (pressed & (1 << 0))
        buttons |= MouseButton::Primary;
    if (pressed & (1 << 1))
        buttons |= MouseButton::Secondary;
    if (pressed & (1 << 2))
        buttons |= MouseButton::Middle;
    if (pressed & (1 << 3))
        buttons |= MouseButton::Backward;
    if (pressed & (1 << 4))
        buttons |= MouseButton::Forward;
    return buttons;
}

Web::UIEvents::MouseButton mouse_button_from_ns(NSEvent* event)
{
    switch (event.buttonNumber) {
    case 0:
        return MouseButton::Primary;
    case 1:
        return MouseButton::Secondary;
    case 2:
        return MouseButton::Middle;
    case 3:
        return MouseButton::Backward;
    case 4:
        return MouseButton::Forward;
    default:
        return MouseButton::None;
    }
}

Web::MouseEvent mouse_event_from_ns(Web::MouseEvent::Type type, NSEvent* event, NSView* view, Web::UIEvents::MouseButton button)
{
    auto click_count = 0;
    if (type == Web::MouseEvent::Type::MouseDown || type == Web::MouseEvent::Type::MouseUp)
        click_count = static_cast<int>(event.clickCount);
    auto buttons = pressed_mouse_buttons();
    // NB: AppKit reports the buttons as they are by the time the event is handled. A press must count its own button,
    //     and a release must not.
    if (type == Web::MouseEvent::Type::MouseDown)
        buttons |= button;
    else if (type == Web::MouseEvent::Type::MouseUp)
        buttons = static_cast<MouseButton>(to_underlying(buttons) & ~to_underlying(button));

    Web::MouseEvent mouse_event { type, position_in_view(event, view), position_on_screen(view), button, buttons, key_modifiers_from_ns(event.modifierFlags) };
    mouse_event.click_count = click_count;
    return mouse_event;
}

Web::MouseEvent mouse_leave_event()
{
    return Web::MouseEvent { Web::MouseEvent::Type::MouseLeave, {}, {}, MouseButton::None, MouseButton::None, KeyModifier::Mod_None };
}

// AppKit says only whether a scroll event ends the fingers' part of a gesture, but the HID event behind it says whether
// momentum follows. The functions that read it are private, so they are looked up rather than linked. From the Qt
// frontend's MacWindow.mm.
static bool scroll_momentum_will_begin(NSEvent* event)
{
    using CopyIOHIDEventFunction = CFTypeRef (*)(CGEventRef);
    using GetScrollMomentumFunction = u8 (*)(CFTypeRef);
    static auto copy_iohid_event = reinterpret_cast<CopyIOHIDEventFunction>(dlsym(RTLD_DEFAULT, "CGEventCopyIOHIDEvent"));
    static auto get_scroll_momentum = reinterpret_cast<GetScrollMomentumFunction>(dlsym(RTLD_DEFAULT, "IOHIDEventGetScrollMomentum"));
    static constexpr u8 scroll_momentum_will_begin = 1 << 3;

    if (!copy_iohid_event || !get_scroll_momentum || !event.CGEvent)
        return false;
    auto iohid_event = copy_iohid_event(event.CGEvent);
    if (!iohid_event)
        return false;
    ScopeGuard release_iohid_event = [&] { CFRelease(iohid_event); };
    return (get_scroll_momentum(iohid_event) & scroll_momentum_will_begin) != 0;
}

static Web::ScrollGesturePhase scroll_gesture_phase_from_ns(NSEvent* event)
{
    // Fingers resting on the touchpad without moving go on with the gesture they began.
    static constexpr NSEventPhase ongoing_phases = NSEventPhaseMayBegin | NSEventPhaseBegan | NSEventPhaseChanged | NSEventPhaseStationary;
    static constexpr NSEventPhase ending_phases = NSEventPhaseEnded | NSEventPhaseCancelled;

    if (event.momentumPhase & NSEventPhaseBegan)
        return Web::ScrollGesturePhase::Momentum;
    if ((event.phase & ending_phases) || (event.momentumPhase & ending_phases))
        return Web::ScrollGesturePhase::Ended;
    if (event.momentumPhase & ongoing_phases)
        return Web::ScrollGesturePhase::Momentum;
    if (event.phase & ongoing_phases)
        return Web::ScrollGesturePhase::Ongoing;
    return Web::ScrollGesturePhase::None;
}

// A mouse wheel's line, in pixels, and the 120ths of a tick that make a line, as in the Qt frontend.
static constexpr double wheel_scroll_line_size = 40;
static constexpr double wheel_tick_120ths_per_line = 120;

Optional<Web::MouseEvent> wheel_event_from_ns(NSEvent* event, NSView* view)
{
    // The page hears of momentum that follows the lift as part of the same gesture, so the lift does not end it.
    if (event.phase == NSEventPhaseEnded && event.momentumPhase == NSEventPhaseNone && scroll_momentum_will_begin(event))
        return {};

    Web::MouseEvent mouse_event { Web::MouseEvent::Type::MouseWheel, position_in_view(event, view), position_on_screen(view), MouseButton::Middle, pressed_mouse_buttons(), key_modifiers_from_ns(event.modifierFlags) };

    if (event.hasPreciseScrollingDeltas) {
        // A touchpad or Magic Mouse, which scrolls by the pixel.
        auto precision = Web::WheelDeltaPrecision::Precise;
        mouse_event.wheel_delta_x = -event.scrollingDeltaX;
        mouse_event.wheel_delta_y = -event.scrollingDeltaY;
        mouse_event.wheel_tick_120ths_x = Web::wheel_tick_120ths_from_pixel_delta(mouse_event.wheel_delta_x, precision);
        mouse_event.wheel_tick_120ths_y = Web::wheel_tick_120ths_from_pixel_delta(mouse_event.wheel_delta_y, precision);
        mouse_event.wheel_delta_precision = precision;
        mouse_event.scroll_gesture_phase = scroll_gesture_phase_from_ns(event);
    } else {
        // A mouse wheel, which scrolls by the line. macOS accelerates a fast spin into several lines a step, and a slow
        // click into a fraction of one, which scrolls a whole line.
        // INTEROP: Blink and WebKit count each accelerated line of a macOS mouse wheel as one wheel tick.
        auto line_count = [](double delta) -> double {
            if (delta == 0)
                return 0;
            auto lines = max(AK::abs(delta), 1.0);
            return delta < 0 ? lines : -lines;
        };
        auto lines_x = line_count(event.scrollingDeltaX);
        auto lines_y = line_count(event.scrollingDeltaY);
        mouse_event.wheel_delta_x = lines_x * wheel_scroll_line_size;
        mouse_event.wheel_delta_y = lines_y * wheel_scroll_line_size;
        mouse_event.wheel_tick_120ths_x = lines_x * wheel_tick_120ths_per_line;
        mouse_event.wheel_tick_120ths_y = lines_y * wheel_tick_120ths_per_line;
        mouse_event.wheel_delta_precision = Web::WheelDeltaPrecision::Discrete;
    }
    return mouse_event;
}

bool is_browser_reserved_key_equivalent(NSEvent* event)
{
    auto modifiers = event.modifierFlags & (NSEventModifierFlagCommand | NSEventModifierFlagControl | NSEventModifierFlagOption | NSEventModifierFlagShift);
    auto* characters = event.charactersIgnoringModifiers.lowercaseString;
    if (characters.length != 1)
        return false;
    auto character = [characters characterAtIndex:0];
    // Switching tabs: ⌃Tab and ⌃⇧Tab, and ⌘1 to ⌘9.
    // NB: With Shift, AppKit gives Tab as NSBackTabCharacter. The page would use either to move its focus, and never
    //     hand them back to the menus.
    if ((character == '\t' || character == NSBackTabCharacter) && (modifiers & ~NSEventModifierFlagShift) == NSEventModifierFlagControl)
        return true;
    if (modifiers == NSEventModifierFlagCommand && character >= '1' && character <= '9')
        return true;
    // Spaces: ⌃1 to ⌃9, ⌘⌥← and ⌘⌥→, and ⌃⇧N for a new one.
    if (modifiers == NSEventModifierFlagControl && character >= '1' && character <= '9')
        return true;
    if (modifiers == (NSEventModifierFlagCommand | NSEventModifierFlagOption) && (character == NSLeftArrowFunctionKey || character == NSRightArrowFunctionKey))
        return true;
    if (modifiers == (NSEventModifierFlagControl | NSEventModifierFlagShift) && character == 'n')
        return true;
    // Clear Browsing Data: ⇧⌘⌫, as in Chrome and Firefox, wherever the keyboard is.
    // NB: AppKit binds it to deleting to the line's start, as ⌘⌫, so the page would take it as that edit and report it
    //     handled, with a text field or without one, and the menu would never hear of it.
    if (modifiers == (NSEventModifierFlagCommand | NSEventModifierFlagShift))
        return character == 'n' || character == 't' || character == NSDeleteCharacter;
    if (modifiers != NSEventModifierFlagCommand)
        return false;
    // New and closed windows and tabs, the address field, reload, quit, hide, minimize, and switching windows.
    return character == 'h' || character == 'l' || character == 'm' || character == 'n' || character == 'q'
        || character == 'r' || character == 't' || character == 'w' || character == '`';
}

static NSCursor* standard_ns_cursor(Gfx::StandardCursor cursor)
{
    switch (cursor) {
    case Gfx::StandardCursor::Hidden:
        return nil;
    case Gfx::StandardCursor::Crosshair:
        return NSCursor.crosshairCursor;
    case Gfx::StandardCursor::IBeam:
        return NSCursor.IBeamCursor;
    case Gfx::StandardCursor::ResizeHorizontal:
        return NSCursor.resizeLeftRightCursor;
    case Gfx::StandardCursor::ResizeVertical:
        return NSCursor.resizeUpDownCursor;
    case Gfx::StandardCursor::ResizeDiagonalTLBR:
        if (@available(macOS 15.0, *))
            return [NSCursor frameResizeCursorFromPosition:NSCursorFrameResizePositionBottomRight inDirections:NSCursorFrameResizeDirectionsAll];
        return NSCursor.arrowCursor;
    case Gfx::StandardCursor::ResizeDiagonalBLTR:
        if (@available(macOS 15.0, *))
            return [NSCursor frameResizeCursorFromPosition:NSCursorFrameResizePositionBottomLeft inDirections:NSCursorFrameResizeDirectionsAll];
        return NSCursor.arrowCursor;
    case Gfx::StandardCursor::ResizeColumn:
        if (@available(macOS 15.0, *))
            return [NSCursor columnResizeCursorInDirections:NSHorizontalDirectionsAll];
        return NSCursor.resizeLeftRightCursor;
    case Gfx::StandardCursor::ResizeRow:
        if (@available(macOS 15.0, *))
            return [NSCursor rowResizeCursorInDirections:NSVerticalDirectionsAll];
        return NSCursor.resizeUpDownCursor;
    case Gfx::StandardCursor::Hand:
        return NSCursor.pointingHandCursor;
    case Gfx::StandardCursor::OpenHand:
        return NSCursor.openHandCursor;
    case Gfx::StandardCursor::Drag:
        return NSCursor.closedHandCursor;
    case Gfx::StandardCursor::DragCopy:
        return NSCursor.dragCopyCursor;
    case Gfx::StandardCursor::DragLink:
        return NSCursor.dragLinkCursor;
    case Gfx::StandardCursor::Disallowed:
        return NSCursor.operationNotAllowedCursor;
    case Gfx::StandardCursor::ZoomIn:
        if (@available(macOS 15.0, *))
            return NSCursor.zoomInCursor;
        return NSCursor.arrowCursor;
    case Gfx::StandardCursor::ZoomOut:
        if (@available(macOS 15.0, *))
            return NSCursor.zoomOutCursor;
        return NSCursor.arrowCursor;
    case Gfx::StandardCursor::Help:
    case Gfx::StandardCursor::Move:
    case Gfx::StandardCursor::Wait:
    case Gfx::StandardCursor::Progress:
    case Gfx::StandardCursor::Eyedropper:
        // FIXME: AppKit has no cursor of its own for these, so draw them, as the Qt frontend does for its zoom cursors.
    case Gfx::StandardCursor::None:
    case Gfx::StandardCursor::Arrow:
        return NSCursor.arrowCursor;
    }
    return NSCursor.arrowCursor;
}

NSCursor* ns_cursor_from_cursor(Gfx::Cursor const& cursor)
{
    return cursor.visit(
        [](Gfx::StandardCursor standard_cursor) { return standard_ns_cursor(standard_cursor); },
        [](Gfx::ImageCursor const& image_cursor) -> NSCursor* {
            auto const* bitmap = image_cursor.bitmap.is_valid() ? image_cursor.bitmap.bitmap() : nullptr;
            if (!bitmap)
                return NSCursor.arrowCursor;
            auto* image = LBImageFromBitmap(*bitmap);
            return [[NSCursor alloc] initWithImage:image hotSpot:NSMakePoint(image_cursor.hotspot.x(), image_cursor.hotspot.y())];
        });
}

}
