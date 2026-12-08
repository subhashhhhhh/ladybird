/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/OwnPtr.h>
#include <AK/RefCounted.h>
#include <LibURL/Parser.h>
#include <LibWebView/StringConversionsMacOS.h>
#include <LibWebView/URL.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/View.h>

#import "LBTabInternal.h"

static NSURL* ns_url(URL::URL const& url)
{
    auto serialized = url.serialize();
    return [NSURL URLWithString:WebView::string_to_ns_string(serialized)];
}

// A bitmap as an NSImage, such as a favicon or a cursor, copying the bitmap's pixels in whatever layout the engine gave them.
NSImage* LBImageFromBitmap(Gfx::Bitmap const& bitmap)
{
    // NB: CoreGraphics declares the byte orders and alpha layouts as different enums, which are OR-ed into one value.
    auto layout = [](u32 byte_order, CGImageAlphaInfo alpha) { return static_cast<CGBitmapInfo>(byte_order) | static_cast<CGBitmapInfo>(alpha); };
    CGBitmapInfo info = 0;
    auto premultiplied = bitmap.alpha_type() == Gfx::AlphaType::Premultiplied;
    switch (bitmap.format()) {
    case Gfx::BitmapFormat::BGRA8888:
        info = layout(kCGBitmapByteOrder32Little, premultiplied ? kCGImageAlphaPremultipliedFirst : kCGImageAlphaFirst);
        break;
    case Gfx::BitmapFormat::BGRx8888:
        info = layout(kCGBitmapByteOrder32Little, kCGImageAlphaNoneSkipFirst);
        break;
    case Gfx::BitmapFormat::RGBA8888:
        info = layout(kCGBitmapByteOrder32Big, premultiplied ? kCGImageAlphaPremultipliedLast : kCGImageAlphaLast);
        break;
    case Gfx::BitmapFormat::RGBx8888:
        info = layout(kCGBitmapByteOrder32Big, kCGImageAlphaNoneSkipLast);
        break;
    case Gfx::BitmapFormat::Invalid:
        return nil;
    }

    auto* data = CFDataCreate(kCFAllocatorDefault, bitmap.scanline_u8(0), bitmap.size_in_bytes());
    auto* provider = CGDataProviderCreateWithCFData(data);
    auto* color_space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto* image = CGImageCreate(bitmap.width(), bitmap.height(), 8, 32, bitmap.pitch(), color_space, info, provider, nullptr, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(color_space);
    CGDataProviderRelease(provider);
    CFRelease(data);
    if (!image)
        return nil;

    auto* ns_image = [[NSImage alloc] initWithCGImage:image size:NSZeroSize];
    CGImageRelease(image);
    return ns_image;
}

// The answer to a page's beforeunload, which a block can share. It is given once; a second answer is dropped.
class RefCountedAnswer : public RefCounted<RefCountedAnswer> {
public:
    explicit RefCountedAnswer(Function<void(bool)> answer)
        : m_answer(move(answer))
    {
    }
    ~RefCountedAnswer()
    {
        // An answer the UI never gave leaves the page, so that the page isn't stuck waiting.
        answer(true);
    }
    void answer(bool leave)
    {
        if (auto answer = move(m_answer))
            answer(leave);
    }

private:
    Function<void(bool)> m_answer;
};

@implementation LBWindowPlacement
@end

static LBWindowPlacement* placement_from_hints(Web::HTML::WebViewHints const& hints)
{
    auto* placement = [[LBWindowPlacement alloc] init];
    if (hints.screen_x.has_value())
        placement.x = @(hints.screen_x->value());
    if (hints.screen_y.has_value())
        placement.y = @(hints.screen_y->value());
    if (hints.width.has_value() && hints.width->value() > 0)
        placement.width = @(hints.width->value());
    if (hints.height.has_value() && hints.height->value() > 0)
        placement.height = @(hints.height->value());
    return placement;
}

@interface LBTab ()
- (nullable instancetype)initForNewViewPrivate:(BOOL)isPrivate;
- (nullable instancetype)initWithView:(OwnPtr<Ladybird::SwiftUIView>)view;
@end

static bool websites_prefer_dark()
{
    auto* appearance = NSApplication.sharedApplication.effectiveAppearance;
    return [[appearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] isEqualToString:NSAppearanceNameDarkAqua];
}

@implementation LBTab {
    OwnPtr<Ladybird::SwiftUIView> _view;
    __weak LBPageView* _pageView;
    int64_t _sessionTabID;
}

- (int64_t)sessionTabID
{
    return _sessionTabID;
}

- (void)setSessionTabID:(int64_t)sessionTabID
{
    _sessionTabID = sessionTabID;
}

- (nullable LBPageView*)pageView
{
    return _pageView;
}

- (void)setPageView:(nullable LBPageView*)pageView
{
    _pageView = pageView;
}

- (BOOL)isPrivate
{
    return _view && _view->is_private();
}

- (BOOL)needsBeforeUnloadCheck
{
    return _view && _view->needs_beforeunload_check();
}

- (void)requestClosePreflight:(void (^)(BOOL mayClose))completion
{
    if (!_view) {
        completion(YES);
        return;
    }
    _view->request_close_preflight([completion](bool may_close) {
        completion(may_close);
    });
}

+ (nullable LBTab*)openTab
{
    return [[LBTab alloc] initForNewViewPrivate:NO];
}

+ (nullable LBTab*)openPrivateTab:(BOOL)isPrivate
{
    return [[LBTab alloc] initForNewViewPrivate:isPrivate];
}

+ (nullable LBTab*)tabAdoptingViewID:(uint64_t)viewID isPrivate:(BOOL)isPrivate
{
    auto view = Ladybird::SwiftUIView::adopt(viewID, websites_prefer_dark(), isPrivate);
    if (view.is_error()) {
        dbgln("SwiftUI: Could not take on view {}: {}", viewID, view.error());
        return nil;
    }
    return [[LBTab alloc] initWithView:view.release_value()];
}

- (nullable instancetype)initForNewViewPrivate:(BOOL)isPrivate
{
    auto* screen = [NSScreen mainScreen];
    auto dark = websites_prefer_dark();

    Ladybird::SwiftUIView::DisplayMetadata metadata;
    metadata.device_pixel_ratio = screen ? screen.backingScaleFactor : 2;
    metadata.maximum_frames_per_second = screen ? screen.maximumFramesPerSecond : 60;
    if (screen)
        metadata.display_id = [screen.deviceDescription[@"NSScreenNumber"] unsignedLongLongValue];
    metadata.websites_prefer_dark = dark;
    metadata.is_private = isPrivate;

    auto view = Ladybird::SwiftUIView::create(metadata);
    if (view.is_error()) {
        dbgln("SwiftUI: Could not open a tab: {}", view.error());
        return nil;
    }
    return [self initWithView:view.release_value()];
}

- (nullable instancetype)initWithView:(OwnPtr<Ladybird::SwiftUIView>)view
{
    if (!(self = [super init]))
        return nil;
    _view = move(view);
    // NB: A tab is hidden until a page view shows it.
    _view->set_visible(false);
    _view->set_current_tab_of_window(false);

    __weak LBTab* weak_self = self;
    _view->on_change = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onChange)
            strong_self.onChange();
    };
    _view->on_activate_tab = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onActivateRequest)
            strong_self.onActivateRequest();
    };
    _view->on_close_request = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onCloseRequest)
            strong_self.onCloseRequest();
    };
    _view->on_session_history_changed = [weak_self](WebView::SessionHistorySnapshot history, URL::URL url) {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self->_sessionTabID != 0)
            LBSessionTabHistoryChanged(strong_self->_sessionTabID, move(history), move(url));
    };
    _view->on_request_before_unload = [weak_self](Function<void(bool)> answer) {
        LBTab* strong_self = weak_self;
        if (!strong_self || !strong_self.onBeforeUnloadRequest) {
            answer(true);
            return;
        }
        // NB: The block can be copied, but a Function can't, so it is shared.
        auto shared_answer = make_ref_counted<RefCountedAnswer>(move(answer));
        strong_self.onBeforeUnloadRequest(^(BOOL leave) {
            shared_answer->answer(leave);
        });
    };
    _view->on_open_new_view = [weak_self](u64 new_view_id, Web::HTML::ActivateTab activate_tab, Web::HTML::WebViewHints const& hints) {
        LBTab* strong_self = weak_self;
        auto* opener = LBHub.tabOpener;
        // NB: What a private page opens is private too.
        auto is_private = strong_self && strong_self.isPrivate;
        auto* tab = opener ? [LBTab tabAdoptingViewID:new_view_id isPrivate:is_private] : nil;
        if (!tab) {
            if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected())
                hub->async_destroy_view(new_view_id);
            return;
        }
        if (hints.popup) {
            // NB: The popup's page lays out at the size it asked for before its first script runs, not at 0×0 until its
            //     window shows.
            auto* opener_view = strong_self.engineView;
            auto device_pixel_ratio = opener_view ? opener_view->device_pixel_ratio() : (NSScreen.mainScreen.backingScaleFactor ?: 2);
            if (hints.width.has_value() && hints.width->value() > 0 && hints.height.has_value() && hints.height->value() > 0) {
                Gfx::IntSize size { static_cast<int>(hints.width->value() * device_pixel_ratio), static_cast<int>(hints.height->value() * device_pixel_ratio) };
                tab.engineView->set_viewport(size, device_pixel_ratio);
            } else if (strong_self) {
                [tab matchViewportOfTab:strong_self];
            }
            [opener openWindowWithTabs:@[ tab ] isPrivate:is_private placement:placement_from_hints(hints)];
            return;
        }
        if (strong_self)
            [tab matchViewportOfTab:strong_self];
        [opener openTab:tab activate:activate_tab == Web::HTML::ActivateTab::Yes sourceViewID:strong_self ? strong_self.viewID : 0];
    };
    return self;
}

- (void)matchViewportOfTab:(LBTab*)tab
{
    auto* other = tab.engineView;
    if (!_view || !other || other->viewport_size().is_empty())
        return;
    _view->set_viewport(other->viewport_size(), other->device_pixel_ratio());
}

- (void)loadURL:(NSURL*)url
{
    if (!_view)
        return;
    auto parsed = URL::Parser::basic_parse(WebView::ns_string_to_string(url.absoluteString));
    if (parsed.has_value())
        _view->load(*parsed);
}

- (BOOL)loadUserInput:(NSString*)input
{
    if (!_view)
        return NO;
    // Text that isn't a URL searches with the user's search engine, if they chose one.
    Optional<WebView::SearchEngine> search_engine;
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected(); hub && hub->settings())
        search_engine = hub->settings()->search_engine_settings().engine;
    auto url = WebView::sanitize_url(WebView::ns_string_to_string(input), search_engine, WebView::AppendTLD::No);
    if (!url.has_value())
        return NO;
    _view->load(*url);
    return YES;
}

- (void)goBack
{
    if (_view)
        _view->go_back();
}

- (void)goForward
{
    if (_view)
        _view->go_forward();
}

- (void)reload
{
    if (_view)
        _view->reload();
}

- (void)stopLoading
{
    if (_view)
        _view->stop_loading();
}

- (void)zoomIn
{
    if (_view)
        _view->zoom_in();
}

- (void)zoomOut
{
    if (_view)
        _view->zoom_out();
}

- (void)resetZoom
{
    if (_view)
        _view->reset_zoom();
}

- (nullable Ladybird::SwiftUIView*)engineView
{
    return _view.ptr();
}

- (void)close
{
    // NB: The Hub destroys the page now, so it stops running.
    Ladybird::SwiftUIView::close(move(_view));
}

- (BOOL)isClosed
{
    return !_view;
}

- (uint64_t)viewID
{
    return _view ? _view->view_id() : 0;
}

- (NSString*)title
{
    if (!_view)
        return @"";
    return WebView::utf16_string_to_ns_string(_view->state().title);
}

- (nullable NSURL*)url
{
    if (!_view)
        return nil;
    auto const& url = _view->state().url;
    // NB: A view that has shown nothing yet has an empty URL.
    if (url.scheme().is_empty())
        return nil;
    return ns_url(url);
}

- (nullable NSString*)siteForDisplay
{
    if (!_view)
        return nil;
    auto const& url = _view->state().url;
    if (url.scheme().is_empty())
        return nil;
    if (url.scheme().is_one_of("http"sv, "https"sv))
        return WebView::string_to_ns_string(WebView::authority_for_display(url));
    return WebView::string_to_ns_string(url.serialize());
}

- (BOOL)isLoading
{
    return _view && _view->state().is_loading;
}

- (BOOL)canGoBack
{
    return _view && _view->state().can_navigate_back;
}

- (BOOL)canGoForward
{
    return _view && _view->state().can_navigate_forward;
}

- (double)zoomLevel
{
    return _view ? _view->state().zoom_level : 1;
}

- (nullable NSImage*)favicon
{
    if (!_view)
        return nil;
    auto favicon = _view->favicon();
    if (!favicon)
        return nil;
    return LBImageFromBitmap(*favicon);
}

@end
