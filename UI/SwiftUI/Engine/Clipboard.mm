/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <LibWebCommon/Clipboard/SystemClipboard.h>
#include <LibWebView/StringConversionsMacOS.h>
#include <LibWebView/Utilities.h>
#include <UI/SwiftUI/Engine/HubConnection.h>

#import <AppKit/AppKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

// The pages' end of the system clipboard: what a page copies goes to the general pasteboard, and a paste reads it.
// macOS has no selection clipboard, so the Hub is told not to ask for one (Hub::UIInfo), and reads of it come back empty.

namespace Ladybird {

static Optional<String> mime_type_for_pasteboard_type(NSPasteboardType type)
{
    if ([type isEqualToString:NSPasteboardTypeString])
        return "text/plain"_string;
    if ([type isEqualToString:NSPasteboardTypeHTML])
        return "text/html"_string;
    if ([type isEqualToString:NSPasteboardTypePNG])
        return "image/png"_string;
    return {};
}

static NSPasteboardType pasteboard_type_for_mime_type(StringView mime_type)
{
    if (mime_type == "text/plain"sv)
        return NSPasteboardTypeString;
    if (mime_type == "text/html"sv)
        return NSPasteboardTypeHTML;
    if (mime_type == "image/png"sv)
        return NSPasteboardTypePNG;
    return nil;
}

static Utf16String pasteboard_text(WebView::Application::ClipboardType type)
{
    if (type != WebView::Application::ClipboardType::Text)
        return {};
    if (auto* text = [NSPasteboard.generalPasteboard stringForType:NSPasteboardTypeString])
        return WebView::ns_string_to_utf16_string(text);
    return {};
}

static Web::Clipboard::SystemClipboardItem pasteboard_item()
{
    Vector<Web::Clipboard::SystemClipboardRepresentation> representations;
    auto* pasteboard = NSPasteboard.generalPasteboard;

    // Files copied in the Finder paste as the files themselves.
    auto* file_urls = [pasteboard readObjectsForClasses:@[ NSURL.class ] options:@{ NSPasteboardURLReadingFileURLsOnlyKey : @YES }];
    for (NSURL* url in file_urls) {
        auto path = ByteString { url.path.UTF8String };
        auto file = WebView::create_selected_file(path);
        if (file.is_error()) {
            warnln("Unable to open clipboard file {}: {}", path, file.error());
            continue;
        }
        UTType* content_type = nil;
        [url getResourceValue:&content_type forKey:NSURLContentTypeKey error:nil];
        if (auto* mime_type = content_type.preferredMIMEType)
            representations.empend(WebView::ns_string_to_string(mime_type), file.release_value());
    }

    if (representations.is_empty()) {
        for (NSPasteboardType type in pasteboard.types) {
            auto mime_type = mime_type_for_pasteboard_type(type);
            if (!mime_type.has_value())
                continue;
            auto* data = [pasteboard dataForType:type];
            representations.empend(mime_type.release_value(), ByteString { static_cast<char const*>(data.bytes), data.length });
        }
    }

    return { move(representations) };
}

void SwiftUIHubConnection::app_set_clipboard_text(String text, WebView::Application::ClipboardType type)
{
    if (type != WebView::Application::ClipboardType::Text)
        return;
    auto* pasteboard = NSPasteboard.generalPasteboard;
    [pasteboard clearContents];
    [pasteboard setString:WebView::string_to_ns_string(text) forType:NSPasteboardTypeString];
}

void SwiftUIHubConnection::app_insert_clipboard_item(Web::Clipboard::SystemClipboardItem item)
{
    auto* pasteboard = NSPasteboard.generalPasteboard;
    [pasteboard clearContents];
    for (auto const& representation : item.system_clipboard_representations) {
        auto type = pasteboard_type_for_mime_type(representation.name);
        if (!type)
            continue;
        if (auto const* data = representation.data.get_pointer<ByteString>())
            [pasteboard setData:WebView::string_to_ns_data(*data) forType:type];
    }
}

void SwiftUIHubConnection::app_read_clipboard_text(u64 request_id, WebView::Application::ClipboardType type)
{
    async_answer_clipboard_text(request_id, pasteboard_text(type));
}

void SwiftUIHubConnection::app_read_clipboard_item(u64 request_id)
{
    async_answer_clipboard_item(request_id, pasteboard_item());
}

}
