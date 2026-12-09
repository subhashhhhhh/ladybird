/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// FORK: Containers (LAD-26). Each is a session of its own beside the ordinary one: its cookies, web storage,
//       IndexedDB, origin private file system, HSTS policies, service workers, caches and permissions are kept in
//       <profile data>/Containers/<id>/, and its HTTP cache apart from every other session's.

#include <AK/Hex.h>
#include <AK/LexicalPath.h>
#include <LibCore/Directory.h>
#include <LibCore/DirIterator.h>
#include <LibCrypto/Authentication/HMAC.h>
#include <LibDatabase/Database.h>
#include <LibFileSystem/FileSystem.h>
#include <LibWebView/Application.h>
#include <LibWebView/BlobURLStore.h>
#include <LibWebView/BrowsingSession.h>
#include <LibWebView/CookieJar.h>
#include <LibWebView/FileSystemStore.h>
#include <LibWebView/HSTSStore.h>
#include <LibWebView/IndexedDBRegistry.h>
#include <LibWebView/IndexedDBStore.h>
#include <LibWebView/PermissionManager.h>
#include <LibWebView/RequestServerManager.h>
#include <LibWebView/ServiceWorkerCacheStore.h>
#include <LibWebView/ServiceWorkerRegistry.h>
#include <LibWebView/ServiceWorkerStore.h>
#include <LibWebView/StorageJar.h>

namespace WebView {

static constexpr i32 container_database_busy_timeout_ms = 250;
static constexpr size_t maximum_container_id_length = 64;

static ByteString container_data_directory(String const& id)
{
    return LexicalPath::join(Application::profile().paths().data, "Containers"sv, id).string();
}

static ByteString container_cache_directory(String const& id)
{
    return LexicalPath::join(Application::request_server_options().cache_path, "Containers"sv, id).string();
}

// An ID names folders, so it may only be letters, digits and dashes.
bool Application::is_valid_container_id(StringView id)
{
    if (id.is_empty() || id.length() > maximum_container_id_length)
        return false;
    return all_of(id, [](char c) { return is_ascii_alphanumeric(c) || c == '-'; });
}

Application::ScopedSessionForNewViews::ScopedSessionForNewViews(RefPtr<BrowsingSession> session)
    : m_previous(the().m_session_for_new_views)
{
    // NB: Only a container's session is ever put in place of the ordinary one.
    if (session && session->container_id.has_value())
        the().m_session_for_new_views = move(session);
}

Application::ScopedSessionForNewViews::~ScopedSessionForNewViews()
{
    the().m_session_for_new_views = move(m_previous);
}

ErrorOr<NonnullRefPtr<BrowsingSession>> Application::container_session(String const& id)
{
    if (!is_valid_container_id(id))
        return Error::from_string_literal("Not a container ID");
    if (auto session = m_container_sessions.get(id); session.has_value())
        return *session.value();

    auto session = TRY(create_container_session(id));
    m_container_sessions.set(id, session);
    // NB: The user's permission settings are a container's defaults too, but the ordinary session's decisions for
    //     sites are not its decisions.
    update_permission_defaults();
    update_os_location_authorization();
    schedule_permission_expiry();
    return session;
}

ErrorOr<NonnullRefPtr<BrowsingSession>> Application::create_container_session(String const& id)
{
    auto session = BrowsingSession::create(IsPrivate::No);
    session->container_id = id;

    auto data_directory = container_data_directory(id);
    auto keeps_data = m_browser_options.disable_sql_database == DisableSQLDatabase::No;
    // NB: As for the ordinary session, a run that might share its profile with a browser already running keeps no
    //     IndexedDB databases or service workers of its own, which the two would overwrite in each other.
    auto might_share_profile = m_browser_options.headless_mode.has_value() || m_browser_options.webdriver_browser_endpoint.has_value() || m_stats_log;

    if (keeps_data)
        TRY(Core::Directory::create(data_directory, Core::Directory::CreateDirectories::Yes));

    session->permission_manager = keeps_data
        ? PermissionManager::create_for_ordinary_session(LexicalPath::join(data_directory, "Permissions.json"sv).string())
        : PermissionManager::create_for_unsaved_container();
    observe_container_permissions(*session->permission_manager);
    session->permission_manager->on_deadlines_changed = [] { the().schedule_permission_expiry(); };

    RefPtr<Database::Database> database;
    if (keeps_data) {
        auto opened = Database::Database::create(data_directory, "Ladybird"sv);
        if (opened.is_error()) {
            warnln("Unable to open the database of container {}, so it keeps nothing this session: {}", id, opened.error());
        } else {
            database = opened.release_value();
            TRY(database->set_busy_timeout(container_database_busy_timeout_ms));

            // As with the ordinary session's database, every store must accept the file before any changes it.
            auto accepts = [&](auto migrate) -> ErrorOr<bool> {
                return TRY(migrate(*database, Database::MigrationMode::CheckOnly)) == Database::MigrationOutcome::Success;
            };
            auto all_accept = TRY(accepts(CookieJar::migrate_schema)) && TRY(accepts(HSTSStore::migrate_schema))
                && TRY(accepts(StorageJar::migrate_schema)) && TRY(accepts(IndexedDBStore::migrate_schema))
                && TRY(accepts(ServiceWorkerStore::migrate_schema));
            auto applied = all_accept
                && TRY(CookieJar::migrate_schema(*database)) == Database::MigrationOutcome::Success
                && TRY(HSTSStore::migrate_schema(*database)) == Database::MigrationOutcome::Success
                && TRY(StorageJar::migrate_schema(*database)) == Database::MigrationOutcome::Success
                && TRY(IndexedDBStore::migrate_schema(*database)) == Database::MigrationOutcome::Success
                && TRY(ServiceWorkerStore::migrate_schema(*database)) == Database::MigrationOutcome::Success;
            if (!applied) {
                warnln("The database of container {} was made by a newer Ladybird version, so it keeps nothing this session", id);
                database = nullptr;
            }
        }
    }

    if (database) {
        session->cookie_jar = TRY(CookieJar::create(*database));
        session->hsts_store = TRY(HSTSStore::create(*database));
        session->storage_jar = TRY(StorageJar::create(*database));
        if (!might_share_profile) {
            session->indexed_db_store = TRY(IndexedDBStore::create(*database));
            auto service_worker_directory = LexicalPath::join(data_directory, "ServiceWorkers"sv).string();
            session->service_worker_store = TRY(ServiceWorkerStore::create(*database, service_worker_directory));
            session->service_worker_cache_store = TRY(ServiceWorkerCacheStore::create(*database, service_worker_directory));
            session->service_worker_registry->load_stored_registrations();
            session->service_worker_registry->load_stored_caches();
        }
    } else {
        session->cookie_jar = CookieJar::create();
        session->hsts_store = HSTSStore::create();
        session->storage_jar = StorageJar::create();
    }

    session->blob_url_store = make<BlobURLStore>();

    auto file_system_store = database
        ? FileSystemStore::create(LexicalPath::join(data_directory, "FileSystem"sv).string())
        : FileSystemStore::create_temporary();
    if (file_system_store.is_error() && database)
        file_system_store = FileSystemStore::create_temporary();
    if (file_system_store.is_error())
        warnln("Unable to create the file system store of container {}, so its pages get no origin private file system: {}", id, file_system_store.error());
    else
        session->file_system_store = file_system_store.release_value();

    return session;
}

// Every container kept on disk, whether or not a view has opened it this run, and those only in memory.
Vector<String> Application::container_ids_on_disk() const
{
    Vector<String> ids;
    for (auto const& it : m_container_sessions)
        ids.append(it.key);
    auto directory = LexicalPath::join(profile().paths().data, "Containers"sv).string();
    Core::DirIterator iterator(directory, Core::DirIterator::SkipParentAndBaseDir);
    while (iterator.has_next()) {
        auto name = iterator.next_path();
        if (!is_valid_container_id(name))
            continue;
        auto id = String::from_byte_string(name);
        if (!id.is_error() && !ids.contains_slow(id.value()))
            ids.append(id.release_value());
    }
    return ids;
}

Requests::CacheSizes Application::estimate_container_site_data_size_accessed_since(UnixDateTime since)
{
    Requests::CacheSizes total;
    auto add = [&](Requests::CacheSizes sizes) {
        total.since_requested_time += sizes.since_requested_time;
        total.total += sizes.total;
    };
    for (auto const& id : container_ids_on_disk()) {
        auto session = container_session(id);
        if (session.is_error())
            continue;
        auto& container = *session.value();
        add(container.cookie_jar->estimate_storage_size_accessed_since(since));
        add(container.storage_jar->estimate_storage_size_accessed_since(since));
        if (auto& store = container.file_system_store)
            add(store->estimate_storage_size_modified_since(since));
        if (auto& store = container.indexed_db_store)
            add(store->estimate_size_written_since(since));
        if (auto& store = container.service_worker_store)
            add(store->estimate_size_written_since(since));
        if (auto& store = container.service_worker_cache_store)
            add(store->estimate_size_written_since(since));
    }
    return total;
}

void Application::clear_container_site_data_since(UnixDateTime since)
{
    for (auto const& id : container_ids_on_disk()) {
        auto session = container_session(id);
        if (session.is_error()) {
            warnln("Unable to clear the site data of container {}: {}", id, session.error());
            continue;
        }
        auto& container = *session.value();
        container.cookie_jar->expire_cookies_accessed_since(since);
        container.storage_jar->remove_items_accessed_since(since);
        container.hsts_store->remove_policies_observed_since(since);
        if (auto& store = container.file_system_store)
            store->remove_storage_keys_modified_since(since);
        IndexedDBRegistry::the().clear_site_data_since(container, since);
        container.service_worker_registry->clear_site_data_since(since);
    }
}

ErrorOr<void> Application::delete_container(String const& id)
{
    if (!is_valid_container_id(id))
        return Error::from_string_literal("Not a container ID");

    if (auto session = m_container_sessions.get(id); session.has_value()) {
        // An idle RequestServer of the container's holds its session until it retires, which is a minute after its last
        // client goes for a site's, and never for the one of no site. Nothing uses them now, so they go first.
        request_server_manager().retire_idle_instances_of(*session.value());
        // NB: Only this map should hold it now. A view or process that still did would keep writing to what goes below.
        if (session.value()->ref_count() > 1)
            return Error::from_string_literal("The container is still in use");
        m_container_sessions.remove(id);
        schedule_permission_expiry();
    }

    auto remove_if_there = [](ByteString const& path) -> ErrorOr<void> {
        if (!FileSystem::exists(path))
            return {};
        return FileSystem::remove(path, FileSystem::RecursionMode::Allowed);
    };
    TRY(remove_if_there(container_data_directory(id)));
    TRY(remove_if_there(container_cache_directory(id)));
    TRY(request_server_manager().remove_container_site_caches(id));
    return {};
}

// Cookies another browser kept (LAD-22), into the default session's jar, or a container's. They go in as the jar keeps
// its own: first-party, with their own times. What no site could have set, and what has expired, is left out.
ErrorOr<u32> Application::import_cookies(Vector<HTTP::Cookie::Cookie> cookies, Optional<String> const& container_id)
{
    RefPtr<BrowsingSession> session = m_default_session;
    if (container_id.has_value())
        session = TRY(container_session(*container_id));
    if (!session || !session->cookie_jar)
        return Error::from_string_literal("No cookie jar to import into");

    auto now = UnixDateTime::now();
    // NB: As the jar's own session cookies, which last until the browser quits.
    auto session_cookie_expiry = UnixDateTime::from_unix_time_parts(3000, 1, 1, 0, 0, 0, 0);
    u32 imported = 0;
    for (auto& cookie : cookies) {
        if (cookie.name.is_empty() && cookie.value.is_empty())
            continue;
        if (cookie.domain.is_empty() || cookie.domain.contains('/') || cookie.domain.starts_with('.'))
            continue;
        if (cookie.path.is_empty() || !cookie.path.starts_with('/'))
            continue;
        if (cookie.persistent && cookie.expiry_time <= now)
            continue;
        if (!cookie.persistent)
            cookie.expiry_time = session_cookie_expiry;
        if (cookie.creation_time == UnixDateTime {} || cookie.creation_time > now)
            cookie.creation_time = now;
        cookie.last_access_time = now;
        cookie.partition_key = {};
        session->cookie_jar->update_cookie(move(cookie));
        ++imported;
    }
    return imported;
}

NonnullOwnPtr<PermissionManager> PermissionManager::create_for_unsaved_container()
{
    return adopt_own(*new PermissionManager(Optional<ByteString> {}, {}));
}

// A container's cache for a site sits with every other site's, so that unused ones are let go of in the same way. Its
// name starts with one that only the container's caches share, by which they are found when the container goes.
// NB: A NUL keeps each part of what is hashed from running into the next.
static ByteString container_hash_input(StringView id, Optional<ByteString> const& site = {})
{
    StringBuilder builder;
    builder.append("container"sv);
    builder.append('\0');
    builder.append(id);
    if (site.has_value()) {
        builder.append('\0');
        builder.append(*site);
    }
    return builder.to_byte_string();
}

static ByteString container_site_cache_prefix(ReadonlyBytes key, StringView id)
{
    auto prefix_input = container_hash_input(id);
    auto digest = MUST(Crypto::Authentication::hmac(Crypto::Hash::HashKind::SHA256, key, prefix_input.bytes()));
    return ByteString::formatted("container-{}-", encode_hex(digest.bytes().trim(8)));
}

ByteString RequestServerManager::container_cache_path(BrowsingSession const& session, Optional<Utf16String> const& site) const
{
    auto const& id = *session.container_id;
    if (!site.has_value())
        return container_cache_directory(id);

    auto site_input = container_hash_input(id, site->to_byte_string());
    auto digest = MUST(Crypto::Authentication::hmac(Crypto::Hash::HashKind::SHA256, m_site_cache_key, site_input.bytes()));
    auto name = ByteString::formatted("{}{}", container_site_cache_prefix(m_site_cache_key, id), encode_hex(digest.bytes()));
    return LexicalPath::join(sites_directory(), name).string();
}

void RequestServerManager::retire_idle_instances_of(BrowsingSession const& session)
{
    for (auto& instance : Vector { m_instances }) {
        if (&instance->session() == &session && instance->m_client_ids.is_empty())
            retire(*instance);
    }
}

ErrorOr<void> RequestServerManager::remove_container_site_caches(StringView id)
{
    auto prefix = container_site_cache_prefix(m_site_cache_key, id);
    Core::DirIterator iterator(sites_directory(), Core::DirIterator::SkipParentAndBaseDir);
    while (iterator.has_next()) {
        auto name = iterator.next_path();
        if (!name.starts_with(prefix))
            continue;
        auto path = LexicalPath::join(sites_directory(), name).string();
        if (is_live_cache_path(path))
            continue;
        TRY(FileSystem::remove(path, FileSystem::RecursionMode::Allowed));
        if (m_dormant_site_caches.has_value())
            m_dormant_site_caches->remove(path);
    }
    return {};
}

}
