/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <AK/OwnPtr.h>
#include <LibWebView/Autocomplete.h>
#include <LibWebView/AutocompleteService.h>
#include <LibWebView/FaviconStore.h>
#include <LibWebView/HistoryStore.h>
#include <UI/Qt/BookmarkStore.h>

namespace Database {
class Database;
}

namespace Ladybird {

// What the browser keeps of the pages visited, in the UI process as the Qt frontend keeps it: the history, the
// favicons, and the service the address field asks for suggestions. Made once the Hub has said where the profile's data
// is (see HubLauncher).
class BrowserData final : public WebView::AutocompleteHost {
public:
    AK_ALLOC_WITH_KMALLOC;

    // The bookmarks are in the config directory, as Bookmarks.json, as the Qt frontend keeps them.
    static void create(ByteString const& data_directory, ByteString const& config_directory, bool uses_sql_database);
    static BrowserData* the();

    WebView::HistoryStore& history_store() { return *m_history_store; }
    // The database the history is kept in, if it is kept on disk: an import writes many visits in one transaction of it.
    Database::Database* history_database() { return m_history_database.ptr(); }
    WebView::FaviconStore& favicon_store() { return *m_favicon_store; }
    BookmarkStore& bookmark_store() { return *m_bookmark_store; }

    virtual WebView::AutocompleteService& autocomplete_service() override { return *m_autocomplete_service; }
    virtual WebView::Settings& autocomplete_settings() override;
    virtual void resolve_external_url_handler(URL::URL const&, WebView::ExternalURLHandlerCallback) const override;
    virtual Function<void()> fetch_remote_suggestions(WebView::SearchEngine const&, String const& query, WebView::IsPrivate, Function<void(RemoteResponse)> on_response) override;

private:
    BrowserData(ByteString const& data_directory, bool uses_sql_database);

    OwnPtr<WebView::FaviconStore> m_favicon_store;
    OwnPtr<WebView::HistoryStore> m_history_store;
    RefPtr<Database::Database> m_history_database;
    OwnPtr<WebView::AutocompleteService> m_autocomplete_service;
    OwnPtr<BookmarkStore> m_bookmark_store;
};

}
