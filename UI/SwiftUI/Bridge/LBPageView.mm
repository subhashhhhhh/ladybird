/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/Time.h>
#include <LibCore/ElapsedTimer.h>

#import <Carbon/Carbon.h>
#import <QuartzCore/QuartzCore.h>

#include <LibWebView/StringConversionsMacOS.h>

#import <UI/Qt/LadybirdAccessibilityElement.h>
#import "InputEvents.h"
#import "LBTabInternal.h"

// The page takes typing through the system's input methods, as a text view does.
// AppKit's private call to look the focused element up again and tell assistive technologies, as the Qt frontend uses.
extern "C" void NSAccessibilityHandleFocusChanged();

@interface LBPageView () <NSTextInputClient, LadybirdAccessibilityView>
@end

// A CALayerHost shows the layer tree that another process commits into a CoreAnimation context, given the context's ID.
// It is not public API, so the class is looked up and checked before use (as in UI/Qt/WebContentViewMac.mm).
@protocol LBCoreAnimationLayerHost <NSObject>
@property uint32_t contextId;
@end

// CoreAnimation calls these handlers while it commits a transaction: before the new layer tree goes to the window
// server, and after it has gone but before the window shows it. Neither is public API.
typedef NS_ENUM(unsigned int, LBTransactionPhase) {
    LBTransactionPhasePreLayout,
    LBTransactionPhasePreCommit,
    LBTransactionPhasePostCommit,
};

@interface CATransaction (LBCommitHandlers)
+ (void)addCommitHandler:(void (^)(void))block forPhase:(LBTransactionPhase)phase;
@end

static Class core_animation_layer_host_class()
{
    static Class layer_host_class = []() -> Class {
        Class layer_host_class = NSClassFromString(@"CALayerHost");
        if (!layer_host_class || ![layer_host_class isSubclassOfClass:CALayer.class])
            return nil;
        if (![layer_host_class instancesRespondToSelector:@selector(contextId)] || ![layer_host_class instancesRespondToSelector:@selector(setContextId:)])
            return nil;
        return layer_host_class;
    }();
    return layer_host_class;
}

// The commit of a resize waits no longer than a frame of the display for the page's frame of the new size. A page that
// misses it is not waited for again until the resizing pauses for this many frames. The values are the Qt frontend's.
static constexpr auto held_frame_release_wait_limit = AK::Duration::from_milliseconds(50);
static constexpr int frames_without_resize_that_end_a_resize = 4;

// For the tester's checks: what happened to the last few keys typed into pages.
static NSMutableArray<NSString*>* s_key_log;

static NSString* describe_key(NSEvent* event)
{
    auto flags = event.modifierFlags;
    return [NSString stringWithFormat:@"%@%@%@%@%@%@", (flags & NSEventModifierFlagFunction) ? @"fn" : @"", (flags & NSEventModifierFlagControl) ? @"⌃" : @"", (flags & NSEventModifierFlagOption) ? @"⌥" : @"", (flags & NSEventModifierFlagShift) ? @"⇧" : @"", (flags & NSEventModifierFlagCommand) ? @"⌘" : @"", event.keyCode == 53 ? @"esc" : event.charactersIgnoringModifiers];
}

static void note_key_text(NSString* text)
{
    if (!s_key_log)
        s_key_log = [[NSMutableArray alloc] init];
    [s_key_log addObject:text];
    while (s_key_log.count > 8)
        [s_key_log removeObjectAtIndex:0];
}

// Notes each key the app gets, before anything handles it, and where it goes.
static void watch_keys_arriving()
{
    static id monitor;
    if (monitor)
        return;
    monitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyDown
                                                    handler:^NSEvent*(NSEvent* event) {
                                                        auto* window = event.window;
                                                        note_key_text([NSString stringWithFormat:@"%@ arrived (window %@, responder %@)", describe_key(event), window ? (window.isKeyWindow ? @"key" : @"not key") : @"none", window.firstResponder ? NSStringFromClass([window.firstResponder class]) : @"none"]);
                                                        return event;
                                                    }];
}

static void note_key(NSEvent* event, NSString* route)
{
    note_key_text([NSString stringWithFormat:@"%@ %@", describe_key(event), route]);
}

// The trackpad gesture a scroll step was part of, so that one the page had nothing to scroll for can still become a
// swipe between pages once the page says so, if the fingers have not lifted since.
struct ScrollGestureData final : Web::BrowserInputData {
    explicit ScrollGestureData(u64 gesture)
        : gesture(gesture)
    {
    }
    u64 gesture { 0 };
};

static constexpr CGFloat swipe_indicator_diameter = 40;
static constexpr CGFloat swipe_indicator_travel = 16;

// An element of the page for assistive apps, with what Spinne adds to the shared one: a text field's value can be set,
// as typing does (LAD-56). VoiceOver, Dictation and other assistive apps set it.
// NB: The shared element implements the role, without saying so in its header.
@interface LadybirdAccessibilityElement (Role)
- (NSAccessibilityRole)accessibilityRole;
@end

// With -LadybirdLogWindows YES, the page's focus, pointer lock and accessibility menus, on stderr.
static void log_windows(NSString* message)
{
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"LadybirdLogWindows"])
        fprintf(stderr, "Windows: %s\n", message.UTF8String);
}

@interface LBAccessibilityElement : LadybirdAccessibilityElement
@property (nonatomic, weak) LBPageView* pageView;
@end

@interface LBPageView (AccessibilityTextValue)
- (void)setAccessibilityTextValue:(NSString*)value forNodeID:(int64_t)nodeID;
- (void)showContextMenuAtScreenRect:(NSRect)screenRect;
@end

@implementation LBAccessibilityElement

- (BOOL)isTextField
{
    NSString* role = [self accessibilityRole];
    return [role isEqualToString:NSAccessibilityTextFieldRole] || [role isEqualToString:NSAccessibilityTextAreaRole] || [role isEqualToString:NSAccessibilityComboBoxRole];
}

- (BOOL)accessibilityIsAttributeSettable:(NSString*)attribute
{
    if ([attribute isEqualToString:NSAccessibilityValueAttribute])
        return [self isTextField];
    return [super accessibilityIsAttributeSettable:attribute];
}

- (void)accessibilitySetValue:(id)value forAttribute:(NSString*)attribute
{
    if ([attribute isEqualToString:NSAccessibilityValueAttribute]) {
        // NB: WebContent takes it only for a text field that is neither disabled nor read-only.
        if ([value isKindOfClass:NSString.class] && [self isTextField])
            [self.pageView setAccessibilityTextValue:(NSString*)value forNodeID:self.nodeID];
        return;
    }
    [super accessibilitySetValue:value forAttribute:attribute];
}

// The element's frame on the screen, in AppKit's screen coordinates, as the shared element gives its position: the
// corner of its frame AppKit calls the origin (AppKit turns it top-down for assistive apps).
- (NSRect)screenFrame
{
    // NB: The element answers through the attribute methods, as the Qt frontend's does.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    id position = [self accessibilityAttributeValue:NSAccessibilityPositionAttribute];
    id size = [self accessibilityAttributeValue:NSAccessibilitySizeAttribute];
#pragma clang diagnostic pop
    if (![position isKindOfClass:NSValue.class] || ![size isKindOfClass:NSValue.class])
        return NSZeroRect;
    auto origin = [position pointValue];
    auto extent = [size sizeValue];
    return NSMakeRect(origin.x, origin.y, extent.width, extent.height);
}

// Show Menu (VoiceOver's VO-⇧-M): the element's context menu, as a right-click at its middle would open it.
- (NSArray*)accessibilityActionNames
{
    NSArray* actions = [super accessibilityActionNames];
    if (NSIsEmptyRect([self screenFrame]))
        return actions;
    return [actions arrayByAddingObject:NSAccessibilityShowMenuAction];
}

- (void)accessibilityPerformAction:(NSString*)action
{
    if ([action isEqualToString:NSAccessibilityShowMenuAction]) {
        [self accessibilityPerformShowMenu];
        return;
    }
    [super accessibilityPerformAction:action];
}

// NB: The shared element answers some of the NSAccessibility protocol's methods, and AppKit then sends an assistive
//     app's Show Menu here rather than to accessibilityPerformAction:.
- (BOOL)accessibilityPerformShowMenu
{
    auto frame = [self screenFrame];
    log_windows([NSString stringWithFormat:@"accessibility Show Menu asked of node %lld, frame %@", self.nodeID, NSStringFromRect(frame)]);
    if (NSIsEmptyRect(frame))
        return NO;
    // NB: The assistive app waits for the action to return; the menu then opens on a later turn, so it never waits on
    //     the menu's own loop.
    __weak LBPageView* page_view = self.pageView;
    dispatch_async(dispatch_get_main_queue(), ^{
        [page_view showContextMenuAtScreenRect:frame];
    });
    return YES;
}

@end

@implementation LBPageView {
    // The elements of the shown tab's accessibility tree that assistive technologies were given, by node (LAD-44).
    NSMutableDictionary<NSNumber*, LadybirdAccessibilityElement*>* _accessibilityElements;
    // The fingers' scroll gesture: its number, and its latest step on the touchpad, which a swipe is tracked from.
    u64 _scrollGesture;
    NSEvent* _latestFingerScrollEvent;
    CAShapeLayer* _swipeIndicator;
    // While the page holds the pointer: where it was locked, in the view's device pixels and on the screen.
    BOOL _pointerLocked;
    // A drag that chooses the area of a screenshot, from where it started.
    BOOL _screenshotDragging;
    NSPoint _screenshotDragStart;
    Web::DevicePixelPoint _pointerLockPosition;
    Web::DevicePixelPoint _pointerLockScreenPosition;
    CALayer<LBCoreAnimationLayerHost>* _hostLayer;
    NSSize _viewportSize;
    NSSize _windowSize;
    NSPoint _windowPosition;
    double _devicePixelRatio;
    NSInteger _lastPressureStage;
    BOOL _visible;

    NSTrackingArea* _trackingArea;
    NSEventModifierFlags _modifierFlags;
    // A key event the page did not use, which goes back through AppKit, as to the menus. This view lets it pass.
    NSEvent* _eventBeingRedispatched;
    NSCursor* _cursor;
    id _commandKeyUpMonitor;
    BOOL _cursorHidden;
    BOOL _hasSystemFocus;
    BOOL _inert;

    u64 _resizeToken;
    BOOL _pageLagsBehindResize;
    Optional<Core::ElapsedTimer> _sinceLastResize;

    // The input method's composition, shown in the page until it commits, and where it starts in the text around the
    // caret (see -textAroundCaret).
    NSString* _markedText;
    NSRange _markedSelectedRange;
    NSUInteger _markedTextStart;
    // While the input method handles a key: the key, and what it did with it.
    NSEvent* _keyBeingInterpreted;
    BOOL _keyInsertedItsOwnText;
    BOOL _keyRanACommand;
    BOOL _keyWasTakenByInputMethod;
    NSString* _lastCommand;
    // While a password field of the page has the keyboard here (see -updateSecureInput).
    BOOL _secureInput;
}

+ (NSString*)keyLog
{
    return s_key_log.count ? [s_key_log componentsJoinedByString:@"; "] : @"none";
}

- (instancetype)initWithFrame:(NSRect)frame
{
    if (!(self = [super initWithFrame:frame]))
        return nil;
    self.wantsLayer = YES;
    self.layerContentsRedrawPolicy = NSViewLayerContentsRedrawNever;
    self.layer.masksToBounds = YES;
    self.layer.cornerCurve = kCACornerCurveContinuous;
    self.layer.backgroundColor = NSColor.whiteColor.CGColor;
    return self;
}

- (void)dealloc
{
    [self detachFromTab];
    if (_commandKeyUpMonitor)
        [NSEvent removeMonitor:_commandKeyUpMonitor];
}

- (void)setPageBackgroundColor:(Gfx::Color)color
{
    // NB: A page that hasn't said yet has no color, and shows white, as a page does by default.
    if (color.alpha() == 0) {
        self.layer.backgroundColor = NSColor.whiteColor.CGColor;
        return;
    }
    auto* background = CGColorCreateSRGB(color.red() / 255.0, color.green() / 255.0, color.blue() / 255.0, 1.0);
    self.layer.backgroundColor = background;
    CGColorRelease(background);
}

- (BOOL)isFlipped
{
    return YES;
}

- (void)setCornerRadius:(CGFloat)cornerRadius
{
    _cornerRadius = cornerRadius;
    self.layer.cornerRadius = cornerRadius;
}

#pragma mark - Accessibility

// The page's own accessibility tree goes under this element (LAD-44), as the Qt frontend's WebContentViewAccessibility
// does it: LadybirdAccessibilityElement, the Qt frontend's, wraps each node, and this view is its
// LadybirdAccessibilityView. The tree is the engine view's, so it lives on while the tab is in the background; this view
// only vends elements for the tab it shows.

- (nullable WebView::AccessibilityTreeManager*)accessibilityManager
{
    auto* view = _tab.engineView;
    return view ? &view->accessibility_manager() : nullptr;
}

// The elements hold raw pointers into the tree, and an assistive technology can hold them longer than this view shows
// the tab, so they're made inert when it stops.
- (void)invalidateAccessibilityElements
{
    for (LadybirdAccessibilityElement* element in _accessibilityElements.allValues)
        [element invalidate];
    [_accessibilityElements removeAllObjects];
}

- (void)accessibilityTreeDidUpdate:(BOOL)announceLoad reportFocus:(BOOL)reportFocus removedIDs:(Optional<Vector<i64>> const&)removedIDs
{
    auto* manager = self.accessibilityManager;
    if (!manager)
        return;
    // Elements of the nodes that are still there stay, so the handles an assistive technology holds stay good.
    NSMutableArray<NSNumber*>* stale = [NSMutableArray array];
    if (removedIDs.has_value()) {
        for (auto id : *removedIDs) {
            if (_accessibilityElements[@(id)] && !manager->node(id))
                [stale addObject:@(id)];
        }
    } else {
        for (NSNumber* key in _accessibilityElements) {
            if (!manager->node(key.longLongValue))
                [stale addObject:key];
        }
    }
    for (NSNumber* key in stale) {
        [_accessibilityElements[key] invalidate];
        [_accessibilityElements removeObjectForKey:key];
    }
    // NB: No notification for the update itself: VoiceOver would move its cursor back to the top of the page.
    if (!announceLoad && !reportFocus)
        return;
    if (!self.holdsKeyboardFocus)
        return;
    if (announceLoad)
        NSAccessibilityPostNotification(self, @"AXLoadComplete");
    NSAccessibilityHandleFocusChanged();
}

- (void)accessibilityFocusDidChange:(i64)nodeID
{
    // A page can move its focus at any time, from a timer for example; that's only told while the page has the keyboard.
    if (!self.holdsKeyboardFocus)
        return;
    if (id element = [self accessibilityElementForNodeID:nodeID]) {
        NSAccessibilityPostNotification(element, NSAccessibilityFocusedUIElementChangedNotification);
        NSAccessibilityHandleFocusChanged();
    }
}

- (BOOL)holdsKeyboardFocus
{
    return self.window.isKeyWindow && self.window.firstResponder == self;
}

// An assistive technology asking about the page is the sign that one runs, and the tree is fetched from then on.
- (void)noteAssistiveTechnology
{
    if (auto* view = _tab.engineView)
        view->assistive_technology_did_appear();
}

- (id)accessibilityElementForNodeID:(int64_t)nodeID
{
    if (auto* existing = _accessibilityElements[@(nodeID)])
        return existing;
    auto* manager = self.accessibilityManager;
    if (!manager || !manager->node(nodeID))
        return nil;
    if (!_accessibilityElements)
        _accessibilityElements = [NSMutableDictionary dictionary];
    auto* element = [[LBAccessibilityElement alloc] initWithNodeID:nodeID manager:manager view:self];
    element.pageView = self;
    _accessibilityElements[@(nodeID)] = element;
    return element;
}

// The tree's bounds are in CSS pixels, and WebContent folds the zoom level into its device scale, so a CSS pixel is
// zoom_level points (see the Qt frontend's WebContentViewAccessibility.mm).
- (double)accessibilityZoomLevel
{
    auto* view = _tab.engineView;
    return view ? view->state().zoom_level : 1.0;
}

- (NSRect)accessibilityScreenRectForViewRect:(NSRect)viewRect
{
    if (!self.window)
        return NSZeroRect;
    auto zoom = self.accessibilityZoomLevel;
    auto zoomed = NSMakeRect(viewRect.origin.x * zoom, viewRect.origin.y * zoom, viewRect.size.width * zoom, viewRect.size.height * zoom);
    return [self.window convertRectToScreen:[self convertRect:zoomed toView:nil]];
}

- (NSRect)accessibilityViewRectForScreenPoint:(NSPoint)screenPoint
{
    if (!self.window)
        return NSZeroRect;
    auto window_rect = [self.window convertRectFromScreen:NSMakeRect(screenPoint.x, screenPoint.y, 0, 0)];
    auto point = [self convertPoint:window_rect.origin fromView:nil];
    auto zoom = self.accessibilityZoomLevel;
    return NSMakeRect(point.x / zoom, point.y / zoom, 0, 0);
}

- (void)setAccessibilityTextValue:(NSString*)value forNodeID:(int64_t)nodeID
{
    if (auto* view = _tab.engineView)
        view->set_accessibility_text_value(nodeID, WebView::ns_string_to_string(value));
}

// NB: The engine opens a context menu for a press of the secondary button, so the right-click is sent as the mouse
//     would send it, down and up, at the middle of the part of the element in view. The menu then runs as for the mouse.
- (void)showContextMenuAtScreenRect:(NSRect)screenRect
{
    if (!self.window || !_tab.engineView) {
        log_windows(@"accessibility Show Menu: no window or page");
        return;
    }
    auto window_rect = [self.window convertRectFromScreen:screenRect];
    auto element_rect = [self convertRect:window_rect fromView:nil];
    auto view_rect = NSIntersectionRect(element_rect, self.bounds);
    if (NSIsEmptyRect(view_rect)) {
        log_windows([NSString stringWithFormat:@"accessibility Show Menu: the element at %@ in the page view is outside it, %@", NSStringFromRect(element_rect), NSStringFromRect(self.bounds)]);
        return;
    }
    auto location = [self convertPoint:NSMakePoint(NSMidX(view_rect), NSMidY(view_rect)) toView:nil];
    // NB: A right-click brings its app and window forward before the menu opens; a menu opened in an app that isn't
    //     active stays in its loop where no assistive app sees it. So Show Menu does so too.
    // NB: The cooperative activate waits for the active app to yield, which it needn't; an assistive app's explicit
    //     request is reason enough to take the front.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    [NSApp activateIgnoringOtherApps:YES];
#pragma clang diagnostic pop
    [self.window makeKeyAndOrderFront:nil];
    _tab.nextMenuIsForAssistiveApp = YES;
    log_windows([NSString stringWithFormat:@"accessibility Show Menu at %.0f,%.0f of the page, app active %d, window key %d", NSMidX(view_rect), NSMidY(view_rect), NSApp.isActive, self.window.isKeyWindow]);
    for (NSEventType type : { NSEventTypeRightMouseDown, NSEventTypeRightMouseUp }) {
        auto* event = [NSEvent mouseEventWithType:type location:location modifierFlags:0 timestamp:NSProcessInfo.processInfo.systemUptime
                                     windowNumber:self.window.windowNumber context:nil eventNumber:0 clickCount:1 pressure:type == NSEventTypeRightMouseDown ? 1 : 0];
        // NB: An event made here has the button number of the left button, whatever its type, so the button is named.
        if (type == NSEventTypeRightMouseDown)
            [self mouseDownWithEvent:event button:Web::UIEvents::MouseButton::Secondary];
        else
            [self mouseUpWithEvent:event button:Web::UIEvents::MouseButton::Secondary];
    }
}

- (void)performAccessibilityAction:(NSString*)action forNodeID:(int64_t)nodeID
{
    auto* view = _tab.engineView;
    if (!view)
        return;
    // An assistive technology that moves the focus into the page moves the keyboard there too, as a click does.
    if ([action isEqualToString:@"focus"] && self.window.firstResponder != self && self.acceptsFirstResponder)
        [self.window makeFirstResponder:self];
    view->perform_accessibility_action(nodeID, WebView::ns_string_to_string(action));
}

- (NSURL*)accessibilityPageURL
{
    return _tab.url;
}

- (NSArray*)accessibilityChildren
{
    [self noteAssistiveTechnology];
    auto* manager = self.accessibilityManager;
    auto const* root = manager && !manager->is_empty() ? manager->root() : nullptr;
    if (!root)
        return @[];
    id element = [self accessibilityElementForNodeID:root->id];
    return element ? @[ element ] : @[];
}

- (NSArray*)accessibilityChildrenInNavigationOrder
{
    return [self accessibilityChildren];
}

- (id)accessibilityFocusedUIElement
{
    auto* manager = self.accessibilityManager;
    auto const* root = manager && !manager->is_empty() ? manager->root() : nullptr;
    if (!root)
        return self;
    // The focused element, or else the AXWebArea, which VoiceOver reads from the top on a page load.
    if (auto focused = manager->focused_node_id(); focused.has_value()) {
        if (id element = [self accessibilityElementForNodeID:*focused])
            return element;
    }
    return [self accessibilityElementForNodeID:root->id] ?: self;
}

- (id)accessibilityHitTest:(NSPoint)point
{
    [self noteAssistiveTechnology];
    auto* manager = self.accessibilityManager;
    if (!manager || manager->is_empty())
        return self;
    auto rect = [self accessibilityViewRectForScreenPoint:point];
    auto const* hit = manager->hit_test({ static_cast<int>(rect.origin.x), static_cast<int>(rect.origin.y) });
    // Unnamed generic boxes and paragraphs are skipped for what holds them.
    while (hit) {
        auto role = hit->role.view();
        if (!((role == "generic"sv || role == "paragraph"sv) && hit->name.is_empty()))
            break;
        if (hit->parent_id == -1)
            return self;
        hit = manager->node(hit->parent_id);
    }
    return hit ? ([self accessibilityElementForNodeID:hit->id] ?: self) : self;
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

- (NSArray*)accessibilityParameterizedAttributeNames
{
    return @[ @"AXUIElementsForSearchPredicate", @"AXUIElementCountForSearchPredicate", @"AXIndexForChildUIElement" ];
}

- (id)accessibilityAttributeValue:(NSString*)attribute forParameter:(id)parameter
{
    if ([attribute isEqualToString:@"AXIndexForChildUIElement"]) {
        auto index = [[self accessibilityChildren] indexOfObjectIdenticalTo:parameter];
        return index != NSNotFound ? @(index) : nil;
    }
    // VoiceOver's searches (its rotor, say) go to the web area.
    auto* manager = self.accessibilityManager;
    auto const* root = manager ? manager->root() : nullptr;
    if (!root)
        return nil;
    id element = [self accessibilityElementForNodeID:root->id];
    if ([element respondsToSelector:@selector(accessibilityAttributeValue:forParameter:)])
        return [element accessibilityAttributeValue:attribute forParameter:parameter];
    return nil;
}

#pragma clang diagnostic pop

// NB: An NSView is not in the accessibility tree unless it says it is an element.
- (BOOL)isAccessibilityElement
{
    return YES;
}

- (NSAccessibilityRole)accessibilityRole
{
    return NSAccessibilityGroupRole;
}

- (NSString*)accessibilityLabel
{
    return @"Page";
}

// Assistive apps can move the keyboard to the page, as clicking it does.
- (BOOL)isAccessibilityFocused
{
    return self.window.firstResponder == self;
}

- (void)setAccessibilityFocused:(BOOL)focused
{
    if (focused && self.acceptsFirstResponder)
        [self.window makeFirstResponder:self];
}

- (BOOL)isAccessibilitySelectorAllowed:(SEL)selector
{
    if (selector == @selector(setAccessibilityFocused:))
        return YES;
    return [super isAccessibilitySelectorAllowed:selector];
}

#pragma mark - The tab

- (void)setTab:(LBTab*)tab
{
    if (tab == _tab)
        return;
    [self detachFromTab];
    // A tab moved to another window leaves the page view that showed it there.
    if (auto* other = tab.pageView; other && other != self)
        [other releaseTab];
    _tab = tab;
    tab.pageView = self;
    _hasPresentedFrame = NO;
    _visible = NO;
    _viewportSize = NSZeroSize;
    _windowSize = NSZeroSize;
    _windowPosition = NSMakePoint(NAN, NAN);
    _devicePixelRatio = 0;

    auto* view = tab.engineView;
    if (!view) {
        [self giveUpKeyboardIfUnusable];
        [self updateHostLayer];
        [self notifyFrameChange];
        return;
    }

    __weak LBPageView* weak_self = self;
    view->on_remote_layer_change = [weak_self] {
        [weak_self updateHostLayer];
    };
    view->on_frame_presented = [weak_self] {
        [weak_self didPresentFrame];
    };
    view->on_unhandled_key_event = [weak_self](Web::KeyEvent& event) {
        [weak_self redispatchUnhandledKeyEvent:event];
    };
    view->on_cursor_change = [weak_self] {
        [weak_self updateCursor];
    };
    // NB: Where the page hasn't drawn yet, as while it resizes, its own background shows rather than white, which a
    //     dark page would flash, as the Qt frontend's layer does.
    view->on_page_background_color_change = [weak_self](Gfx::Color color) {
        [weak_self setPageBackgroundColor:color];
    };
    [self setPageBackgroundColor:view->state().page_background_color];
    view->on_tooltip_change = [weak_self] {
        [weak_self updateTooltip];
    };
    view->on_input_method_state_change = [weak_self] {
        [weak_self inputMethodStateChanged];
    };
    view->on_accessibility_tree_update = [weak_self](bool announce_load, bool report_focus, Optional<Vector<i64>> const& removed_ids) {
        [weak_self accessibilityTreeDidUpdate:announce_load reportFocus:report_focus removedIDs:removed_ids];
    };
    view->on_accessibility_focus_change = [weak_self](i64 node_id) {
        [weak_self accessibilityFocusDidChange:node_id];
    };
    view->on_finish_handling_mouse_event = [weak_self](Web::MouseEvent const& event, Web::EventResult result) {
        if (result != Web::EventResult::NothingToScroll)
            return;
        if (auto const* data = as_if<ScrollGestureData>(event.browser_data.ptr()))
            [weak_self trackSwipeOfGesture:data->gesture wheelEvent:event];
    };
    view->request_remote_layer();
    view->update_screen_rects();
    view->set_current_tab_of_window(true);
    _hasSystemFocus = NO;
    [self updateSystemFocus];
    [self updateCursor];
    [self updateTooltip];
    [self updateHostLayer];
    [self updateGeometry];
    [self updateVisibility];
    [self notifyFrameChange];
}

// Lets go of the tab, which another page view now shows.
- (void)releaseTab
{
    [self detachFromTab];
    _tab = nil;
    _hasPresentedFrame = NO;
    [self giveUpKeyboardIfUnusable];
    [self updateHostLayer];
    [self notifyFrameChange];
}

- (void)detachFromTab
{
    [self finishComposition];
    [self setSecureInput:NO];
    [self invalidateAccessibilityElements];
    if (_tab.pageView == self)
        _tab.pageView = nil;
    if (auto* view = _tab.engineView) {
        view->on_remote_layer_change = nullptr;
        view->on_frame_presented = nullptr;
        view->on_unhandled_key_event = nullptr;
        view->on_cursor_change = nullptr;
        view->on_page_background_color_change = nullptr;
        view->on_tooltip_change = nullptr;
        view->on_input_method_state_change = nullptr;
        view->on_finish_handling_mouse_event = nullptr;
        view->on_accessibility_tree_update = nullptr;
        view->on_accessibility_focus_change = nullptr;
        // A tab that goes to the background lets go of the pointer.
        if (_pointerLocked) {
            log_windows(@"pointer lock let go: the tab went to the background");
            [self pointerLockDidChange:NO];
            [_tab exitPointerLock];
        }
        // The tab goes to the background: hidden, and without the keyboard.
        if (_visible)
            view->set_visible(false);
        if (_hasSystemFocus)
            view->set_has_system_focus(false);
        view->set_current_tab_of_window(false);
    }
    _visible = NO;
    _hasSystemFocus = NO;
    [self showCursor];
}

- (void)didPresentFrame
{
    auto* view = _tab.engineView;
    if (!view)
        return;
    _hasPresentedFrame = YES;
    [self notifyFrameChange];
}

- (void)notifyFrameChange
{
    if (self.onFrameChange)
        self.onFrameChange();
}

#pragma mark - The remote layer

- (void)updateHostLayer
{
    auto* view = _tab.engineView;
    auto context_id = view ? view->remote_layer_context_id() : 0;
    if (context_id == 0 || !core_animation_layer_host_class()) {
        [_hostLayer removeFromSuperlayer];
        _hostLayer = nil;
        return;
    }

    if (!_hostLayer || _hostLayer.contextId != context_id) {
        auto* host = static_cast<CALayer<LBCoreAnimationLayerHost>*>([[core_animation_layer_host_class() alloc] init]);
        host.anchorPoint = CGPointZero;
        host.contextId = context_id;
        // NB: The host follows the view's size at once, rather than animating to it.
        host.actions = @{
            @"bounds" : NSNull.null,
            @"position" : NSNull.null,
            @"hidden" : NSNull.null,
        };
        [self.layer addSublayer:host];
        [_hostLayer removeFromSuperlayer];
        _hostLayer = host;
    }
    [self layoutHostLayer];
}

- (void)layoutHostLayer
{
    if (!_hostLayer)
        return;
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    _hostLayer.frame = self.layer.bounds;
    [CATransaction commit];
}

#pragma mark - Geometry and visibility

- (void)setFrameSize:(NSSize)newSize
{
    BOOL changes_size = !NSEqualSizes(newSize, self.frame.size);
    [super setFrameSize:newSize];
    if (!changes_size)
        return;
    [self synchronizeResize];
    [self layoutHostLayer];
    [self updateGeometry];
}

- (void)viewDidChangeBackingProperties
{
    [super viewDidChangeBackingProperties];
    [self updateGeometry];
}

- (void)viewDidMoveToWindow
{
    [super viewDidMoveToWindow];
    [NSNotificationCenter.defaultCenter removeObserver:self];
    if (auto* window = self.window) {
        for (NSNotificationName name in @[ NSWindowDidChangeOcclusionStateNotification, NSWindowDidMiniaturizeNotification, NSWindowDidDeminiaturizeNotification ])
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowVisibilityDidChange:) name:name object:window];
        for (NSNotificationName name in @[ NSApplicationDidHideNotification, NSApplicationDidUnhideNotification ])
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowVisibilityDidChange:) name:name object:NSApp];
        for (NSNotificationName name in @[ NSWindowDidBecomeKeyNotification, NSWindowDidResignKeyNotification ])
            [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowKeyStateDidChange:) name:name object:window];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowFrameDidChange:) name:NSWindowDidResizeNotification object:window];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowFrameDidChange:) name:NSWindowDidMoveNotification object:window];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(screenParametersDidChange:) name:NSApplicationDidChangeScreenParametersNotification object:NSApp];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowDidChangeScreen:) name:NSWindowDidChangeScreenNotification object:window];
    }
    [self updateGeometry];
    [self updateVisibility];
    [self updateSystemFocus];
    [self watchCommandKeyUps];
}

// AppKit sends no keyUp: for a key released while ⌘ is held: NSApplication drops it rather than give it to the key
// window. The page must hear the key come up all the same (as it does in the Qt frontend), so this catches those
// key-ups before AppKit drops them.
- (void)watchCommandKeyUps
{
    if (_commandKeyUpMonitor) {
        [NSEvent removeMonitor:_commandKeyUpMonitor];
        _commandKeyUpMonitor = nil;
    }
    if (!self.window)
        return;
    watch_keys_arriving();
    __weak LBPageView* weak_self = self;
    _commandKeyUpMonitor = [NSEvent addLocalMonitorForEventsMatchingMask:NSEventMaskKeyUp
                                                                 handler:^NSEvent*(NSEvent* event) {
                                                                     LBPageView* page_view = weak_self;
                                                                     if (!page_view || !(event.modifierFlags & NSEventModifierFlagCommand))
                                                                         return event;
                                                                     if (event.window != page_view.window || page_view.window.firstResponder != page_view)
                                                                         return event;
                                                                     [page_view keyUp:event];
                                                                     return nil;
                                                                 }];
}

- (void)screenParametersDidChange:(NSNotification*)notification
{
    if (auto* view = _tab.engineView)
        view->update_screen_rects();
    [self updateGeometry];
}

- (void)windowVisibilityDidChange:(NSNotification*)notification
{
    [self updateVisibility];
}

- (void)windowFrameDidChange:(NSNotification*)notification
{
    [self updateGeometry];
}

- (void)windowDidChangeScreen:(NSNotification*)notification
{
    [self updateGeometry];
}

// Sends the tab what changed of the viewport (in device pixels), the device pixel ratio and the window's size.
- (void)updateGeometry
{
    auto* view = _tab.engineView;
    auto* window = self.window;
    if (!view || !window)
        return;

    auto device_pixel_ratio = window.backingScaleFactor;
    auto backing_size = [self convertSizeToBacking:self.bounds.size];
    auto viewport_size = NSMakeSize(round(backing_size.width), round(backing_size.height));
    if (viewport_size.width < 1 || viewport_size.height < 1)
        return;

    BOOL changed = NO;
    if (!NSEqualSizes(viewport_size, _viewportSize) || device_pixel_ratio != _devicePixelRatio) {
        _viewportSize = viewport_size;
        _devicePixelRatio = device_pixel_ratio;
        view->set_viewport({ static_cast<int>(viewport_size.width), static_cast<int>(viewport_size.height) }, device_pixel_ratio);
        changed = YES;
    }

    auto window_size = window.frame.size;
    if (!NSEqualSizes(window_size, _windowSize)) {
        _windowSize = window_size;
        view->set_window_size({ static_cast<int>(window_size.width), static_cast<int>(window_size.height) });
    }

    // NB: AppKit measures from the bottom-left of the main screen, upward; pages measure from its top-left, downward.
    if (auto* main_screen = NSScreen.screens.firstObject) {
        auto window_position = NSMakePoint(window.frame.origin.x, NSHeight(main_screen.frame) - NSMaxY(window.frame));
        if (!NSEqualPoints(window_position, _windowPosition)) {
            _windowPosition = window_position;
            view->set_window_position({ static_cast<int>(window_position.x), static_cast<int>(window_position.y) });
        }
    }

    if (changed)
        [self notifyFrameChange];
}

- (void)updateVisibility
{
    auto* view = _tab.engineView;
    if (!view)
        return;
    auto* window = self.window;
    // NB: Like the Qt frontend, a window that other windows cover still counts as visible. Only a window that is not
    //     on screen at all hides its page: one that is minimized, closed, or in a hidden app.
    BOOL visible = window && window.isVisible && !window.isMiniaturized && !NSApp.isHidden;
    if (visible == _visible)
        return;
    _visible = visible;
    view->set_visible(visible);
}

- (NSSize)viewportSize
{
    return _viewportSize;
}

#pragma mark - Synchronized resize

- (AK::Duration)displayFrameInterval
{
    auto frames_per_second = self.window.screen ? self.window.screen.maximumFramesPerSecond : 60;
    if (frames_per_second <= 0)
        frames_per_second = 60;
    return AK::Duration::from_nanoseconds(1'000'000'000 / frames_per_second);
}

// A resize commits the window's new size before the page has a frame of that size, unless the commit waits for it. The
// Hub holds the page's changes from the first resize of a transaction, the commit waits for a frame laid out at the new
// size before it sends the window's layer tree, and the Hub lets its changes go after that, when the window server
// shows the two together. Ported from the Qt frontend's WebContentView::synchronize_resize_with_remote_layer().
- (void)synchronizeResize
{
    auto* view = _tab.engineView;
    if (!view || !_hostLayer || _resizeToken != 0 || !self.window || !_visible)
        return;

    auto frame_interval = [self displayFrameInterval];
    auto resizing_paused = !_sinceLastResize.has_value()
        || _sinceLastResize->elapsed_time() >= AK::Duration::from_nanoseconds(frame_interval.to_nanoseconds() * frames_without_resize_that_end_a_resize);
    _sinceLastResize = Core::ElapsedTimer::start_new();
    if (resizing_paused)
        _pageLagsBehindResize = NO;
    if (_pageLagsBehindResize)
        return;

    if (![CATransaction respondsToSelector:@selector(addCommitHandler:forPhase:)])
        return;

    static u64 s_next_token = 1;
    auto token = s_next_token++;
    _resizeToken = token;
    view->begin_synchronized_resize(token);

    __weak LBPageView* weak_self = self;
    [CATransaction addCommitHandler:^{
        [weak_self awaitResizedFrame:token];
    }
                           forPhase:LBTransactionPhasePreCommit];
    [CATransaction addCommitHandler:^{
        [weak_self releaseResizedFrame:token];
    }
                           forPhase:LBTransactionPhasePostCommit];
}

- (void)awaitResizedFrame:(u64)token
{
    auto* view = _tab.engineView;
    if (!view || token != _resizeToken)
        return;
    // NB: The viewport went with the resize (updateGeometry). This asks for a frame of it, and waits for the Hub to hold one.
    Gfx::IntSize size { static_cast<int>(_viewportSize.width), static_cast<int>(_viewportSize.height) };
    if (!view->await_synchronized_resize_frame(token, size, [self displayFrameInterval]))
        _pageLagsBehindResize = YES;
}

- (void)releaseResizedFrame:(u64)token
{
    if (token != _resizeToken)
        return;
    _resizeToken = 0;
    if (auto* view = _tab.engineView)
        view->commit_synchronized_resize(token, held_frame_release_wait_limit);
}

#pragma mark - Focus

- (BOOL)acceptsFirstResponder
{
    return !_inert && _tab.engineView != nullptr;
}

- (BOOL)inert
{
    return _inert;
}

- (void)setInert:(BOOL)inert
{
    if (inert == _inert)
        return;
    _inert = inert;
    [self giveUpKeyboardIfUnusable];
    // NB: It does not take the keyboard back here when it is in use again: that is the window's to decide, which knows
    //     whether a field is about to have it (see WindowModel givePageKeyboardIfUnclaimed).
}

// NB: A view that can't take keys must not keep the keyboard: a shortcut pressed then went through keyDown: up to the
//     window from inside the window's own pass over its views, and AppKit aborted the app (⌘, in a window with no tab).
- (void)giveUpKeyboardIfUnusable
{
    if ((_inert || !_tab.engineView) && self.window.firstResponder == self)
        [self.window makeFirstResponder:nil];
}

- (BOOL)acceptsFirstMouse:(NSEvent*)event
{
    // NB: A click on the page of a window in the background only brings the window forward, as in Safari.
    return NO;
}

- (BOOL)becomeFirstResponder
{
    BOOL became = [super becomeFirstResponder];
    [self updateSystemFocus];
    return became;
}

- (BOOL)resignFirstResponder
{
    BOOL resigned = [super resignFirstResponder];
    if (resigned)
        [self finishComposition];
    // NB: The first responder changes after this returns.
    dispatch_async(dispatch_get_main_queue(), ^{
        [self updateSystemFocus];
    });
    return resigned;
}

- (void)windowKeyStateDidChange:(NSNotification*)notification
{
    [self updateSystemFocus];
}

// The page has the system's focus while this view takes the keyboard's input in the key window.
- (void)updateSystemFocus
{
    [self updateSystemFocusTellingAgain:NO];
}

// NB: A press tells the page again that it has the focus, as a page that replaced the one told before, in a process of
//     its own, may not have heard; a page refuses what needs the focus, as pointer lock, without it.
- (void)updateSystemFocusTellingAgain:(BOOL)again
{
    auto* view = _tab.engineView;
    if (!view)
        return;
    BOOL has_focus = self.window.isKeyWindow && self.window.firstResponder == self;
    [self updateSecureInput];
    if (has_focus == _hasSystemFocus && !(again && has_focus))
        return;
    if (has_focus != _hasSystemFocus)
        log_windows([NSString stringWithFormat:@"page focus %d (key window %d, first responder %d)", has_focus, self.window.isKeyWindow, self.window.firstResponder == self]);
    _hasSystemFocus = has_focus;
    view->set_has_system_focus(has_focus);
}

#pragma mark - Keys

- (BOOL)performKeyEquivalent:(NSEvent*)event
{
    if (event.type == NSEventTypeKeyDown)
        note_key(event, [NSString stringWithFormat:@"performKeyEquivalent (first responder: %@)", self.window.firstResponder == self ? @"yes" : @"no"]);
    // Shortcuts with ⌘ or ⌃ come here before keyDown:. The page gets them first, as with ⌘C in a text field, but for
    // the browser's own; and those it does not use go back to the menus (see redispatchUnhandledKeyEvent:).
    if (event.window != self.window || self.window.firstResponder != self || event == _eventBeingRedispatched)
        return NO;
    // NB: Without a page to give it to, the shortcut is the menus'. keyDown: would pass it up to the window, which
    //     starts this same pass over the window's views again from inside it; AppKit aborts the app for that.
    if (_inert || !_tab.engineView)
        return NO;
    if (Ladybird::is_browser_reserved_key_equivalent(event))
        return NO;
    [self keyDown:event];
    return YES;
}

- (void)keyDown:(NSEvent*)event
{
    note_key(event, @"keyDown");
    if (event == _eventBeingRedispatched)
        return;
    auto* view = _tab.engineView;
    if (!view || _inert) {
        [super keyDown:event];
        return;
    }
    // NB: A shortcut the browser keeps for itself comes here when no menu item took it. It is still not the page's.
    if (Ladybird::is_browser_reserved_key_equivalent(event)) {
        [super keyDown:event];
        return;
    }
    auto key_event = Ladybird::key_event_from_ns(Web::KeyEvent::Type::KeyDown, event);
    // Escape closes the passkey card or permission prompt over the page, which the page has kept the keyboard from.
    if (key_event.key == Web::UIEvents::KeyCode::Key_Escape && key_event.modifiers == Web::UIEvents::Mod_None && !self.hasMarkedText && [_tab closePromptForEscape])
        return;
    // Escape stops a page that is loading, as in the Qt frontend.
    // NB: Not while composing, which Escape cancels.
    if (key_event.key == Web::UIEvents::KeyCode::Key_Escape && key_event.modifiers == Web::UIEvents::Mod_None && _tab.isLoading && !self.hasMarkedText) {
        [_tab stopLoading];
        return;
    }
    // In a text field, the key goes through the input method first, which can take it for its composition (as for
    // Japanese, a dead key or a held key's accents). A key it lets through, typing itself or running a command such as
    // moving the caret, goes to the page as a key event, so that the page sees its keydown.
    // Escape cancels a composition: what was marked goes, and nothing is typed in its place.
    // NB: AppKit's own answer to Escape can be to commit what was marked, as it does for a dead key's accent.
    if (key_event.key == Web::UIEvents::KeyCode::Key_Escape && self.hasMarkedText) {
        _markedText = nil;
        [self.inputContext discardMarkedText];
        view->set_marked_text_from_input_method({});
        note_key(event, @"canceled the composition");
        return;
    }
    if ([self keyGoesThroughInputMethod:event]) {
        BOOL was_composing = self.hasMarkedText;
        _keyBeingInterpreted = event;
        _keyInsertedItsOwnText = NO;
        _keyRanACommand = NO;
        _keyWasTakenByInputMethod = NO;
        [self.inputContext handleEvent:event];
        _keyBeingInterpreted = nil;
        if (was_composing || _keyWasTakenByInputMethod || (!_keyInsertedItsOwnText && !_keyRanACommand)) {
            note_key(event, was_composing ? @"went to the composition" : _keyWasTakenByInputMethod ? @"taken by the input method" : @"dropped: no text, no command");
            return;
        }
        note_key(event, _keyRanACommand ? [NSString stringWithFormat:@"sent, command %@", _lastCommand] : @"sent, own text");
    } else {
        note_key(event, @"sent, past the input method");
    }
    view->enqueue_key_event(move(key_event));
}

- (BOOL)keyGoesThroughInputMethod:(NSEvent*)event
{
    auto* view = _tab.engineView;
    if (!view || !view->state().input_method_state.is_enabled || !self.inputContext)
        return NO;
    // NB: ⌘ shortcuts are the page's or the browser's, never the input method's.
    return !(event.modifierFlags & NSEventModifierFlagCommand);
}

- (void)keyUp:(NSEvent*)event
{
    if (event == _eventBeingRedispatched)
        return;
    auto* view = _tab.engineView;
    if (!view) {
        [super keyUp:event];
        return;
    }
    view->enqueue_key_event(Ladybird::key_event_from_ns(Web::KeyEvent::Type::KeyUp, event));
}

// A modifier key going down or up.
- (void)flagsChanged:(NSEvent*)event
{
    if (event == _eventBeingRedispatched)
        return;
    auto* view = _tab.engineView;
    if (!view) {
        [super flagsChanged:event];
        return;
    }
    for (auto flag : { NSEventModifierFlagShift, NSEventModifierFlagControl, NSEventModifierFlagOption, NSEventModifierFlagCommand, NSEventModifierFlagCapsLock }) {
        BOOL was_down = (_modifierFlags & flag) != 0;
        BOOL is_down = (event.modifierFlags & flag) != 0;
        if (was_down == is_down)
            continue;
        view->enqueue_key_event(Ladybird::key_event_from_ns(is_down ? Web::KeyEvent::Type::KeyDown : Web::KeyEvent::Type::KeyUp, event));
    }
    _modifierFlags = event.modifierFlags;
}

#pragma mark - Input methods

- (void)inputMethodStateChanged
{
    auto* view = _tab.engineView;
    if (!view)
        return;
    // The caret moved, so the input method's window moves with it. Leaving the text field ends the composition.
    if (!view->state().input_method_state.is_enabled && self.hasMarkedText) {
        _markedText = nil;
        [self.inputContext discardMarkedText];
    }
    [self.inputContext invalidateCharacterCoordinates];
    [self updateSecureInput];
}

// A password field with the keyboard is typed into as the system's own password fields are (LAD-77): no other app sees
// the keys, and only a plain keyboard layout types into it, so no input method is shown the password, suggests for it
// or learns from it. Leaving the field, the page or the window puts both back as they were.
// NB: Only with -SpinneSecurePasswordInput YES for now: it turns on in the front window alone, so it has yet to be
//     proven there that it goes off at every leave. Left on, it would stop every app's key shortcuts until the quit.
- (void)updateSecureInput
{
    static BOOL is_allowed = [NSUserDefaults.standardUserDefaults boolForKey:@"SpinneSecurePasswordInput"];
    if (!is_allowed)
        return;
    auto* view = _tab.engineView;
    auto const* state = view ? &view->state().input_method_state : nullptr;
    [self setSecureInput:state && state->is_enabled && state->is_sensitive && self.window.isKeyWindow && self.window.firstResponder == self];
}

- (void)setSecureInput:(BOOL)secure
{
    if (secure == _secureInput)
        return;
    _secureInput = secure;
    // NB: The system counts these, so each on is matched by one off, here or as the view lets go of its tab.
    if (secure)
        EnableSecureEventInput();
    else
        DisableSecureEventInput();
    self.inputContext.allowedInputSourceLocales = secure ? @[ NSAllRomanInputSourcesLocaleIdentifier ] : nil;
    log_windows([NSString stringWithFormat:@"secure input %d", secure]);
}

// Commits the composition as it stands, as the page loses the keyboard.
- (void)finishComposition
{
    if (!self.hasMarkedText)
        return;
    [self unmarkText];
    [self.inputContext discardMarkedText];
}

// The text of the field around the caret, as the engine reports it, and where the caret is in it. Ranges the input
// method asks about count in this text, in UTF-16 code units, as NSString does.
- (NSString*)textAroundCaret:(NSUInteger*)caret
{
    auto* view = _tab.engineView;
    if (!view) {
        *caret = 0;
        return @"";
    }
    auto const& state = view->state().input_method_state;
    auto* before = WebView::utf16_string_to_ns_string(state.text_before_cursor);
    *caret = before.length;
    return [before stringByAppendingString:WebView::utf16_string_to_ns_string(state.text_after_cursor)];
}

static Utf16String utf16_from_ns(NSString* string)
{
    // NB: WebView::ns_string_to_utf16_string() can't take an empty string.
    if (string.length == 0)
        return {};
    return WebView::ns_string_to_utf16_string(string);
}

static NSString* plain_string(id string)
{
    return [string isKindOfClass:NSAttributedString.class] ? [(NSAttributedString*)string string] : (NSString*)string;
}

- (void)insertText:(id)string replacementRange:(NSRange)replacementRange
{
    auto* view = _tab.engineView;
    if (!view)
        return;
    auto* text = plain_string(string);
    // A key that types its own text, as most do, goes to the page as the key event that it is.
    if (_keyBeingInterpreted && !self.hasMarkedText && replacementRange.location == NSNotFound && [text isEqualToString:_keyBeingInterpreted.characters]) {
        _keyInsertedItsOwnText = YES;
        return;
    }
    i32 replacement_start = 0;
    i32 replacement_length = 0;
    if (replacementRange.location != NSNotFound) {
        NSUInteger caret = 0;
        [self textAroundCaret:&caret];
        auto start = self.hasMarkedText ? _markedTextStart : caret;
        replacement_start = static_cast<i32>(static_cast<i64>(replacementRange.location) - static_cast<i64>(start));
        replacement_length = static_cast<i32>(replacementRange.length);
    }
    _markedText = nil;
    view->commit_text_from_input_method(utf16_from_ns(text), replacement_start, replacement_length);
    if (_keyBeingInterpreted)
        _keyWasTakenByInputMethod = YES;
}

- (void)setMarkedText:(id)string selectedRange:(NSRange)selectedRange replacementRange:(NSRange)replacementRange
{
    auto* view = _tab.engineView;
    if (!view)
        return;
    auto* text = plain_string(string);
    if (!self.hasMarkedText) {
        NSUInteger caret = 0;
        [self textAroundCaret:&caret];
        _markedTextStart = caret;
    }
    _markedText = text.length > 0 ? [text copy] : nil;
    _markedSelectedRange = selectedRange;
    view->set_marked_text_from_input_method(utf16_from_ns(text));
    if (_keyBeingInterpreted)
        _keyWasTakenByInputMethod = YES;
}

- (void)unmarkText
{
    auto* view = _tab.engineView;
    auto* text = _markedText;
    _markedText = nil;
    if (view && text)
        view->commit_text_from_input_method(utf16_from_ns(text), 0, 0);
}

- (BOOL)hasMarkedText
{
    return _markedText.length > 0;
}

- (NSRange)markedRange
{
    if (!self.hasMarkedText)
        return NSMakeRange(NSNotFound, 0);
    return NSMakeRange(_markedTextStart, _markedText.length);
}

- (NSRange)selectedRange
{
    if (self.hasMarkedText)
        return NSMakeRange(_markedTextStart + _markedSelectedRange.location, _markedSelectedRange.length);
    NSUInteger caret = 0;
    [self textAroundCaret:&caret];
    return NSMakeRange(caret, 0);
}

- (NSArray<NSAttributedStringKey>*)validAttributesForMarkedText
{
    return @[];
}

- (nullable NSAttributedString*)attributedSubstringForProposedRange:(NSRange)range actualRange:(nullable NSRangePointer)actualRange
{
    NSUInteger caret = 0;
    auto* text = [self textAroundCaret:&caret];
    auto clipped = NSIntersectionRange(range, NSMakeRange(0, text.length));
    if (clipped.length == 0 && range.location != text.length)
        return nil;
    if (actualRange)
        *actualRange = clipped;
    return [[NSAttributedString alloc] initWithString:[text substringWithRange:clipped]];
}

// Where the input method shows its window: at the caret, on screen.
- (NSRect)firstRectForCharacterRange:(NSRange)range actualRange:(nullable NSRangePointer)actualRange
{
    if (actualRange)
        *actualRange = range;
    auto* view = _tab.engineView;
    auto rect = NSMakeRect(0, 0, 1, 1);
    if (view) {
        if (auto const& caret = view->state().input_method_state.caret_rect; caret.has_value()) {
            auto scale = _devicePixelRatio > 0 ? _devicePixelRatio : 1;
            rect = NSMakeRect(caret->x().value() / scale, caret->y().value() / scale, max(caret->width().value() / scale, 1.0), max(caret->height().value() / scale, 1.0));
        }
    }
    if (!self.window)
        return NSZeroRect;
    return [self.window convertRectToScreen:[self convertRect:rect toView:nil]];
}

- (NSUInteger)characterIndexForPoint:(NSPoint)point
{
    return NSNotFound;
}

// The Edit menu's items, for the page. Their shortcuts reach the page as keys instead (see performKeyEquivalent:), as a
// page may handle them itself.
- (void)copy:(id)sender
{
    auto* view = _tab.engineView;
    if (!view)
        return;
    view->request_selected_text([](Optional<ByteString> text) {
        if (!text.has_value() || text->is_empty())
            return;
        auto* pasteboard = NSPasteboard.generalPasteboard;
        [pasteboard clearContents];
        [pasteboard setString:[NSString stringWithUTF8String:text->characters()] forType:NSPasteboardTypeString];
    });
}

- (void)cut:(id)sender
{
    if (auto* view = _tab.engineView)
        view->cut_selection();
}

- (void)paste:(id)sender
{
    if (auto* view = _tab.engineView)
        view->paste(false);
}

- (void)pasteAsPlainText:(id)sender
{
    if (auto* view = _tab.engineView)
        view->paste(true);
}

- (void)selectAll:(id)sender
{
    if (auto* view = _tab.engineView)
        view->select_all();
}

- (void)undo:(id)sender
{
    if (auto* view = _tab.engineView)
        view->undo();
}

- (void)redo:(id)sender
{
    if (auto* view = _tab.engineView)
        view->redo();
}

- (BOOL)validateMenuItem:(NSMenuItem*)item
{
    auto* view = _tab.engineView;
    if (!view)
        return NO;
    if (item.action == @selector(undo:))
        return view->state().can_undo;
    if (item.action == @selector(redo:))
        return view->state().can_redo;
    return YES;
}

- (void)doCommandBySelector:(SEL)selector
{
    // NB: The page runs the command itself from the key event (and ⌃ bindings come with it: see key_event_from_ns).
    if (_keyBeingInterpreted) {
        _keyRanACommand = YES;
        _lastCommand = NSStringFromSelector(selector);
    }
}

- (void)redispatchUnhandledKeyEvent:(Web::KeyEvent&)key_event
{
    auto* event = Ladybird::ns_event_of_key_event(key_event);
    if (!event || event.type == NSEventTypeFlagsChanged)
        return;
    auto* previous = _eventBeingRedispatched;
    _eventBeingRedispatched = event;
    [NSApp sendEvent:event];
    _eventBeingRedispatched = previous;
}

#pragma mark - The mouse

- (void)updateTrackingAreas
{
    [super updateTrackingAreas];
    if (_trackingArea)
        [self removeTrackingArea:_trackingArea];
    // NB: Hovering works in a window in the background too, as in other browsers. Without a tracking area, AppKit sends
    //     no mouseMoved: at all.
    _trackingArea = [[NSTrackingArea alloc] initWithRect:NSZeroRect
                                                 options:NSTrackingActiveAlways | NSTrackingInVisibleRect | NSTrackingMouseEnteredAndExited | NSTrackingMouseMoved | NSTrackingCursorUpdate
                                                   owner:self
                                                userInfo:nil];
    [self addTrackingArea:_trackingArea];
}

- (void)sendMouseEvent:(NSEvent*)event type:(Web::MouseEvent::Type)type button:(Web::UIEvents::MouseButton)button
{
    auto* view = _tab.engineView;
    if (!view)
        return;
    auto mouse_event = Ladybird::mouse_event_from_ns(type, event, self, button);
    if (_pointerLocked) {
        // NB: A locked pointer stays where it was locked, and its events tell how far the mouse moved, as in the Qt
        //     frontend. AppKit's deltas are in points, top-down.
        auto ratio = self.window.backingScaleFactor ?: 1;
        mouse_event.position = _pointerLockPosition;
        mouse_event.screen_position = _pointerLockScreenPosition;
        auto moves = type == Web::MouseEvent::Type::MouseMove;
        mouse_event.locked_pointer_movement = Gfx::FloatPoint { static_cast<float>(moves ? event.deltaX * ratio : 0), static_cast<float>(moves ? event.deltaY * ratio : 0) };
    }
    view->enqueue_mouse_event(move(mouse_event));
}

#pragma mark - Pointer lock

- (void)pointerLockDidChange:(BOOL)locked
{
    log_windows([NSString stringWithFormat:@"pointer lock %d (was %d, key window %d, first responder %d)", locked, _pointerLocked, self.window.isKeyWindow, self.window.firstResponder == self]);
    if (locked == _pointerLocked)
        return;
    // Only the window in front, with the keyboard, can hold the pointer.
    if (locked && !self.window.isKeyWindow) {
        log_windows(@"pointer lock refused: the window hasn't the keyboard");
        [_tab exitPointerLock];
        return;
    }
    _pointerLocked = locked;
    if (locked) {
        auto* current = NSApp.currentEvent;
        auto location = current && current.window == self.window ? [self convertPoint:current.locationInWindow fromView:nil] : [self convertPoint:[self.window mouseLocationOutsideOfEventStream] fromView:nil];
        auto ratio = self.window.backingScaleFactor ?: 1;
        _pointerLockPosition = { location.x * ratio, location.y * ratio };
        auto screen_point = NSEvent.mouseLocation;
        auto screen_height = NSScreen.screens.firstObject.frame.size.height;
        _pointerLockScreenPosition = { screen_point.x * ratio, (screen_height - screen_point.y) * ratio };
        CGAssociateMouseAndMouseCursorPosition(false);
        CGDisplayHideCursor(kCGDirectMainDisplay);
        // NB: The engine grants the page its lock only once it hears that the pointer is held; without it, the lock
        //     ends unanswered, and the page's request fails.
        log_windows(@"pointer held: the page gets its lock");
        [_tab didCapturePointer];
    } else {
        CGAssociateMouseAndMouseCursorPosition(true);
        CGDisplayShowCursor(kCGDirectMainDisplay);
    }
}

- (void)viewWillMoveToWindow:(NSWindow*)newWindow
{
    [super viewWillMoveToWindow:newWindow];
    [NSNotificationCenter.defaultCenter removeObserver:self name:NSWindowDidResignKeyNotification object:nil];
    if (newWindow)
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowDidResignKey:) name:NSWindowDidResignKeyNotification object:newWindow];
}

// A window that loses the keyboard lets go of the pointer at once, and the page hears of it later.
- (void)windowDidResignKey:(NSNotification*)notification
{
    if (!_pointerLocked)
        return;
    log_windows(@"pointer lock let go: the window lost the keyboard");
    [self pointerLockDidChange:NO];
    [_tab exitPointerLock];
}

- (void)mouseDownWithEvent:(NSEvent*)event
{
    [self mouseDownWithEvent:event button:Ladybird::mouse_button_from_ns(event)];
}

- (void)mouseDownWithEvent:(NSEvent*)event button:(Web::UIEvents::MouseButton)button
{
    if (button == Web::UIEvents::MouseButton::None)
        return;
    // NB: While the page is frozen under the screenshot overlay, a drag here chooses the area to save, rather than
    //     reaching the page, as AppKit can give the overlay's mouse to this view.
    if (_tab.showsScreenshotFrame) {
        auto at = [self convertPoint:event.locationInWindow fromView:nil];
        log_windows([NSString stringWithFormat:@"page view mouse down at %.0f,%.0f, frozen 1, button %d", at.x, at.y, static_cast<int>(button)]);
        if (button == Web::UIEvents::MouseButton::Primary) {
            _screenshotDragStart = [self convertPoint:event.locationInWindow fromView:nil];
            _screenshotDragging = YES;
            log_windows([NSString stringWithFormat:@"screenshot drag starts on the page view at %.0f,%.0f", _screenshotDragStart.x, _screenshotDragStart.y]);
        }
        return;
    }
    if (self.onMouseDown)
        self.onMouseDown();
    [self.window makeFirstResponder:self];
    [self updateSystemFocusTellingAgain:YES];
    [self sendMouseEvent:event type:Web::MouseEvent::Type::MouseDown button:button];
}

// The area dragged out so far, in fractions of the view's size, from the top left.
- (NSRect)screenshotUnitRectTo:(NSEvent*)event
{
    auto point = [self convertPoint:event.locationInWindow fromView:nil];
    auto size = self.bounds.size;
    if (size.width <= 0 || size.height <= 0)
        return NSZeroRect;
    auto clamp_x = [&](CGFloat x) { return MIN(MAX(x, 0), size.width); };
    auto clamp_y = [&](CGFloat y) { return MIN(MAX(y, 0), size.height); };
    auto left = MIN(clamp_x(_screenshotDragStart.x), clamp_x(point.x));
    auto right = MAX(clamp_x(_screenshotDragStart.x), clamp_x(point.x));
    auto top = MIN(clamp_y(_screenshotDragStart.y), clamp_y(point.y));
    auto bottom = MAX(clamp_y(_screenshotDragStart.y), clamp_y(point.y));
    return NSMakeRect(left / size.width, top / size.height, (right - left) / size.width, (bottom - top) / size.height);
}

- (void)mouseUpWithEvent:(NSEvent*)event
{
    [self mouseUpWithEvent:event button:Ladybird::mouse_button_from_ns(event)];
}

- (void)mouseUpWithEvent:(NSEvent*)event button:(Web::UIEvents::MouseButton)button
{
    if (_screenshotDragging) {
        _screenshotDragging = NO;
        auto rect = [self screenshotUnitRectTo:event];
        log_windows([NSString stringWithFormat:@"screenshot area on the page view: %.3f,%.3f %.3f×%.3f of the page", rect.origin.x, rect.origin.y, rect.size.width, rect.size.height]);
        if (_tab.onScreenshotSelection)
            _tab.onScreenshotSelection(rect, YES);
        return;
    }
    if (_tab.showsScreenshotFrame)
        return;
    if (button == Web::UIEvents::MouseButton::None)
        return;
    [self sendMouseEvent:event type:Web::MouseEvent::Type::MouseUp button:button];
}

- (void)mouseDown:(NSEvent*)event { [self mouseDownWithEvent:event]; }
- (void)rightMouseDown:(NSEvent*)event { [self mouseDownWithEvent:event]; }
- (void)otherMouseDown:(NSEvent*)event { [self mouseDownWithEvent:event]; }
- (void)mouseUp:(NSEvent*)event { [self mouseUpWithEvent:event]; }
- (void)rightMouseUp:(NSEvent*)event { [self mouseUpWithEvent:event]; }
- (void)otherMouseUp:(NSEvent*)event { [self mouseUpWithEvent:event]; }

- (void)mouseMoved:(NSEvent*)event
{
    if (_screenshotDragging) {
        if (_tab.onScreenshotSelection)
            _tab.onScreenshotSelection([self screenshotUnitRectTo:event], NO);
        return;
    }
    if (_tab.showsScreenshotFrame)
        return;
    [self sendMouseEvent:event type:Web::MouseEvent::Type::MouseMove button:Web::UIEvents::MouseButton::None];
}

- (void)mouseDragged:(NSEvent*)event { [self mouseMoved:event]; }
- (void)rightMouseDragged:(NSEvent*)event { [self mouseMoved:event]; }
- (void)otherMouseDragged:(NSEvent*)event { [self mouseMoved:event]; }

- (void)mouseEntered:(NSEvent*)event
{
    [self mouseMoved:event];
}

- (void)mouseExited:(NSEvent*)event
{
    if (auto* view = _tab.engineView)
        view->enqueue_mouse_event(Ladybird::mouse_leave_event());
    [self showCursor];
}

- (void)scrollWheel:(NSEvent*)event
{
    auto* view = _tab.engineView;
    if (!view) {
        [super scrollWheel:event];
        return;
    }
    // A step of the fingers on a touchpad, rather than of the momentum after they lift, may become a swipe.
    auto is_finger_step = event.phase != NSEventPhaseNone && event.momentumPhase == NSEventPhaseNone;
    if (event.phase == NSEventPhaseBegan || event.phase == NSEventPhaseMayBegin)
        ++_scrollGesture;
    if (is_finger_step)
        _latestFingerScrollEvent = event;
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"LadybirdLogScroll"])
        fprintf(stderr, "Scroll: page view %p takes dx %.1f dy %.1f phase %lu momentum %lu, event %p\n", (__bridge void*)self, event.scrollingDeltaX, event.scrollingDeltaY, static_cast<unsigned long>(event.phase), static_cast<unsigned long>(event.momentumPhase), (__bridge void*)event);
    if (auto wheel_event = Ladybird::wheel_event_from_ns(event, self); wheel_event.has_value()) {
        if (is_finger_step && AK::abs(event.scrollingDeltaX) > AK::abs(event.scrollingDeltaY))
            wheel_event->browser_data = make<ScrollGestureData>(_scrollGesture);
        view->enqueue_mouse_event(wheel_event.release_value());
    }
}

// A pinch on the touchpad zooms the page's visual viewport, as in the Qt frontend.
- (void)magnifyWithEvent:(NSEvent*)event
{
    auto* view = _tab.engineView;
    if (!view) {
        [super magnifyWithEvent:event];
        return;
    }
    if (event.phase == NSEventPhaseEnded || event.phase == NSEventPhaseCancelled)
        return;
    view->enqueue_pinch_event(Ladybird::pinch_event_from_ns(event, self));
}

#pragma mark - Swiping between pages

// Ported from the Qt frontend's WebContentViewMac.mm: a sideways scroll the page had no use for goes back or forward,
// if the indicator at the edge is all the way in when the fingers lift.
- (void)trackSwipeOfGesture:(u64)gesture wheelEvent:(Web::MouseEvent const&)wheel_event
{
    auto* scroll_event = gesture == _scrollGesture ? _latestFingerScrollEvent : nil;
    if (!scroll_event || !NSEvent.isSwipeTrackingFromScrollEventsEnabled || !_tab)
        return;
    // The step the page answered for says which way the swipe goes, as the fingers may have turned around since.
    BOOL swipes_back = wheel_event.wheel_delta_x < 0;
    if (swipes_back ? !_tab.canGoBack : !_tab.canGoForward)
        return;
    _latestFingerScrollEvent = nil;

    // AppKit keeps the rest of the gesture's scroll events to itself, so nothing else ends the gesture for the page.
    if (auto* view = _tab.engineView) {
        auto gesture_end = wheel_event.clone_without_browser_data();
        gesture_end.wheel_delta_x = 0;
        gesture_end.wheel_delta_y = 0;
        gesture_end.wheel_tick_120ths_x = 0;
        gesture_end.wheel_tick_120ths_y = 0;
        gesture_end.scroll_gesture_phase = Web::ScrollGesturePhase::Ended;
        view->enqueue_mouse_event(move(gesture_end));
    }

    static constexpr CGFloat gesture_amount_to_navigate = 0.3;
    __weak LBPageView* weak_self = self;
    __block BOOL fingers_lifted = NO;
    __block CGFloat progress = 0;
    __block CGFloat last_gesture_amount = 0;
    [scroll_event trackSwipeEventWithOptions:NSEventSwipeTrackingLockDirection | NSEventSwipeTrackingClampGestureAmount
                    dampenAmountThresholdMin:swipes_back ? 0 : -1
                                         max:swipes_back ? 1 : 0
                                usingHandler:^(CGFloat gesture_amount, NSEventPhase phase, BOOL is_complete, BOOL*) {
                                    LBPageView* strong_self = weak_self;
                                    if (!strong_self || fingers_lifted)
                                        return;
                                    auto moved = AK::abs(gesture_amount) - last_gesture_amount;
                                    last_gesture_amount = AK::abs(gesture_amount);
                                    progress = clamp(progress + moved / gesture_amount_to_navigate, 0.0, 1.0);
                                    if (phase != NSEventPhaseEnded && phase != NSEventPhaseCancelled && !is_complete) {
                                        [strong_self showSwipeIndicatorGoingBack:swipes_back progress:progress];
                                        return;
                                    }
                                    fingers_lifted = YES;
                                    [strong_self hideSwipeIndicator];
                                    if (progress == 1) {
                                        if (swipes_back)
                                            [strong_self->_tab goBack];
                                        else
                                            [strong_self->_tab goForward];
                                    }
                                }];
}

- (void)showSwipeIndicatorGoingBack:(BOOL)goingBack progress:(CGFloat)progress
{
    if (!_swipeIndicator) {
        _swipeIndicator = [CAShapeLayer layer];
        _swipeIndicator.bounds = CGRectMake(0, 0, swipe_indicator_diameter, swipe_indicator_diameter);
        auto* circle = CGPathCreateWithEllipseInRect(_swipeIndicator.bounds, nullptr);
        _swipeIndicator.path = circle;
        CGPathRelease(circle);
        _swipeIndicator.zPosition = 100;
        auto* chevron = [CAShapeLayer layer];
        chevron.frame = _swipeIndicator.bounds;
        chevron.fillColor = nil;
        chevron.lineWidth = 2.5;
        chevron.lineCap = kCALineCapRound;
        chevron.lineJoin = kCALineJoinRound;
        [_swipeIndicator addSublayer:chevron];
        _swipeIndicator.actions = @{ @"position" : NSNull.null, @"fillColor" : NSNull.null };
        chevron.actions = @{ @"strokeColor" : NSNull.null, @"path" : NSNull.null };
        [self.layer addSublayer:_swipeIndicator];
    }
    auto* chevron = static_cast<CAShapeLayer*>(_swipeIndicator.sublayers.firstObject);
    auto* path = CGPathCreateMutable();
    auto center = swipe_indicator_diameter / 2;
    auto direction = goingBack ? 1.0 : -1.0;
    CGPathMoveToPoint(path, nullptr, center + 3 * direction, center - 7);
    CGPathAddLineToPoint(path, nullptr, center - 4 * direction, center);
    CGPathAddLineToPoint(path, nullptr, center + 3 * direction, center + 7);
    chevron.path = path;
    CGPathRelease(path);

    // An indicator that navigates if the fingers lift shows its colors inverted.
    auto activated = progress == 1;
    _swipeIndicator.fillColor = (activated ? NSColor.labelColor : NSColor.windowBackgroundColor).CGColor;
    chevron.strokeColor = (activated ? NSColor.windowBackgroundColor : NSColor.labelColor).CGColor;
    if (NSWorkspace.sharedWorkspace.accessibilityDisplayShouldReduceMotion)
        progress = 1;
    auto distance_from_edge = swipe_indicator_diameter / 2 + swipe_indicator_travel * progress;
    _swipeIndicator.position = CGPointMake(goingBack ? distance_from_edge : self.bounds.size.width - distance_from_edge, self.bounds.size.height / 2);
    _swipeIndicator.opacity = static_cast<float>(0.4 + 0.6 * progress);
    _swipeIndicator.hidden = NO;
}

- (void)hideSwipeIndicator
{
    _swipeIndicator.hidden = YES;
}

#pragma mark - The cursor and tooltip

- (void)cursorUpdate:(NSEvent*)event
{
    [self applyCursor];
}

- (void)updateCursor
{
    auto* view = _tab.engineView;
    auto* cursor = view ? Ladybird::ns_cursor_from_cursor(view->cursor()) : NSCursor.arrowCursor;
    _cursor = cursor;
    [self applyCursor];
}

// The trackpad's Look Up tap, and ⌃⌘D, which AppKit sends here rather than as a key. The word is the one under the
// pointer, as in the Qt frontend.
- (void)quickLookWithEvent:(NSEvent*)event
{
    if (![self lookUpWordAtWindowLocation:self.window.mouseLocationOutsideOfEventStream])
        [super quickLookWithEvent:event];
}

// A force click looks up the word under it, when the system's "Force Click and haptic feedback" is set to look up.
- (void)pressureChangeWithEvent:(NSEvent*)event
{
    auto stage = event.stage;
    auto should_look_up = _lastPressureStage == 1 && stage == 2
        && [NSUserDefaults.standardUserDefaults integerForKey:@"com.apple.trackpad.forceClick"] == 1;
    _lastPressureStage = stage;
    if (should_look_up)
        [self lookUpWordAtWindowLocation:event.locationInWindow];
}

- (BOOL)lookUpWordAtWindowLocation:(NSPoint)locationInWindow
{
    auto* view = _tab.engineView;
    if (!view)
        return NO;
    auto location = [self convertPoint:locationInWindow fromView:nil];
    if (!NSPointInRect(location, self.bounds))
        return NO;
    auto scale = _devicePixelRatio > 0 ? _devicePixelRatio : 1;
    return view->look_up_selected_text_at({ static_cast<int>(location.x * scale), static_cast<int>(location.y * scale) });
}

- (BOOL)isPointerInside
{
    if (!self.window)
        return NO;
    auto location = [self convertPoint:self.window.mouseLocationOutsideOfEventStream fromView:nil];
    return NSPointInRect(location, self.bounds);
}

// Shows the page's cursor while the pointer is over the page.
- (void)applyCursor
{
    if (![self isPointerInside])
        return;
    if (!_cursor) {
        if (!_cursorHidden) {
            _cursorHidden = YES;
            [NSCursor hide];
        }
        return;
    }
    [self showCursor];
    [_cursor set];
}

- (void)showCursor
{
    if (_cursorHidden) {
        _cursorHidden = NO;
        [NSCursor unhide];
    }
}

- (void)updateTooltip
{
    auto* view = _tab.engineView;
    if (view && view->tooltip().has_value())
        self.toolTip = [NSString stringWithUTF8String:view->tooltip()->characters()];
    else
        self.toolTip = nil;
}

@end
