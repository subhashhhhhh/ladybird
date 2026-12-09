/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <LibCore/EventLoop.h>
#include <LibDatabase/Database.h>
#include <LibHTTP/HeaderList.h>
#include <UI/Qt/ExternalURLHandler.h>
#include <UI/SwiftUI/Engine/BrowserData.h>
#include <UI/SwiftUI/Engine/HubConnection.h>

namespace Ladybird {

// NB: Never destroyed, as the other objects the app keeps for its whole life.
static BrowserData* s_the;

void BrowserData::create(ByteString const& data_directory, ByteString const& config_directory, bool uses_sql_database)
{
    VERIFY(!s_the);
    s_the = new BrowserData(data_directory, uses_sql_database);
    s_the->m_bookmark_store = make<BookmarkStore>(BookmarkStore::create(LexicalPath::join(config_directory, "Bookmarks.json"sv).string(), *s_the->m_favicon_store));
}

BrowserData* BrowserData::the()
{
    return s_the;
}

// As the Qt frontend's Application::create_history_store.
BrowserData::BrowserData(ByteString const& data_directory, bool uses_sql_database)
{
    auto create_autocomplete_service = [&](Optional<ByteString> history_database_directory) {
        m_autocomplete_service = make<WebView::AutocompleteService>(Core::EventLoop::current(), move(history_database_directory));
    };

    if (!uses_sql_database) {
        m_favicon_store = WebView::FaviconStore::create();
        m_history_store = WebView::HistoryStore::create_disabled();
        create_autocomplete_service({});
        return;
    }

    auto created = [&]() -> ErrorOr<bool> {
        // The History database is shared by the favicon and history stores. Both are checked before either is migrated,
        // so that a database a newer browser made is left as it is.
        auto database = TRY(Database::Database::create(data_directory, "History"sv));
        auto favicons_outcome = TRY(WebView::FaviconStore::migrate_schema(database, Database::MigrationMode::CheckOnly));
        auto history_outcome = TRY(WebView::HistoryStore::migrate_schema(database, Database::MigrationMode::CheckOnly));
        if (favicons_outcome != Database::MigrationOutcome::Success || history_outcome != Database::MigrationOutcome::Success)
            return false;
        if (TRY(WebView::FaviconStore::migrate_schema(database)) != Database::MigrationOutcome::Success)
            return false;
        if (TRY(WebView::HistoryStore::migrate_schema(database)) != Database::MigrationOutcome::Success)
            return false;
        m_favicon_store = TRY(WebView::FaviconStore::create(database));
        m_history_store = TRY(WebView::HistoryStore::create(database));
        m_history_database = database;
        return true;
    }();
    if (!created.is_error() && created.value()) {
        // NB: The address field reads the history on a thread of its own, with a connection of its own.
        create_autocomplete_service(data_directory);
        return;
    }

    if (created.is_error())
        dbgln("Unable to open the History database: {}", created.error());
    else
        dbgln("History database was created by a newer Ladybird version; favicons and history will not be persisted this session");
    m_favicon_store = WebView::FaviconStore::create();
    m_history_store = WebView::HistoryStore::create(*m_favicon_store);
    create_autocomplete_service({});
}

WebView::Settings& BrowserData::autocomplete_settings()
{
    // NB: The Hub gives the settings before anything that uses this is made (see HubLauncher).
    auto* hub = SwiftUIHubConnection::the_if_connected();
    VERIFY(hub && hub->mutable_settings());
    return *hub->mutable_settings();
}

void BrowserData::resolve_external_url_handler(URL::URL const& url, WebView::ExternalURLHandlerCallback callback) const
{
    Ladybird::resolve_external_url_handler(url, move(callback));
}

Function<void()> BrowserData::fetch_remote_suggestions(WebView::SearchEngine const& engine, String const& query, WebView::IsPrivate is_private, Function<void(RemoteResponse)> on_response)
{
    auto* hub = SwiftUIHubConnection::the_if_connected();
    if (!hub) {
        on_response({ .had_network_error = true, .response_code = {}, .content_type = {}, .body = {} });
        return [] { };
    }
    auto request_id = hub->fetch_search_suggestions(engine.name, query, is_private,
        [on_response = move(on_response)](SwiftUIHubConnection::RequestResponse response) {
            auto content_type = HTTP::HeaderList::create(move(response.headers))->get("Content-Type"sv);
            on_response({
                .had_network_error = response.had_network_error,
                .response_code = response.response_code,
                .content_type = move(content_type),
                .body = MUST(ByteBuffer::copy(response.body.bytes())),
            });
        });
    return [request_id] {
        if (auto* hub = SwiftUIHubConnection::the_if_connected())
            hub->stop_request(request_id);
    };
}

}
