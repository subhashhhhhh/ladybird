/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// The floating window that shows a page's Picture-in-Picture video (LAD-39), as the Qt frontend's
// PictureInPictureWindow: above other windows and on every Space, at the screen's bottom right, keeping the video's
// aspect ratio. Its view is one the Hub made, which the compositor draws the controls over.

#include <AK/HashMap.h>
#include <LibWebView/PictureInPictureWindow.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/View.h>

#import "LBTabInternal.h"

static constexpr CGFloat screen_edge_margin = 16;

@interface LBPictureInPicturePanel : NSPanel
@end

@implementation LBPictureInPicturePanel {
    NSPoint _pressLocation;
    BOOL _isPressed;
    BOOL _wasClicked;
}

// NB: The window opens without the keyboard, which stays in the browser window; it takes it once the user clicks it.
- (BOOL)canBecomeKeyWindow
{
    return _wasClicked;
}

// NB: A press that moves drags the window, and one that doesn't goes to the page, as to its controls.
- (void)sendEvent:(NSEvent*)event
{
    switch (event.type) {
    case NSEventTypeLeftMouseDown:
        _wasClicked = YES;
        _isPressed = YES;
        _pressLocation = event.locationInWindow;
        break;
    case NSEventTypeLeftMouseDragged:
        if (_isPressed && hypot(event.locationInWindow.x - _pressLocation.x, event.locationInWindow.y - _pressLocation.y) >= 4) {
            _isPressed = NO;
            [self performWindowDragWithEvent:event];
            return;
        }
        break;
    case NSEventTypeLeftMouseUp:
        _isPressed = NO;
        break;
    default:
        break;
    }
    [super sendEvent:event];
}

@end

@interface LBPictureInPictureWindow : NSObject <NSWindowDelegate>
@property (readonly) LBTab* tab;
@property (readonly) LBPictureInPicturePanel* panel;
@end

@implementation LBPictureInPictureWindow {
    u64 _viewID;
    u64 _ownerViewID;
    BOOL _closing;
}

static Gfx::IntSize screen_size_of(NSScreen* screen)
{
    auto frame = (screen ?: NSScreen.mainScreen).visibleFrame;
    return { static_cast<int>(frame.size.width), static_cast<int>(frame.size.height) };
}

- (instancetype)initWithTab:(LBTab*)tab viewID:(u64)viewID ownerViewID:(u64)ownerViewID videoSize:(Gfx::IntSize)videoSize screen:(NSScreen*)screen
{
    if (!(self = [super init]))
        return nil;
    _tab = tab;
    _viewID = viewID;
    _ownerViewID = ownerViewID;

    screen = screen ?: NSScreen.mainScreen;
    auto size = WebView::PictureInPictureWindow::initial_size(videoSize, screen_size_of(screen));
    auto visible = screen.visibleFrame;
    NSRect frame = NSMakeRect(NSMaxX(visible) - size.width() - screen_edge_margin, NSMinY(visible) + screen_edge_margin, size.width(), size.height());

    _panel = [[LBPictureInPicturePanel alloc] initWithContentRect:frame
                                                        styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskResizable | NSWindowStyleMaskNonactivatingPanel
                                                          backing:NSBackingStoreBuffered
                                                            defer:NO];
    _panel.title = @"Picture-in-Picture";
    _panel.level = NSFloatingWindowLevel;
    _panel.collectionBehavior = NSWindowCollectionBehaviorCanJoinAllSpaces | NSWindowCollectionBehaviorFullScreenAuxiliary;
    _panel.hidesOnDeactivate = NO;
    _panel.releasedWhenClosed = NO;
    _panel.opaque = NO;
    _panel.backgroundColor = NSColor.clearColor;
    _panel.hasShadow = YES;
    _panel.delegate = self;

    auto* page_view = [[LBPageView alloc] initWithFrame:NSMakeRect(0, 0, size.width(), size.height())];
    page_view.cornerRadius = 12;
    page_view.autoresizingMask = NSViewWidthSizable | NSViewHeightSizable;
    _panel.contentView = page_view;
    page_view.tab = tab;

    [self setVideoSize:videoSize];
    [_panel orderFrontRegardless];

    if (auto* view = tab.engineView) {
        view->set_scales_frames_to_fit(true);
        view->enable_picture_in_picture_controls();
        __weak LBPictureInPictureWindow* weak_self = self;
        view->on_picture_in_picture_control_activated = [weak_self](Compositing::PictureInPictureControl control) {
            switch (control) {
            case Compositing::PictureInPictureControl::BackToTab:
                [weak_self goBackToTab];
                break;
            case Compositing::PictureInPictureControl::Close:
                [weak_self userDidClose:NO];
                break;
            }
        };
    }
    return self;
}

- (void)setVideoSize:(Gfx::IntSize)videoSize
{
    auto screen_size = screen_size_of(_panel.screen);
    auto ratio = WebView::PictureInPictureWindow::aspect_ratio(videoSize);
    auto minimum = WebView::PictureInPictureWindow::minimum_size(videoSize);
    auto maximum = WebView::PictureInPictureWindow::maximum_size(videoSize, screen_size);
    _panel.contentMinSize = NSMakeSize(minimum.width(), minimum.height());
    _panel.contentMaxSize = NSMakeSize(maximum.width(), maximum.height());
    if (ratio.width() > 0 && ratio.height() > 0)
        _panel.contentAspectRatio = NSMakeSize(ratio.width(), ratio.height());

    // The window keeps its width as the video changes shape, and the corner nearest the screen's.
    auto current = _panel.frame;
    auto size = WebView::PictureInPictureWindow::size_for_video_size({ static_cast<int>(current.size.width), static_cast<int>(current.size.height) }, videoSize, screen_size);
    if (size.width() == static_cast<int>(current.size.width) && size.height() == static_cast<int>(current.size.height))
        return;
    auto visible = _panel.screen.visibleFrame;
    NSRect frame = NSMakeRect(current.origin.x, NSMaxY(current) - size.height(), size.width(), size.height());
    if (NSMidX(current) > NSMidX(visible))
        frame.origin.x = NSMaxX(current) - size.width();
    if (NSMidY(current) < NSMidY(visible))
        frame.origin.y = current.origin.y;
    [_panel setFrame:frame display:YES];
}

- (void)windowDidResize:(NSNotification*)notification
{
    auto size = _panel.frame.size;
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected())
        hub->async_pip_did_resize(_viewID, { static_cast<int>(size.width), static_cast<int>(size.height) });
}

// The owner's window comes to the front, showing the video's tab, where the video goes on playing.
- (void)goBackToTab
{
    if (auto* owner = Ladybird::SwiftUIView::find(_ownerViewID); owner && owner->on_activate_tab)
        owner->on_activate_tab();
    [NSApp activateIgnoringOtherApps:YES];
    [self userDidClose:YES];
}

- (void)userDidClose:(BOOL)videoKeepsPlaying
{
    if (_closing)
        return;
    _closing = YES;
    [_panel orderOut:nil];
    // NB: The Hub closes the window once it hears of it (pip_close), which lets the view go.
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected())
        hub->async_pip_did_close(_viewID, videoKeepsPlaying);
}

- (void)hide
{
    [_panel orderOut:nil];
}

- (void)close
{
    _closing = YES;
    if (auto* view = _tab.engineView)
        view->on_picture_in_picture_control_activated = nullptr;
    auto* page_view = static_cast<LBPageView*>(_panel.contentView);
    page_view.tab = nil;
    _panel.delegate = nil;
    [_panel close];
    [_tab close];
}

@end

namespace Ladybird {

static NSMutableDictionary<NSNumber*, LBPictureInPictureWindow*>* picture_in_picture_windows()
{
    static NSMutableDictionary* windows = [NSMutableDictionary dictionary];
    return windows;
}

bool open_picture_in_picture_window(u64 view_id, u64 owner_view_id, Gfx::IntSize video_size)
{
    auto* owner = SwiftUIView::find(owner_view_id);
    if (!owner)
        return false;
    auto* tab = [LBTab tabAdoptingViewID:view_id isPrivate:owner->is_private()];
    if (!tab)
        return false;
    // NB: The window opens on the screen of the window that shows the video.
    NSScreen* screen = NSApp.keyWindow.screen ?: NSApp.mainWindow.screen;
    auto* window = [[LBPictureInPictureWindow alloc] initWithTab:tab viewID:view_id ownerViewID:owner_view_id videoSize:video_size screen:screen];
    picture_in_picture_windows()[@(view_id)] = window;
    return true;
}

void hide_picture_in_picture_window(u64 view_id)
{
    [picture_in_picture_windows()[@(view_id)] hide];
}

void set_picture_in_picture_video_size(u64 view_id, Gfx::IntSize video_size)
{
    [picture_in_picture_windows()[@(view_id)] setVideoSize:video_size];
}

bool close_picture_in_picture_window(u64 view_id)
{
    auto* window = picture_in_picture_windows()[@(view_id)];
    if (!window)
        return false;
    [picture_in_picture_windows() removeObjectForKey:@(view_id)];
    [window close];
    return true;
}

}
