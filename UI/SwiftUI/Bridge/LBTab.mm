/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/OwnPtr.h>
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

@interface LBTab ()
- (nullable instancetype)initForNewView;
- (nullable instancetype)initWithView:(OwnPtr<Ladybird::SwiftUIView>)view;
@end

static bool websites_prefer_dark()
{
    auto* appearance = NSApplication.sharedApplication.effectiveAppearance;
    return [[appearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] isEqualToString:NSAppearanceNameDarkAqua];
}

@implementation LBTab {
    OwnPtr<Ladybird::SwiftUIView> _view;
}

+ (nullable LBTab*)openTab
{
    return [[LBTab alloc] initForNewView];
}

+ (nullable LBTab*)tabAdoptingViewID:(uint64_t)viewID
{
    auto view = Ladybird::SwiftUIView::adopt(viewID, websites_prefer_dark());
    if (view.is_error()) {
        dbgln("SwiftUI: Could not take on view {}: {}", viewID, view.error());
        return nil;
    }
    return [[LBTab alloc] initWithView:view.release_value()];
}

- (nullable instancetype)initForNewView
{
    auto* screen = [NSScreen mainScreen];
    auto dark = websites_prefer_dark();

    Ladybird::SwiftUIView::DisplayMetadata metadata;
    metadata.device_pixel_ratio = screen ? screen.backingScaleFactor : 2;
    metadata.maximum_frames_per_second = screen ? screen.maximumFramesPerSecond : 60;
    if (screen)
        metadata.display_id = [screen.deviceDescription[@"NSScreenNumber"] unsignedLongLongValue];
    metadata.websites_prefer_dark = dark;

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
    _view->on_open_new_view = [weak_self](u64 new_view_id, Web::HTML::ActivateTab activate_tab) {
        LBTab* strong_self = weak_self;
        auto* opener = LBHub.tabOpener;
        auto* tab = opener ? [LBTab tabAdoptingViewID:new_view_id] : nil;
        if (!tab) {
            if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected())
                hub->async_destroy_view(new_view_id);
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
    // NB: Destroying the view tells the Hub to destroy its page, which stops running.
    _view = nullptr;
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
