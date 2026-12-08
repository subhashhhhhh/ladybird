/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <LibWebView/ContextMenuRequest.h>

#import <AppKit/AppKit.h>

namespace Ladybird {

// The menu for a right click in a page: its items for the page, a link, an image, media, or the text selected or being
// edited, as the Qt frontend's (UI/Qt/ContextMenus.cpp). Each item acts on the view with this ID, if it is still open.
NSMenu* create_page_context_menu(u64 view_id, WebView::ContextMenuRequest const&, bool is_private);

}
