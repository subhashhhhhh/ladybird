/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/Base64.h>
#include <AK/JsonArray.h>
#include <AK/JsonObject.h>
#include <AK/NeverDestroyed.h>
#include <LibCore/BrowserVersion.h>
#include <LibCore/System.h>
#include <LibURL/Parser.h>
#include <LibWebCommon/Loader/UserAgent.h>
#include <LibWebView/BuildInformation.h>
#include <LibWebView/HistoryStore.h>
#include <LibWebView/WebUI.h>
#include <UI/SwiftUI/Engine/BrowserData.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/WebUIPages.h>

#import <AppKit/AppKit.h>
#import <UI/SwiftUI/Bridge/LadybirdBridge.h>

namespace Ladybird {

using WebView::FileDownloader;

// MARK: Downloads

SwiftUIDownloads& SwiftUIDownloads::the()
{
    static NeverDestroyed<SwiftUIDownloads> s_the;
    return *s_the;
}

static FileDownloader::Download download_from(Hub::DownloadState const& state)
{
    return {
        .id = state.id,
        .is_private = state.is_private,
        .url = state.url,
        .destination = LexicalPath { state.destination },
        .status = state.status,
        .downloaded_size = state.downloaded_size,
        .total_size = state.total_size,
        .error = state.error,
        .can_resume = state.can_resume,
        .connection_count = state.connection_count,
        .bytes_per_second = state.bytes_per_second,
        .is_waiting_to_retry = state.is_waiting_to_retry,
        .created_time = state.created_time,
    };
}

void SwiftUIDownloads::set_downloads(ReadonlySpan<Hub::DownloadState> downloads)
{
    m_downloads.clear();
    m_segments.clear();
    for (auto const& download : downloads) {
        m_downloads.append(download_from(download));
        m_segments.set(download.id, download.segments);
    }
}

void SwiftUIDownloads::did_add(Hub::DownloadState const& state)
{
    m_downloads.append(download_from(state));
    m_segments.set(state.id, state.segments);
    notify(&m_downloads.last(), {}, state.is_private);
}

void SwiftUIDownloads::did_update(Hub::DownloadState const& state)
{
    for (auto& download : m_downloads) {
        if (download.id != state.id)
            continue;
        download = download_from(state);
        m_segments.set(state.id, state.segments);
        notify(&download, {}, state.is_private);
        return;
    }
}

void SwiftUIDownloads::did_remove(u64 id, WebView::IsPrivate is_private)
{
    m_downloads.remove_first_matching([&](auto const& download) { return download.id == id; });
    m_segments.remove(id);
    notify(nullptr, id, is_private);
}

Vector<SwiftUIDownloads::Download> SwiftUIDownloads::downloads_of_session(WebView::IsPrivate is_private) const
{
    Vector<Download> downloads;
    for (auto const& download : m_downloads) {
        if (download.is_private == is_private)
            downloads.append(download);
    }
    return downloads;
}

Optional<SwiftUIDownloads::Download const&> SwiftUIDownloads::download(u64 id) const
{
    for (auto const& download : m_downloads) {
        if (download.id == id)
            return download;
    }
    return {};
}

void SwiftUIDownloads::cancel_download(u64 id)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_cancel_download(id);
}

void SwiftUIDownloads::pause_download(u64 id)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_pause_download(id);
}

void SwiftUIDownloads::resume_download(u64 id)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_resume_download(id);
}

static NSURL* file_url_for_download(FileDownloader::Download const& download)
{
    auto const& path = download.destination.string();
    auto* string = [[NSString alloc] initWithBytes:path.characters() length:path.length() encoding:NSUTF8StringEncoding];
    return string ? [NSURL fileURLWithPath:string] : nil;
}

void SwiftUIDownloads::open(u64 id)
{
    auto download = this->download(id);
    if (!download.has_value() || download->status != FileDownloader::DownloadStatus::Completed)
        return;
    if (auto* url = file_url_for_download(*download))
        [NSWorkspace.sharedWorkspace openURL:url];
}

// NB: Finder shows the folder with the file selected, where the Qt frontend opens the folder.
void SwiftUIDownloads::show_in_finder(u64 id)
{
    auto download = this->download(id);
    if (!download.has_value() || download->status != FileDownloader::DownloadStatus::Completed)
        return;
    if (auto* url = file_url_for_download(*download))
        [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ url ]];
}

void SwiftUIDownloads::prune_inactive_downloads(WebView::IsPrivate is_private)
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_prune_inactive_downloads(is_private);
}

u64 SwiftUIDownloads::add_observer(Observer observer)
{
    auto id = m_next_observer_id++;
    m_observers.set(id, move(observer));
    return id;
}

void SwiftUIDownloads::remove_observer(u64 id)
{
    m_observers.remove(id);
}

void SwiftUIDownloads::notify(Download const* changed, Optional<u64> removed_id, WebView::IsPrivate is_private)
{
    // NB: An observer can remove itself, as a page that closes does.
    Vector<u64> ids;
    for (auto const& it : m_observers)
        ids.append(it.key);
    for (auto id : ids) {
        if (auto observer = m_observers.get(id); observer.has_value())
            (*observer)(changed, removed_id, is_private);
    }
}

// MARK: Dialogs

static NSString* ns_string(StringView string)
{
    return [[NSString alloc] initWithBytes:string.characters_without_null_termination() length:string.length() encoding:NSUTF8StringEncoding] ?: @"";
}

void ask_user_for_download_path(ByteString const& suggestion, Function<void(Optional<ByteString>)> on_answer)
{
    auto suggested_path = LexicalPath { suggestion };
    auto* panel = [NSSavePanel savePanel];
    panel.title = @"Select save location";
    panel.nameFieldStringValue = ns_string(suggested_path.basename());
    if (suggested_path.is_absolute())
        panel.directoryURL = [NSURL fileURLWithPath:ns_string(suggested_path.dirname())];
    else
        panel.directoryURL = [NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;

    auto callback = make<Function<void(Optional<ByteString>)>>(move(on_answer));
    auto* answer = callback.leak_ptr();
    auto handler = ^(NSModalResponse response) {
        Optional<ByteString> path;
        if (response == NSModalResponseOK && panel.URL.fileSystemRepresentation)
            path = ByteString { panel.URL.fileSystemRepresentation };
        (*answer)(move(path));
        delete answer;
    };
    // NB: A sheet on the window in front, as the request comes from one of its pages.
    if (auto* window = NSApp.keyWindow ?: NSApp.mainWindow)
        [panel beginSheetModalForWindow:window completionHandler:handler];
    else
        [panel beginWithCompletionHandler:handler];
}

void display_download_confirmation(String const& download_name, ByteString const& path)
{
    auto* alert = [[NSAlert alloc] init];
    alert.messageText = [NSString stringWithFormat:@"%@ saved to: %@", ns_string(download_name), ns_string(path)];
    [alert addButtonWithTitle:@"OK"];
    [alert addButtonWithTitle:@"Show in Finder"];
    auto* url = [NSURL fileURLWithPath:ns_string(path)];
    auto handler = ^(NSModalResponse response) {
        if (response == NSAlertSecondButtonReturn)
            [NSWorkspace.sharedWorkspace activateFileViewerSelectingURLs:@[ url ]];
    };
    if (auto* window = NSApp.keyWindow ?: NSApp.mainWindow)
        [alert beginSheetModalForWindow:window completionHandler:handler];
    else
        handler([alert runModal]);
}

// MARK: Pages

void WebUIPage::send_message(String name, JsonValue data) const
{
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_send_web_ui_message(m_web_ui_id, move(name), move(data));
}

bool WebUIPage::consume_user_activation() const
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    return hub && hub->web_ui_consume_user_activation(m_web_ui_id);
}

// MARK: about:history, as the Qt frontend's HistoryPage

class HistoryPage final : public WebUIPage {
public:
    HistoryPage(u64 web_ui_id, WebView::IsPrivate is_private)
        : WebUIPage(web_ui_id)
        , m_is_private(is_private)
    {
    }

    virtual void received_message(String const& name, JsonValue const& data) override
    {
        if (name == "loadHistoryEntries"sv)
            load_history_entries(data);
        else if (name == "removeHistoryEntry"sv)
            remove_history_entry(data);
        else if (name == "forgetHistorySite"sv)
            forget_history_site(data);
    }

private:
    static constexpr size_t DEFAULT_PAGE_SIZE = 50;
    static constexpr size_t MAX_PAGE_SIZE = 100;

    static Optional<String> site_key_for_entry(WebView::HistoryEntry const& entry)
    {
        auto parsed_url = URL::Parser::basic_parse(entry.url);
        if (!parsed_url.has_value() || !parsed_url->host().has_value() || parsed_url->host()->is_empty_host())
            return {};
        if (auto registrable_domain = parsed_url->host()->registrable_domain(); registrable_domain.has_value())
            return registrable_domain.release_value();
        return MUST(String::from_utf8(parsed_url->serialized_host()));
    }

    static JsonObject serialize_entry(WebView::HistoryEntry const& entry)
    {
        String favicon_base64_png;
        if (entry.favicon_png.has_value()) {
            if (auto encoded = encode_base64(entry.favicon_png->bytes()); !encoded.is_error())
                favicon_base64_png = encoded.release_value();
        }
        JsonObject serialized;
        serialized.set("url"sv, entry.url);
        serialized.set("title"sv, entry.title.value_or(String {}));
        serialized.set("faviconBase64Png"sv, move(favicon_base64_png));
        serialized.set("visitCount"sv, entry.visit_count);
        serialized.set("lastVisitedTime"sv, entry.last_visited_time.milliseconds_since_epoch());
        serialized.set("siteKey"sv, site_key_for_entry(entry).value_or(String {}));
        return serialized;
    }

    static Optional<URL::URL> url_from_message(JsonValue const& data)
    {
        if (!data.is_object())
            return {};
        auto url = data.as_object().get_string("url"sv);
        if (!url.has_value())
            return {};
        return URL::Parser::basic_parse(*url);
    }

    void load_history_entries(JsonValue const& data)
    {
        if (!data.is_object())
            return;
        auto const& object = data.as_object();
        auto offset = object.get_integer<size_t>("offset"sv).value_or(0);
        auto limit = min(object.get_integer<size_t>("limit"sv).value_or(DEFAULT_PAGE_SIZE), MAX_PAGE_SIZE);
        auto request_id = object.get_integer<i64>("requestId"sv).value_or(0);
        auto query = object.get_string("query"sv).value_or(String {});

        // NB: A private window keeps no history, so its page shows none of the normal windows' history.
        Vector<WebView::HistoryEntry> entries;
        if (auto* data = BrowserData::the(); data && m_is_private == WebView::IsPrivate::No)
            entries = data->history_store().list_entries(query, offset, limit + 1);
        auto has_more = entries.size() > limit;
        if (has_more)
            entries.resize(limit);

        JsonArray serialized_entries;
        serialized_entries.ensure_capacity(entries.size());
        for (auto const& entry : entries)
            serialized_entries.must_append(serialize_entry(entry));

        JsonObject result;
        result.set("requestId"sv, request_id);
        result.set("query"sv, query);
        result.set("offset"sv, offset);
        result.set("hasMore"sv, has_more);
        result.set("entries"sv, move(serialized_entries));
        send_message("loadHistoryEntries"_string, move(result));
    }

    void remove_history_entry(JsonValue const& data)
    {
        auto url = url_from_message(data);
        auto* browser_data = BrowserData::the();
        if (m_is_private == WebView::IsPrivate::Yes || !url.has_value() || !browser_data)
            return;
        // NB: What was typed to reach a bookmarked page stays, so the omnibox keeps offering it.
        auto remove_engagements = browser_data->bookmark_store().is_bookmarked(*url) ? WebView::RemoveHistoryEntryEngagements::No : WebView::RemoveHistoryEntryEngagements::Yes;
        browser_data->history_store().remove_entry_for_url(*url, remove_engagements);
    }

    void forget_history_site(JsonValue const& data)
    {
        auto url = url_from_message(data);
        auto* browser_data = BrowserData::the();
        if (m_is_private == WebView::IsPrivate::Yes || !url.has_value() || !browser_data)
            return;
        browser_data->history_store().remove_entries_for_same_site(*url);
    }

    WebView::IsPrivate m_is_private;
};

// MARK: about:downloads, as the Qt frontend's DownloadsPage

class DownloadsPage final : public WebUIPage {
public:
    DownloadsPage(u64 web_ui_id, WebView::IsPrivate is_private)
        : WebUIPage(web_ui_id)
        , m_is_private(is_private)
    {
        m_observer_id = SwiftUIDownloads::the().add_observer([this](auto const* changed, Optional<u64> removed_id, WebView::IsPrivate is_private) {
            // The page lists and acts on the downloads of its own browsing session only.
            if (is_private != m_is_private)
                return;
            if (removed_id.has_value())
                send_message("downloadRemoved"_string, JsonValue { *removed_id });
            else if (changed)
                send_message(m_sent_ids.contains_slow(changed->id) ? "downloadUpdated"_string : "downloadAdded"_string, serialize(*changed));
            if (changed)
                note_sent(changed->id);
        });
    }

    virtual ~DownloadsPage() override
    {
        SwiftUIDownloads::the().remove_observer(m_observer_id);
    }

    virtual void received_message(String const& name, JsonValue const& data) override
    {
        auto& downloads = SwiftUIDownloads::the();
        if (name == "loadDownloads"sv) {
            load_downloads();
        } else if (name == "pruneInactiveDownloads"sv) {
            downloads.prune_inactive_downloads(m_is_private);
        } else if (name == "cancelDownload"sv) {
            if (auto download = download_from_message(data); download.has_value() && FileDownloader::status_is_active(download->status))
                downloads.cancel_download(download->id);
        } else if (name == "pauseDownload"sv) {
            if (auto download = download_from_message(data); download.has_value() && download->status == FileDownloader::DownloadStatus::InProgress && download->can_resume)
                downloads.pause_download(download->id);
        } else if (name == "resumeDownload"sv) {
            if (auto download = download_from_message(data); download.has_value() && download->status == FileDownloader::DownloadStatus::Paused)
                downloads.resume_download(download->id);
        } else if (name == "openDownload"sv || name == "showDownloadInFolder"sv) {
            // Opening a download can run it, so only the user's own click in the page opens one or shows it.
            auto download = download_from_message(data);
            if (!download.has_value() || download->status != FileDownloader::DownloadStatus::Completed || !consume_user_activation())
                return;
            if (name == "openDownload"sv)
                downloads.open(download->id);
            else
                downloads.show_in_finder(download->id);
        }
    }

private:
    static StringView status_to_string(FileDownloader::DownloadStatus status)
    {
        switch (status) {
        case FileDownloader::DownloadStatus::InProgress:
            return "in-progress"sv;
        case FileDownloader::DownloadStatus::Paused:
            return "paused"sv;
        case FileDownloader::DownloadStatus::Completed:
            return "completed"sv;
        case FileDownloader::DownloadStatus::Canceled:
            return "canceled"sv;
        case FileDownloader::DownloadStatus::Failed:
            return "failed"sv;
        }
        VERIFY_NOT_REACHED();
    }

    static String path_for_display(StringView path)
    {
        return String::from_utf8_with_replacement_character(path, String::WithBOMHandling::No);
    }

    static JsonObject serialize(FileDownloader::Download const& download)
    {
        JsonObject serialized;
        serialized.set("id"sv, download.id);
        serialized.set("url"sv, download.url.serialize());
        serialized.set("fileName"sv, path_for_display(download.destination.basename()));
        serialized.set("destination"sv, path_for_display(download.destination.string().view()));
        serialized.set("status"sv, status_to_string(download.status));
        serialized.set("downloadedSize"sv, download.downloaded_size);
        serialized.set("totalSize"sv, download.total_size.has_value() ? JsonValue { *download.total_size } : JsonValue {});
        serialized.set("error"sv, download.error.value_or(String {}));
        serialized.set("canResume"sv, download.can_resume);
        serialized.set("connectionCount"sv, download.connection_count);
        serialized.set("isWaitingToRetry"sv, download.is_waiting_to_retry);
        serialized.set("bytesPerSecond"sv, download.bytes_per_second.has_value() ? JsonValue { *download.bytes_per_second } : JsonValue {});
        auto time_remaining = download.estimated_time_remaining();
        serialized.set("secondsRemaining"sv, time_remaining.has_value() ? JsonValue { time_remaining->to_seconds() } : JsonValue {});
        JsonArray segments;
        for (auto const& segment : SwiftUIDownloads::the().segment_progress(download.id)) {
            JsonObject serialized_segment;
            serialized_segment.set("start"sv, segment.start_offset);
            serialized_segment.set("end"sv, segment.end_offset);
            serialized_segment.set("next"sv, segment.next_offset);
            segments.must_append(move(serialized_segment));
        }
        serialized.set("segments"sv, move(segments));
        return serialized;
    }

    Optional<FileDownloader::Download const&> download_from_message(JsonValue const& data) const
    {
        if (!data.is_object())
            return {};
        auto id = data.as_object().get_integer<u64>("id"sv);
        if (!id.has_value())
            return {};
        auto download = SwiftUIDownloads::the().download(*id);
        if (!download.has_value() || download->is_private != m_is_private)
            return {};
        return download;
    }

    void load_downloads()
    {
        JsonArray serialized;
        for (auto const& download : SwiftUIDownloads::the().downloads_of_session(m_is_private)) {
            serialized.must_append(serialize(download));
            note_sent(download.id);
        }
        send_message("loadDownloads"_string, move(serialized));
    }

    void note_sent(u64 id)
    {
        if (!m_sent_ids.contains_slow(id))
            m_sent_ids.append(id);
    }

    WebView::IsPrivate m_is_private;
    u64 m_observer_id { 0 };
    // NB: The page tells a new download from one it lists by the message's name.
    Vector<u64> m_sent_ids;
};

// MARK: about:bookmarks, as the Qt frontend's BookmarksPage

static NSString* _Nullable ns_string_or_nil(Optional<String const&> string)
{
    return string.has_value() ? ns_string(*string) : nil;
}

class BookmarksPage final
    : public WebUIPage
    , public BookmarkStoreObserver {
public:
    BookmarksPage(u64 web_ui_id, BookmarkStore& store)
        : WebUIPage(web_ui_id)
        , BookmarkStoreObserver(store)
        , m_store(store)
    {
    }

    virtual void received_message(String const& name, JsonValue const& data) override
    {
        if (name == "loadBookmarks"sv)
            load_bookmarks();
        else if (name == "moveItem"sv)
            move_item(data);
        else if (name == "newFolder"sv)
            new_folder(data);
        else if (name == "showContextMenu"sv)
            show_context_menu(data);
        else if (name == "importBookmarks"sv && data.is_array())
            m_store.import_items(data.as_array());
        else if (name == "exportBookmarks"sv && data.is_string())
            export_bookmarks(data.as_string());
    }

private:
    virtual void bookmarks_changed() override { load_bookmarks(); }

    void load_bookmarks()
    {
        auto items = m_store.serialize_items([this](String const& favicon_hash) {
            return m_store.favicon_png(favicon_hash);
        });
        send_message("loadBookmarks"_string, move(items));
    }

    void move_item(JsonValue const& data)
    {
        if (!data.is_object())
            return;
        auto const& object = data.as_object();
        auto id = object.get_string("id"sv);
        auto index = object.get_integer<size_t>("index"sv);
        if (!id.has_value() || !index.has_value())
            return;
        auto target_folder_id = object.get_string("targetFolderId"sv);
        m_store.move_item(*id, target_folder_id, *index);
    }

    void new_folder(JsonValue const& data)
    {
        Optional<String const&> target_folder_id;
        if (data.is_object())
            target_folder_id = data.as_object().get_string("targetFolderId"sv);
        [LBBookmarks.pageDelegate bookmarksPageNewFolderIn:ns_string_or_nil(target_folder_id)];
    }

    // NB: The menu shows at the pointer, where the user right-clicked in the page.
    void show_context_menu(JsonValue const& data)
    {
        if (!data.is_object())
            return;
        auto const& object = data.as_object();
        auto target_folder_id = object.get_string("targetFolderId"sv);
        LBBookmarkItem* item = nil;
        if (auto id = object.get_string("id"sv); id.has_value())
            item = [LBBookmarks itemWithID:ns_string(*id)];
        [LBBookmarks.pageDelegate bookmarksPageShowMenuForItem:item
                                                      folderID:ns_string_or_nil(target_folder_id)
                                                parentFolderID:ns_string_or_nil(object.get_string("parentFolderId"sv))];
    }

    void export_bookmarks(String const& html)
    {
        auto* panel = [NSSavePanel savePanel];
        panel.title = @"Select save location";
        panel.nameFieldStringValue = @"bookmarks.html";
        panel.directoryURL = [NSFileManager.defaultManager URLsForDirectory:NSDownloadsDirectory inDomains:NSUserDomainMask].firstObject;
        auto* contents = [[NSData alloc] initWithBytes:html.bytes().data() length:html.bytes().size()];
        auto handler = ^(NSModalResponse response) {
            if (response != NSModalResponseOK || !panel.URL)
                return;
            NSError* error = nil;
            if (![contents writeToURL:panel.URL options:NSDataWritingAtomic error:&error]) {
                auto* alert = [[NSAlert alloc] init];
                alert.messageText = [NSString stringWithFormat:@"Unable to export bookmarks: %@", error.localizedDescription];
                [alert runModal];
            }
        };
        if (auto* window = NSApp.keyWindow ?: NSApp.mainWindow)
            [panel beginSheetModalForWindow:window completionHandler:handler];
        else
            [panel beginWithCompletionHandler:handler];
    }

    BookmarkStore& m_store;
};

// MARK: about:version, as the Qt frontend's VersionPage

class VersionPage final : public WebUIPage {
public:
    explicit VersionPage(u64 web_ui_id)
        : WebUIPage(web_ui_id)
    {
    }

    virtual void received_message(String const& name, JsonValue const&) override
    {
        if (name != "loadVersionInfo"sv)
            return;
        auto command_line = [NSProcessInfo.processInfo.arguments componentsJoinedByString:@" "];
        auto executable_path = Core::System::current_executable_path();

        JsonObject info;
        info.set("browserName"_string, String::from_utf8_without_validation({ BROWSER_NAME, __builtin_strlen(BROWSER_NAME) }));
        info.set("browserVersion"_string, String::from_utf8_without_validation({ BROWSER_VERSION, __builtin_strlen(BROWSER_VERSION) }));
        info.set("releaseStage"_string, String::from_utf8_without_validation({ BROWSER_RELEASE_STAGE, __builtin_strlen(BROWSER_RELEASE_STAGE) }));
        info.set("productName"_string, String::from_utf8_without_validation({ BROWSER_PRODUCT_NAME, __builtin_strlen(BROWSER_PRODUCT_NAME) }));
        info.set("browserCommit"_string, String::from_utf8_without_validation(WebView::LADYBIRD_COMMIT.bytes()));
        info.set("arch"_string, String::from_utf8_without_validation({ CPU_STRING, __builtin_strlen(CPU_STRING) }));
        info.set("platformName"_string, String::from_utf8_without_validation({ OS_STRING, __builtin_strlen(OS_STRING) }));
        info.set("commandLine"_string, String::from_utf8_with_replacement_character({ command_line.UTF8String, strlen(command_line.UTF8String) }));
        info.set("executablePath"_string, executable_path.is_error() ? String {} : String::from_utf8_with_replacement_character(executable_path.value()));
        send_message("renderVersionInfo"_string, move(info));
    }
};

// MARK: The pages

WebUIPages& WebUIPages::the()
{
    static NeverDestroyed<WebUIPages> s_the;
    return *s_the;
}

void WebUIPages::register_page(String host, String title, Factory factory)
{
    // NB: The omnibox of this process suggests the pages too.
    WebView::WebUI::add_application_page(host, title);
    if (auto* hub = SwiftUIHubConnection::the_if_connected())
        hub->async_add_web_ui_page(host, move(title));
    m_factories.set(move(host), move(factory));
}

void WebUIPages::register_pages()
{
    register_page("bookmarks"_string, "Bookmarks"_string, [](u64 web_ui_id, WebView::IsPrivate) -> NonnullOwnPtr<WebUIPage> {
        return make<BookmarksPage>(web_ui_id, BrowserData::the()->bookmark_store());
    });
    register_page("history"_string, "History"_string, [](u64 web_ui_id, WebView::IsPrivate is_private) -> NonnullOwnPtr<WebUIPage> {
        return make<HistoryPage>(web_ui_id, is_private);
    });
    register_page("downloads"_string, "Downloads"_string, [](u64 web_ui_id, WebView::IsPrivate is_private) -> NonnullOwnPtr<WebUIPage> {
        return make<DownloadsPage>(web_ui_id, is_private);
    });
    register_page("version"_string, "Version"_string, [](u64 web_ui_id, WebView::IsPrivate) -> NonnullOwnPtr<WebUIPage> {
        return make<VersionPage>(web_ui_id);
    });
}

void WebUIPages::page_opened(u64 web_ui_id, String const& host, WebView::IsPrivate is_private)
{
    if (auto factory = m_factories.get(host); factory.has_value())
        m_pages.set(web_ui_id, (*factory)(web_ui_id, is_private));
}

void WebUIPages::page_received_message(u64 web_ui_id, String const& name, JsonValue const& data)
{
    if (auto* page = m_pages.get(web_ui_id).value_or(nullptr))
        page->received_message(name, data);
}

void WebUIPages::page_closed(u64 web_ui_id)
{
    m_pages.remove(web_ui_id);
}

}
