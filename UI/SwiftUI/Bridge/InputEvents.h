/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

// Turns AppKit's events into the engine's input events, for LBPageView. Ported from the Qt frontend's WebContentView
// (UI/Qt/WebContentView.cpp, NativeTextEditingBindings.mm, MacWindow.mm) and the AppKit port Ladybird removed in
// 6fede798d6 (UI/AppKit/Interface/Event.mm).

#include <LibGfx/Cursor.h>
#include <LibWebCommon/Page/InputEvent.h>

#import <AppKit/AppKit.h>

namespace Ladybird {

Web::UIEvents::KeyModifier key_modifiers_from_ns(NSEventModifierFlags);

// A key event, carrying the NSEvent as its browser_data, so that one the page does not use can go back to AppKit.
Web::KeyEvent key_event_from_ns(Web::KeyEvent::Type, NSEvent*);
// The NSEvent a key event came from, or nil.
NSEvent* ns_event_of_key_event(Web::KeyEvent const&);

// Positions are in the view's device pixels, from its top-left corner. The view must be flipped.
Web::MouseEvent mouse_event_from_ns(Web::MouseEvent::Type, NSEvent*, NSView*, Web::UIEvents::MouseButton);
Web::MouseEvent mouse_leave_event();
// A step of a trackpad pinch. The first of a pinch does not continue an earlier one.
Web::PinchEvent pinch_event_from_ns(NSEvent*, NSView*);

// A scroll event, or nothing for one that only says momentum is about to follow the fingers' lift. The page hears of
// the lift as the momentum's first step instead, as from the Qt frontend.
Optional<Web::MouseEvent> wheel_event_from_ns(NSEvent*, NSView*);

// The mouse button of a mouse event of AppKit's, or None for a button the engine has no name for.
Web::UIEvents::MouseButton mouse_button_from_ns(NSEvent*);

// The keys the browser keeps for itself, whatever the page would do with them.
bool is_browser_reserved_key_equivalent(NSEvent*);

// The cursor to show, or nil to hide the cursor.
NSCursor* ns_cursor_from_cursor(Gfx::Cursor const&);

}
