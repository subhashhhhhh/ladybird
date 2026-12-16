/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// FORK: LAD-56. Sign-in forms for the browser's password manager; see SignInForms.h.

#include <LibWeb/DOM/Document.h>
#include <LibWeb/DOM/Event.h>
#include <LibWeb/HTML/AttributeNames.h>
#include <LibWeb/HTML/EventNames.h>
#include <LibWeb/HTML/HTMLFormElement.h>
#include <LibWeb/HTML/HTMLInputElement.h>
#include <LibWeb/HTML/HTMLTextAreaElement.h>
#include <LibWeb/HTML/LocalNavigable.h>
#include <LibWeb/HTML/Scripting/Environments.h>
#include <LibWeb/HTML/SignInForms.h>
#include <LibWeb/HTML/Window.h>
#include <LibWeb/HighResolutionTime/TimeOrigin.h>
#include <LibWeb/Page/Page.h>

namespace Web::HTML {

// NB: What getBoundingClientRect() gives, which the engine's own code asks its Rust side for.
static CSSPixelRect bounding_client_rect_of(HTMLInputElement& input)
{
    CSSPixelRect rect;
    DOM::RustFFI::rust_dom_element_bounding_client_rect(&input, &rect);
    return rect;
}

using InputType = HTMLInputElement::TypeAttributeState;

// The fields of one sign-in form: a password, and the user name before it when there is one.
struct SignInFields {
    GC::Ptr<HTMLInputElement> username;
    GC::Ref<HTMLInputElement> password;
};

static GC::Ptr<DOM::Document> top_level_document(Page& page)
{
    if (!page.has_top_level_traversable())
        return {};
    auto* navigable = as_if<LocalNavigable>(*page.top_level_traversable());
    return navigable ? navigable->active_document() : nullptr;
}

// NB: Only the top-level document: a frame's page can be of another site than the one the user sees in the address
//     bar, and the user can't tell which site a field inside it belongs to.
static bool is_top_level(DOM::Document& document)
{
    return document.is_fully_active() && top_level_document(document.page()).ptr() == &document;
}

static bool is_username_candidate(HTMLInputElement const& input)
{
    auto type = input.type_state();
    return type == InputType::Text || type == InputType::Email || type == InputType::Telephone;
}

static bool says_username(HTMLInputElement const& input)
{
    auto autocomplete = input.get_attribute_value(AttributeNames::autocomplete);
    return autocomplete.to_utf8_but_should_be_ported_to_utf16().contains("username"sv);
}

// The text inputs and password inputs whose form is `form`, or, with no form, the document's inputs that have none.
static Vector<GC::Ref<HTMLInputElement>> inputs_of(DOM::Document& document, HTMLFormElement const* form)
{
    Vector<GC::Ref<HTMLInputElement>> inputs;
    document.for_each_in_inclusive_subtree_of_type<HTMLInputElement>([&](HTMLInputElement& input) {
        if (input.form() == form && (input.type_state() == InputType::Password || is_username_candidate(input)))
            inputs.append(input);
        return TraversalDecision::Continue;
    });
    return inputs;
}

// The sign-in fields among `inputs`: the password is the last non-empty one when the form is being submitted (a
// change-password form has the new one last), else the first. The user name is the input marked as one, else the
// nearest text input before the password.
static Optional<SignInFields> sign_in_fields(Vector<GC::Ref<HTMLInputElement>> const& inputs, bool for_submission)
{
    Optional<size_t> password_index;
    for (size_t i = 0; i < inputs.size(); ++i) {
        if (inputs[i]->type_state() != InputType::Password)
            continue;
        if (for_submission) {
            if (!inputs[i]->value().is_empty())
                password_index = i;
        } else if (!password_index.has_value()) {
            password_index = i;
        }
    }
    if (!password_index.has_value())
        return {};

    GC::Ptr<HTMLInputElement> username;
    for (auto const& input : inputs) {
        if (is_username_candidate(*input) && says_username(*input)) {
            username = input;
            break;
        }
    }
    if (!username) {
        for (size_t i = *password_index; i > 0; --i) {
            if (is_username_candidate(*inputs[i - 1])) {
                username = inputs[i - 1];
                break;
            }
        }
    }
    return SignInFields { username, inputs[*password_index] };
}

static bool has_sticky_activation(DOM::Document& document)
{
    auto window = document.window();
    return window && window->has_sticky_activation();
}

void form_did_fire_submit_event(HTMLFormElement& form)
{
    auto& document = form.document();
    if (!is_top_level(document))
        return;
    // NB: A sign-in that the user never touched the page for, such as a script that fills and submits a form on load,
    //     is not theirs to save.
    if (!has_sticky_activation(document))
        return;
    auto fields = sign_in_fields(inputs_of(document, &form), true);
    if (!fields.has_value())
        return;
    auto password = fields->password->value();
    if (password.is_empty())
        return;
    auto username = fields->username ? fields->username->value().to_well_formed_utf8() : String {};
    document.page().client().page_did_submit_sign_in_form(document.url(), username, password.to_well_formed_utf8());
}

void user_interacted_with_possible_sign_in_field(HTMLElement& element)
{
    auto* input = as_if<HTMLInputElement>(element);
    if (!input || (input->type_state() != InputType::Password && !is_username_candidate(*input)))
        return;
    auto& document = input->document();
    if (!is_top_level(document))
        return;
    auto fields = sign_in_fields(inputs_of(document, input->form()), false);
    if (!fields.has_value() || (fields->password.ptr() != input && fields->username.ptr() != input))
        return;
    auto rect = document.page().enclosing_device_rect(bounding_client_rect_of(*input)).to_type<int>();
    document.page().client().page_did_interact_with_sign_in_field(document.url(), rect);
}

bool page_shows_sign_in_form(Page& page)
{
    auto document = top_level_document(page);
    if (!document)
        return false;
    bool shows = false;
    document->for_each_in_inclusive_subtree_of_type<HTMLInputElement>([&](HTMLInputElement& input) {
        // NB: Rendered, with a box: a hidden field, or one that is not displayed, has none.
        if (input.type_state() == InputType::Password && !bounding_client_rect_of(input).is_empty()) {
            shows = true;
            return TraversalDecision::Break;
        }
        return TraversalDecision::Continue;
    });
    return shows;
}

static void set_value_as_typed(HTMLInputElement& input, String const& value)
{
    (void)input.set_value(Utf16String::from_utf8(value));
    auto now = HighResolutionTime::current_high_resolution_time(relevant_settings_object(input));
    auto input_event = DOM::Event::create(EventNames::input, { .bubbles = true, .composed = true }, now);
    input.dispatch_event(input_event);
    auto change_event = DOM::Event::create(EventNames::change, { .bubbles = true }, now);
    input.dispatch_event(change_event);
}

bool set_text_field_value_from_assistive_technology(DOM::Element& element, String const& value)
{
    auto& document = element.document();
    if (!document.is_fully_active())
        return false;
    if (auto* input = as_if<HTMLInputElement>(element)) {
        auto type = input->type_state();
        bool is_text_field = type == InputType::Text || type == InputType::Email || type == InputType::Password
            || type == InputType::Search || type == InputType::Telephone || type == InputType::URL;
        if (!is_text_field || !input->is_mutable())
            return false;
        if (document.focused_area().ptr() != input)
            document.run_focusing_steps(*input, FocusTrigger::Key);
        set_value_as_typed(*input, value);
        return true;
    }
    if (auto* text_area = as_if<HTMLTextAreaElement>(element)) {
        if (!text_area->is_mutable())
            return false;
        if (document.focused_area().ptr() != text_area)
            document.run_focusing_steps(*text_area, FocusTrigger::Key);
        // NB: A textarea's value is set as typed text replacing all of it, as an input method commits it.
        auto navigable = document.navigable();
        if (!navigable)
            return false;
        // NB: The textarea has the focus, so it is what the navigable selects all of.
        navigable->select_all();
        navigable->commit_text_from_input_method(Utf16String::from_utf8(value), 0, 0);
        return true;
    }
    return false;
}

bool fill_sign_in_form(Page& page, URL::URL const& url, String const& username, String const& password)
{
    auto document = top_level_document(page);
    if (!document || !document->is_fully_active())
        return false;
    // NB: The account was chosen for the page the UI saw. If the page has gone to another origin since, it gets
    //     nothing.
    if (!document->origin().is_same_origin(url.origin()))
        return false;

    HTMLFormElement const* form = nullptr;
    if (auto* focused = as_if<HTMLInputElement>(document->focused_area().ptr()))
        form = focused->form();
    auto fields = sign_in_fields(inputs_of(*document, form), false);
    if (!fields.has_value() && form)
        fields = sign_in_fields(inputs_of(*document, nullptr), false);
    if (!fields.has_value()) {
        // NB: With the user in no sign-in form, the form of the document's first password field.
        GC::Ptr<HTMLInputElement> first_password;
        document->for_each_in_inclusive_subtree_of_type<HTMLInputElement>([&](HTMLInputElement& input) {
            if (input.type_state() != InputType::Password)
                return TraversalDecision::Continue;
            first_password = input;
            return TraversalDecision::Break;
        });
        if (first_password)
            fields = sign_in_fields(inputs_of(*document, first_password->form()), false);
    }
    if (!fields.has_value())
        return false;

    if (fields->username && !username.is_empty())
        set_value_as_typed(*fields->username, username);
    set_value_as_typed(fields->password, password);
    return true;
}

}
