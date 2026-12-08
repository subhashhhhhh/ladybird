/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/Time.h>
#include <LibCore/ElapsedTimer.h>

#import <QuartzCore/QuartzCore.h>

#import "LBTabInternal.h"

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

@implementation LBPageView {
    CALayer<LBCoreAnimationLayerHost>* _hostLayer;
    NSSize _viewportSize;
    NSSize _windowSize;
    NSPoint _windowPosition;
    double _devicePixelRatio;
    BOOL _visible;

    u64 _resizeToken;
    BOOL _pageLagsBehindResize;
    Optional<Core::ElapsedTimer> _sinceLastResize;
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

// NB: An NSView is not in the accessibility tree unless it says it is an element.
// FIXME: Expose the page's own accessibility tree under this element.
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

#pragma mark - The tab

- (void)setTab:(LBTab*)tab
{
    if (tab == _tab)
        return;
    [self detachFromTab];
    _tab = tab;
    _hasPresentedFrame = NO;
    _viewportSize = NSZeroSize;
    _windowSize = NSZeroSize;
    _windowPosition = NSMakePoint(NAN, NAN);
    _devicePixelRatio = 0;

    auto* view = tab.engineView;
    if (!view) {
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
    view->request_remote_layer();
    view->update_screen_rects();
    [self updateHostLayer];
    [self updateGeometry];
    [self updateVisibility];
    [self notifyFrameChange];
}

- (void)detachFromTab
{
    if (auto* view = _tab.engineView) {
        view->on_remote_layer_change = nullptr;
        view->on_frame_presented = nullptr;
    }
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
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowFrameDidChange:) name:NSWindowDidResizeNotification object:window];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowFrameDidChange:) name:NSWindowDidMoveNotification object:window];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(screenParametersDidChange:) name:NSApplicationDidChangeScreenParametersNotification object:NSApp];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(windowDidChangeScreen:) name:NSWindowDidChangeScreenNotification object:window];
    }
    [self updateGeometry];
    [self updateVisibility];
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

@end
