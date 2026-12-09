/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// FORK: Sign-in forms, for the browser's password manager (LAD-56). The browser hears when the user signs in and when
//       they reach a sign-in field, and fills one in when they choose an account. Only in top-level documents.

#pragma once

#include <AK/String.h>
#include <LibURL/URL.h>
#include <LibWeb/Export.h>
#include <LibWeb/Forward.h>

namespace Web::HTML {

// From the submit event of a form, cancelled or not: pages that sign in with a fetch cancel it.
void form_did_fire_submit_event(HTMLFormElement&);

// When the user reaches a field with the pointer or the keyboard, or starts typing in it.
void user_interacted_with_possible_sign_in_field(HTMLElement&);

// Whether the page's top-level document shows a password field, which after a sign-in means that it failed.
WEB_API bool page_shows_sign_in_form(Page&);

// Fills the sign-in form that the user is in, or else the document's first, if the document is of the origin of
// `url`. Returns whether it did.
WEB_API bool fill_sign_in_form(Page&, URL::URL const& url, String const& username, String const& password);

// An assistive app's change of a text field's value (AXValue), as the user typing it: for a text, email, password,
// search, telephone or URL input, or a textarea, that is neither disabled nor read-only. Returns whether it took it.
WEB_API bool set_text_field_value_from_assistive_technology(DOM::Element&, String const& value);

}
