/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <LibURL/Parser.h>
#include <LibWebView/StringConversionsMacOS.h>
#include <LibWebView/URL.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/View.h>

#import "PageContextMenu.h"

// An item's action, which the item keeps.
@interface LBContextMenuAction : NSObject
- (instancetype)initWithBlock:(void (^)(void))block;
- (void)run:(id)sender;
@end

@implementation LBContextMenuAction {
    void (^_block)(void);
}

- (instancetype)initWithBlock:(void (^)(void))block
{
    if (!(self = [super init]))
        return nil;
    _block = [block copy];
    return self;
}

- (void)run:(id)sender
{
    if (_block)
        _block();
}

@end

// A Speed row with a slider, as the Qt frontend's PlaybackSpeedMenuItemMac.mm: 0.25× to 4×, by steps of 0.05× when
// dragged, and of 0.25× with the arrow keys while the row is highlighted.
static constexpr double minimum_playback_speed = 0.25;
static constexpr double maximum_playback_speed = 4.0;
static constexpr double playback_speed_drag_step = 0.05;
static constexpr double playback_speed_key_step = 0.25;

static NSString* format_playback_speed(double speed)
{
    return [NSString stringWithFormat:@"%.2f\u00D7", speed];
}

@interface LBPlaybackSpeedMenuItemView : NSView
- (instancetype)initWithPlaybackSpeed:(double)speed onChange:(void (^)(double))onChange;
@end

@implementation LBPlaybackSpeedMenuItemView {
    NSSlider* _slider;
    NSTextField* _title;
    NSTextField* _speedLabel;
    void (^_onChange)(double);
}

- (instancetype)initWithPlaybackSpeed:(double)speed onChange:(void (^)(double))onChange
{
    if (!(self = [super initWithFrame:NSMakeRect(0, 0, 260, 24)]))
        return nil;
    _onChange = onChange;
    self.autoresizingMask = NSViewWidthSizable;
    _title = [NSTextField labelWithString:@"Speed"];
    _title.font = [NSFont menuFontOfSize:0];
    [self addSubview:_title];
    _slider = [NSSlider sliderWithValue:clamp(speed, minimum_playback_speed, maximum_playback_speed) minValue:minimum_playback_speed maxValue:maximum_playback_speed target:self action:@selector(sliderChanged:)];
    _slider.controlSize = NSControlSizeSmall;
    _slider.continuous = YES;
    [_slider setAccessibilityLabel:@"Speed"];
    [self addSubview:_slider];
    _speedLabel = [NSTextField labelWithString:format_playback_speed(speed)];
    _speedLabel.font = [NSFont monospacedDigitSystemFontOfSize:_title.font.pointSize weight:NSFontWeightRegular];
    _speedLabel.alignment = NSTextAlignmentRight;
    _speedLabel.textColor = NSColor.secondaryLabelColor;
    [self addSubview:_speedLabel];
    return self;
}

- (void)layout
{
    [super layout];
    auto bounds = self.bounds;
    auto center = [&](NSView* view, CGFloat x, CGFloat width) {
        auto height = view.fittingSize.height;
        view.frame = NSMakeRect(x, floor((NSHeight(bounds) - height) / 2), width, height);
    };
    auto title_width = _title.fittingSize.width;
    auto speed_width = ceil([format_playback_speed(minimum_playback_speed) sizeWithAttributes:@{ NSFontAttributeName : _speedLabel.font }].width);
    center(_title, 22.5, title_width);
    center(_speedLabel, NSWidth(bounds) - 14 - speed_width, speed_width);
    auto slider_x = 22.5 + title_width + 8;
    center(_slider, slider_x, NSWidth(bounds) - 14 - speed_width - 8 - slider_x);
}

- (BOOL)acceptsFirstResponder
{
    return YES;
}

- (void)viewWillDraw
{
    [super viewWillDraw];
    // Menu tracking sends the keys it doesn't use to the menu window's first responder.
    if (self.enclosingMenuItem.isHighlighted)
        [self.window makeFirstResponder:self];
}

- (void)keyDown:(NSEvent*)event
{
    if (event.keyCode != 123 && event.keyCode != 124) {
        [super keyDown:event];
        return;
    }
    auto direction = event.keyCode == 124 ? 1 : -1;
    auto steps = _slider.doubleValue / playback_speed_key_step;
    auto target = direction > 0 ? floor(steps + 1e-9) + 1 : ceil(steps - 1e-9) - 1;
    [self setPlaybackSpeed:clamp(target * playback_speed_key_step, minimum_playback_speed, maximum_playback_speed)];
}

- (void)sliderChanged:(NSSlider*)slider
{
    auto speed = round(slider.doubleValue / playback_speed_drag_step) * playback_speed_drag_step;
    // The normal speed is easy to land on.
    if (fabs(speed - 1.0) < 0.08)
        speed = 1.0;
    [self setPlaybackSpeed:speed];
}

- (void)setPlaybackSpeed:(double)speed
{
    _slider.doubleValue = speed;
    _speedLabel.stringValue = format_playback_speed(speed);
    if (_onChange)
        _onChange(speed);
}

@end


namespace Ladybird {

using WebView::ContextMenuKind;
using WebView::ContextMenuMediaAction;
using WebView::ContextMenuRequest;

// NB: A block captures a C++ reference as the reference, not as a copy of what it refers to, so an item's block that
//     used a reference parameter read the request after it was gone, when the item was chosen: "Open Link in New
//     Tab" sent the Hub a URL it couldn't parse, and the Hub dropped the app. Each block here captures copies.
static NSMenuItem* add_item(NSMenu* menu, NSString* title, void (^block)(void), BOOL enabled = YES)
{
    auto* action = [[LBContextMenuAction alloc] initWithBlock:block];
    auto* item = [[NSMenuItem alloc] initWithTitle:title action:enabled ? @selector(run:) : nil keyEquivalent:@""];
    item.target = action;
    // NB: The item keeps its target only weakly.
    item.representedObject = action;
    item.enabled = enabled;
    [menu addItem:item];
    return item;
}

static void add_separator(NSMenu* menu)
{
    if (menu.numberOfItems > 0 && !menu.itemArray.lastObject.isSeparatorItem)
        [menu addItem:[NSMenuItem separatorItem]];
}

static SwiftUIHubConnection* hub()
{
    return SwiftUIHubConnection::the_if_connected();
}

static void copy_text(ByteString const& text)
{
    if (text.is_empty())
        return;
    auto* pasteboard = NSPasteboard.generalPasteboard;
    [pasteboard clearContents];
    [pasteboard setString:[NSString stringWithUTF8String:text.characters()] forType:NSPasteboardTypeString];
}

static void add_copy_url_item(NSMenu* menu, NSString* title, URL::URL const& url)
{
    auto text = WebView::url_text_to_copy(url);
    add_item(menu, title, ^{
        copy_text(text);
    });
}

// A URL from the menu is the page's, a link's or an image's, so it's navigated to from the page, unless the user
// selected it as text.
static void add_open_in_new_tab_item(NSMenu* menu, u64 view_id, NSString* title, URL::URL url, Optional<Web::HTML::PreparedNavigationDescriptor> navigation)
{
    add_item(menu, title, ^{
        auto* connection = hub();
        if (!connection)
            return;
        if (navigation.has_value())
            connection->async_view_open_navigation_in_new_tab(view_id, *navigation, Web::HTML::ActivateTab::No);
        else
            connection->async_view_open_url_in_new_tab(view_id, url, Web::HTML::ActivateTab::No);
    });
}

static void add_open_url_items(NSMenu* menu, u64 view_id, bool is_private, URL::URL url, Optional<Web::HTML::PreparedNavigationDescriptor> navigation)
{
    add_open_in_new_tab_item(menu, view_id, @"Open Link in New Tab", url, navigation);
    if (!is_private) {
        add_item(menu, @"Open Link in New Window", ^{
            auto* connection = hub();
            if (!connection)
                return;
            if (navigation.has_value())
                connection->async_view_open_navigation_in_new_window(view_id, *navigation, WebView::IsPrivate::No);
            else
                connection->async_view_open_url_in_new_window(view_id, url, WebView::IsPrivate::No);
        });
    }
    add_item(menu, @"Open Link in Private Window", ^{
        auto* connection = hub();
        if (!connection)
            return;
        if (!navigation.has_value()) {
            connection->async_view_open_url_in_new_window(view_id, url, WebView::IsPrivate::Yes);
            return;
        }
        // A private window still gets the page as the navigation's initiator, but never the page's URL as its referrer.
        auto private_navigation = *navigation;
        private_navigation.referrer_policy = Web::ReferrerPolicy::ReferrerPolicy::NoReferrer;
        connection->async_view_open_navigation_in_new_window(view_id, move(private_navigation), WebView::IsPrivate::Yes);
    });
}

static void add_download_item(NSMenu* menu, u64 view_id, NSString* title, URL::URL url, bool prompt_for_path, Optional<String> image_mime_type = {})
{
    add_item(menu, title, ^{
        if (auto* connection = hub())
            connection->async_view_download_url(view_id, url, prompt_for_path, image_mime_type);
    });
}

static void add_link_items(NSMenu* menu, u64 view_id, bool is_private, Web::HTML::PreparedNavigationDescriptor const& navigation)
{
    auto const& url = navigation.url;
    NSString* copy_title = @"Copy Link";
    switch (WebView::url_type(url)) {
    case WebView::URLType::Email:
        copy_title = @"Copy Email Address";
        break;
    case WebView::URLType::Telephone:
        copy_title = @"Copy Phone Number";
        break;
    case WebView::URLType::Other:
        break;
    }
    add_open_url_items(menu, view_id, is_private, url, navigation);
    add_separator(menu);
    add_copy_url_item(menu, copy_title, url);
    add_download_item(menu, view_id, @"Download Linked File", url, false);
    add_download_item(menu, view_id, @"Save Link As…", url, true);
}

// Text can be edited only in a field, and copied only where there is some.
static void add_text_edit_items(NSMenu* menu, u64 view_id, bool is_editable, bool has_selected_text)
{
    if (is_editable) {
        add_item(menu, @"Cut", ^{
            if (auto* view = SwiftUIView::find(view_id))
                view->cut_selection();
        });
    }
    if (is_editable || has_selected_text) {
        add_item(menu, @"Copy", ^{
            if (auto* view = SwiftUIView::find(view_id)) {
                view->request_selected_text([](Optional<ByteString> text) {
                    if (text.has_value())
                        copy_text(*text);
                });
            }
        });
    }
    if (is_editable) {
        add_item(menu, @"Paste", ^{
            if (auto* view = SwiftUIView::find(view_id))
                view->paste(false);
        });
        add_item(menu, @"Paste and Match Style", ^{
            if (auto* view = SwiftUIView::find(view_id))
                view->paste(true);
        });
        add_item(menu, @"Select All", ^{
            if (auto* view = SwiftUIView::find(view_id))
                view->select_all();
        });
    }
}

static void add_search_item(NSMenu* menu, u64 view_id, Optional<String> const& selected_text)
{
    auto* connection = hub();
    if (!connection || !connection->settings() || !selected_text.has_value())
        return;
    auto const& engine = connection->settings()->search_engine_settings().engine;
    if (!engine.has_value())
        return;
    auto url = URL::Parser::basic_parse(engine->format_search_query_for_navigation(*selected_text));
    if (!url.has_value())
        return;
    add_item(menu, WebView::string_to_ns_string(engine->format_search_query_for_display(*selected_text)), ^{
        if (auto* connection = hub())
            connection->async_view_open_url_in_new_tab(view_id, *url, Web::HTML::ActivateTab::Yes);
    });
}

static void add_spelling_items(NSMenu* menu, u64 view_id, ContextMenuRequest const& request)
{
    if (!request.misspelled_word.has_value())
        return;
    for (auto const& guess : request.spelling_guesses) {
        auto replacement = guess;
        add_item(menu, WebView::utf16_string_to_ns_string(guess), ^{
            if (auto* connection = hub())
                connection->async_view_replace_context_menu_misspelling(view_id, replacement);
        });
    }
    if (request.spelling_guesses.is_empty())
        add_item(menu, @"No Guesses Found", nil, NO);
    add_separator(menu);
    auto word = *request.misspelled_word;
    add_item(menu, @"Ignore Spelling", ^{
        if (auto* connection = hub())
            connection->async_view_ignore_misspelling(view_id, word);
    });
    add_item(menu, @"Learn Spelling", ^{
        if (auto* connection = hub())
            connection->async_view_learn_misspelling(view_id, word);
    });
}

static void add_look_up_item(NSMenu* menu, u64 view_id, ContextMenuRequest const& request)
{
    if (!request.dictionary_lookup.has_value())
        return;
    auto lookup = *request.dictionary_lookup;
    auto position = request.dictionary_lookup_position;
    add_item(menu, @"Look Up", ^{
        if (auto* view = SwiftUIView::find(view_id); view && view->on_request_dictionary_lookup)
            view->on_request_dictionary_lookup(lookup, position);
    });
}

static NSMenu* create_page_menu(u64 view_id, ContextMenuRequest const& request)
{
    auto* menu = [[NSMenu alloc] initWithTitle:@"Page"];
    // The page's own items are left out where the menu is about the text.
    auto is_about_page = !request.is_editable && !request.selected_text.has_value();
    auto* view = SwiftUIView::find(view_id);

    add_spelling_items(menu, view_id, request);
    add_separator(menu);
    add_look_up_item(menu, view_id, request);
    if (is_about_page && view) {
        add_item(menu, @"Back", ^{
            if (auto* view = SwiftUIView::find(view_id))
                view->go_back();
        }, view->state().can_navigate_back);
        add_item(menu, @"Forward", ^{
            if (auto* view = SwiftUIView::find(view_id))
                view->go_forward();
        }, view->state().can_navigate_forward);
        add_item(menu, @"Reload", ^{
            if (auto* view = SwiftUIView::find(view_id))
                view->reload();
        });
    }
    add_separator(menu);
    add_text_edit_items(menu, view_id, request.is_editable, request.selected_text.has_value());
    add_separator(menu);
    add_search_item(menu, view_id, request.selected_text);
    add_separator(menu);
    if (is_about_page && view) {
        add_item(menu, @"View Page Source", ^{
            if (auto* view = SwiftUIView::find(view_id))
                view->view_source();
        }, view->state().can_view_source);
        add_separator(menu);
        // NB: As the Qt frontend's. The tab shows the selection (LAD-43).
        add_item(menu, @"Take Screenshot…", ^{
            if (auto* view = SwiftUIView::find(view_id); view && view->on_request_screenshot)
                view->on_request_screenshot();
        });
    }
    return menu;
}

static NSMenu* create_selected_text_link_menu(u64 view_id, bool is_private, ContextMenuRequest const& request, URL::URL const& url)
{
    auto* menu = [[NSMenu alloc] initWithTitle:@"Selected Link"];
    add_look_up_item(menu, view_id, request);
    add_open_url_items(menu, view_id, is_private, url, {});
    add_separator(menu);
    add_text_edit_items(menu, view_id, request.is_editable, true);
    add_separator(menu);
    add_search_item(menu, view_id, request.selected_text);
    return menu;
}

static NSMenu* create_image_menu(u64 view_id, bool is_private, ContextMenuRequest const& request)
{
    auto* menu = [[NSMenu alloc] initWithTitle:@"Image"];
    auto navigation = *request.navigation;
    if (request.link_navigation.has_value()) {
        add_link_items(menu, view_id, is_private, *request.link_navigation);
        add_separator(menu);
    }
    add_open_in_new_tab_item(menu, view_id, @"Open Image in New Tab", navigation.url, navigation);
    add_item(menu, @"Open Image", ^{
        if (auto* view = SwiftUIView::find(view_id))
            view->load(navigation);
    });
    add_separator(menu);
    add_item(menu, @"Copy Image", ^{
        if (auto* connection = hub())
            connection->async_view_copy_context_menu_image(view_id);
    }, request.image_can_be_copied);
    add_copy_url_item(menu, @"Copy Image Address", navigation.url);
    add_download_item(menu, view_id, @"Save Image As…", navigation.url, true, request.image_mime_type);
    return menu;
}

static NSMenu* create_media_menu(u64 view_id, ContextMenuRequest const& request)
{
    auto* menu = [[NSMenu alloc] initWithTitle:@"Media"];
    auto const& media = *request.media;
    auto send = [view_id](ContextMenuMediaAction action) {
        return ^{
            if (auto* connection = hub())
                connection->async_view_do_context_menu_media_action(view_id, action);
        };
    };
    add_item(menu, media.is_playing ? @"Pause" : @"Play", send(ContextMenuMediaAction::TogglePlay));
    add_item(menu, media.is_muted ? @"Unmute" : @"Mute", send(ContextMenuMediaAction::ToggleMute));
    add_item(menu, media.has_user_agent_controls ? @"Hide Controls" : @"Show Controls", send(ContextMenuMediaAction::ToggleControls));
    add_item(menu, @"Loop", send(ContextMenuMediaAction::ToggleLoop)).state = media.is_looping ? NSControlStateValueOn : NSControlStateValueOff;
    if (media.playback_rate.has_value()) {
        // NB: The view covers the title, which names the speed for the menu's log and for assistive apps.
        auto* speed_item = [[NSMenuItem alloc] initWithTitle:[NSString stringWithFormat:@"Speed %@", format_playback_speed(media.playback_rate.value())] action:nil keyEquivalent:@""];
        speed_item.view = [[LBPlaybackSpeedMenuItemView alloc] initWithPlaybackSpeed:media.playback_rate.value()
                                                                            onChange:^(double speed) {
                                                                                if (auto* connection = hub())
                                                                                    connection->async_view_set_context_menu_media_playback_rate(view_id, speed);
                                                                            }];
        [menu addItem:speed_item];
    }
    if (media.is_video) {
        add_separator(menu);
        if (media.is_picture_in_picture)
            add_item(menu, @"Exit Picture in Picture", send(ContextMenuMediaAction::TogglePictureInPicture));
        else if (media.can_enter_picture_in_picture)
            add_item(menu, @"Picture in Picture", send(ContextMenuMediaAction::TogglePictureInPicture));
        add_item(menu, media.is_fullscreen ? @"Exit Full Screen" : @"Full Screen", send(ContextMenuMediaAction::ToggleFullscreen));
    }
    add_separator(menu);
    if (media.media_url.has_value()) {
        auto url = *media.media_url;
        // NB: The page controls the media URL, so it's opened only as a navigation from the page.
        if (request.navigation.has_value()) {
            auto navigation = *request.navigation;
            add_open_in_new_tab_item(menu, view_id, media.is_video ? @"Open Video in New Tab" : @"Open Audio in New Tab", url, navigation);
            add_item(menu, media.is_video ? @"Open Video" : @"Open Audio", ^{
                if (auto* view = SwiftUIView::find(view_id))
                    view->load(navigation);
            });
        }
        add_copy_url_item(menu, media.is_video ? @"Copy Video Address" : @"Copy Audio Address", url);
    }
    return menu;
}

// "Open Link in Space ▸", after the link's other ways to open, for the window's other Spaces (LAD-27).
static void add_open_in_space_items(NSMenu* menu, URL::URL url, NSArray<NSArray<NSString*>*>* spaces, void (^open_in_space)(NSString*, NSURL*))
{
    if (spaces.count == 0 || !open_in_space)
        return;
    auto* ns_url = [NSURL URLWithString:WebView::string_to_ns_string(url.serialize())];
    if (!ns_url)
        return;
    auto* submenu = [[NSMenu alloc] initWithTitle:@"Open Link in Space"];
    for (NSArray<NSString*>* space in spaces) {
        if (space.count != 2)
            continue;
        NSString* space_id = space[0];
        add_item(submenu, space[1], ^{
            open_in_space(space_id, ns_url);
        });
    }
    auto* item = [[NSMenuItem alloc] initWithTitle:@"Open Link in Space" action:nil keyEquivalent:@""];
    item.submenu = submenu;
    NSInteger index = [menu indexOfItemWithTitle:@"Open Link in Private Window"];
    if (index < 0)
        [menu addItem:item];
    else
        [menu insertItem:item atIndex:index + 1];
}

// "Open Link in Container ▸", after the Spaces, or else after the link's other ways to open (LAD-27).
void add_open_in_container_items(NSMenu* menu, ContextMenuRequest const& request, NSArray<NSArray*>* containers, void (^open_in_container)(NSString*, NSURL*))
{
    if (!menu || request.kind != ContextMenuKind::Link || !request.link_navigation.has_value() || containers.count == 0 || !open_in_container)
        return;
    auto* ns_url = [NSURL URLWithString:WebView::string_to_ns_string(request.link_navigation->url.serialize())];
    if (!ns_url)
        return;
    auto* submenu = [[NSMenu alloc] initWithTitle:@"Open Link in Container"];
    for (NSArray* container in containers) {
        if (container.count < 2 || ![container[0] isKindOfClass:NSString.class] || ![container[1] isKindOfClass:NSString.class])
            continue;
        NSString* container_id = container[0];
        add_item(submenu, container[1], ^{
            open_in_container(container_id, ns_url);
        });
        if (container.count > 2 && [container[2] isKindOfClass:NSImage.class])
            submenu.itemArray.lastObject.image = container[2];
    }
    if (submenu.numberOfItems == 0)
        return;
    auto* item = [[NSMenuItem alloc] initWithTitle:@"Open Link in Container" action:nil keyEquivalent:@""];
    item.submenu = submenu;
    NSInteger index = [menu indexOfItemWithTitle:@"Open Link in Space"];
    if (index < 0)
        index = [menu indexOfItemWithTitle:@"Open Link in Private Window"];
    if (index < 0)
        [menu addItem:item];
    else
        [menu insertItem:item atIndex:index + 1];
}

NSMenu* create_page_context_menu(u64 view_id, ContextMenuRequest const& request, bool is_private, NSArray<NSArray<NSString*>*>* spaces, void (^open_in_space)(NSString*, NSURL*))
{
    NSMenu* menu = nil;
    switch (request.kind) {
    case ContextMenuKind::Page:
        if (request.selected_text.has_value()) {
            if (auto url = WebView::url_from_text(*request.selected_text); url.has_value())
                menu = create_selected_text_link_menu(view_id, is_private, request, *url);
        }
        break;
    case ContextMenuKind::Link:
        if (request.link_navigation.has_value()) {
            menu = [[NSMenu alloc] initWithTitle:@"Link"];
            add_link_items(menu, view_id, is_private, *request.link_navigation);
            if (!is_private)
                add_open_in_space_items(menu, request.link_navigation->url, spaces, open_in_space);
        }
        break;
    case ContextMenuKind::Image:
        if (request.navigation.has_value())
            menu = create_image_menu(view_id, is_private, request);
        break;
    case ContextMenuKind::Media:
        if (request.media.has_value())
            menu = create_media_menu(view_id, request);
        break;
    }
    if (!menu)
        menu = create_page_menu(view_id, request);
    while (menu.numberOfItems > 0 && menu.itemArray.lastObject.isSeparatorItem)
        [menu removeItemAtIndex:menu.numberOfItems - 1];
    return menu;
}

}
