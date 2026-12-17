/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <LibWebView/ContextMenuRequest.h>

#import <AppKit/AppKit.h>

NS_ASSUME_NONNULL_BEGIN

namespace Ladybird {

// The menu for a right click in a page: its items for the page, a link, an image, media, or the text selected or being
// edited, as the Qt frontend's (UI/Qt/ContextMenus.cpp). Each item acts on the view with this ID, if it is still open.
// A link's menu also lists the Spaces it can open in, as [ID, name] pairs, if there are any (LAD-27).
NSMenu* create_page_context_menu(u64 view_id, WebView::ContextMenuRequest const&, bool is_private,
    NSArray<NSArray<NSString*>*>* _Nullable spaces = nil, void (^_Nullable open_in_space)(NSString*, NSURL*) = nil);

// "Open Link in Container ▸" for a link's menu (LAD-27): the user's containers, as [ID, name] or [ID, name, NSImage],
// and what opens the link in one. Nothing is added to a menu that isn't a link's, or when there are no containers.
void add_open_in_container_items(NSMenu*, WebView::ContextMenuRequest const&, NSArray<NSArray*>* _Nullable containers,
    void (^_Nullable open_in_container)(NSString*, NSURL*));

}

NS_ASSUME_NONNULL_END
