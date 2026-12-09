/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// FORK: The scriptlets that `##+js(...)` rules run (LAD-25).
//
// The rules come with uBlock Origin's lists, and the scriptlets they name are in uBlock Origin's sources: ES modules in
// its repository, starting at src/js/resources/scriptlets.js, which imports the others. A scriptlet runs in every page
// whose rules name it, before the page's own scripts and with its rights, so the sources are those of one release that
// we have read, pinned here by its commit and the SHA-256 of each file. Nothing else is ever used: a file that doesn't
// match is refused, and the scriptlets that were in use stay. Moving to another release is a change to this file.
//
// The files are downloaded once, into the profile, and checked again each time they are read from there, so an edit to
// them on disk is refused like a bad download. They're read without running them (by the content blocker's Rust code)
// into the list of resources that the content blocker takes, and each process that hosts web content is given it.
//
// To move to another release: check out its tag, read what changed in the files below, list the files that
// src/js/resources/scriptlets.js imports (directly or through others), and put that commit and the files' SHA-256 here.

#include <AK/Array.h>
#include <AK/Hex.h>
#include <AK/LexicalPath.h>
#include <LibCore/Directory.h>
#include <LibCore/EventLoop.h>
#include <LibCore/File.h>
#include <LibCore/Timer.h>
#include <LibCrypto/Hash/Hash.h>
#include <LibFetch/Loader/ContentBlocker.h>
#include <LibFileSystem/FileSystem.h>
#include <LibHTTP/Cache/CacheMode.h>
#include <LibHTTP/Cookie/IncludeCredentials.h>
#include <LibHTTP/HeaderList.h>
#include <LibRequests/Request.h>
#include <LibRequests/RequestClient.h>
#include <LibURL/Parser.h>
#include <LibWebCommon/Loader/UserAgent.h>
#include <LibWebView/Application.h>
#include <LibWebView/WebContentClient.h>

namespace WebView {

// uBlock Origin 1.77.4.
static constexpr auto pinned_release = "1.77.4"sv;
static constexpr auto pinned_commit = "107ff911f2c091fb38ef9b3d3c7e84e2d0eb18fa"sv;

struct PinnedSource {
    StringView path;
    StringView sha256;
};

// Their paths from src/js.
static constexpr Array pinned_sources {
    PinnedSource { "arglist-parser.js"sv, "57dbdf89705f59d79bb20189c8b1c784ea4105323d0bcd07eec74e818cc8c106"sv },
    PinnedSource { "jsonpath.js"sv, "2accde5c2b714e96b22e9811cd7accb6a964b5144a26c9586073560e648ead44"sv },
    PinnedSource { "resources/abort-current-script.js"sv, "820b2234576b91a7d71b8ff380a03d604a561a83a0ad7334900d146b616e380d"sv },
    PinnedSource { "resources/attribute.js"sv, "c8cfbf5f44baa8d80f8150218540d50fce0a6d4f65823ec15648ae105603a90e"sv },
    PinnedSource { "resources/base.js"sv, "5eb0f5c20866149f99537e64959c51c466f9b43cd4fde1682ae0534a4096a4b8"sv },
    PinnedSource { "resources/cookie.js"sv, "31cf19e9dd0f6e5c957e9e952647e1bc7094ff603303924625c3c530a009a315"sv },
    PinnedSource { "resources/create-html.js"sv, "0d8025aa3748395c6d0c7bd1b7487a2d2d8b1632e109b509576341cb7254fedf"sv },
    PinnedSource { "resources/href-sanitizer.js"sv, "b17df68062d8d87240c970763c10e891224961759b6178cb7c58e1ade2ed7bfc"sv },
    PinnedSource { "resources/json-edit.js"sv, "56887ef336b10aec5319ac62deb9ce4800314d2893cddae512f531e2d18eb161"sv },
    PinnedSource { "resources/json-prune.js"sv, "e4f13cc99cb4ae8428de4889135ed5f62e30f02c397f3f5f4b2941189bd76ced"sv },
    PinnedSource { "resources/localstorage.js"sv, "ea2ebb44b8189fb4c98e08a86c2ac6afde781c6b3d6af03195b8fcaeaef89ced"sv },
    PinnedSource { "resources/noeval.js"sv, "0b42472114120bd586410d0bbfd912c198de1abb0b3b62d11183ff6b893e5731"sv },
    PinnedSource { "resources/object-prune.js"sv, "fc68ac88bcadc6774c0a1a3d87b142a9062d804dc5f0f87bb18a7d48c690d135"sv },
    PinnedSource { "resources/parse-replace.js"sv, "fca20f23d68dfc906a02838330e26d1123dce48fcdaa086b37dba5c0d5b38e57"sv },
    PinnedSource { "resources/prevent-addeventlistener.js"sv, "ce919028953e4cb4a49db61e0649d475ccab7b3cf150c77aeb001305a384b8c8"sv },
    PinnedSource { "resources/prevent-bab.js"sv, "ef5762c46a193211b335e0cb2ea439865cb98cb9cd4df8a90b159ddd35a66094"sv },
    PinnedSource { "resources/prevent-clipboard-write.js"sv, "d9e753154dd92972c87c3e93bff6547178947df4cac1736818fa50e0bc0d4a62"sv },
    PinnedSource { "resources/prevent-dialog.js"sv, "904fcae08eb72ea2e1624650c7e24741fc80f717f8c2438367807fbca195821d"sv },
    PinnedSource { "resources/prevent-fetch.js"sv, "46ab941003b999cb506201c786eaf428e78a4c3e519656f45361d7b0a1b6c887"sv },
    PinnedSource { "resources/prevent-innerHTML.js"sv, "18719306c7beb87b5f09d5b241cf2ec893638e3fb96a93d2218cbde217bbee2d"sv },
    PinnedSource { "resources/prevent-navigation.js"sv, "bd7031b200172aca316b489e4b4e95a52e891b1098b83c483a45f8cf7995ac49"sv },
    PinnedSource { "resources/prevent-settimeout.js"sv, "4a5152c4cc9715183bc9e49c4e4e27a87f02b978de89b71c6a1586cc9cc15f95"sv },
    PinnedSource { "resources/prevent-xhr.js"sv, "3619684e46f0cfc7a9f48553cc8e8f193c807b61a07e4b9e9a7ff043c242d9bf"sv },
    PinnedSource { "resources/proxy-apply.js"sv, "7fb12b6e29dcdae0dcaa5709e76271bf6152eb0dfc7e55894ffceb3eafd8a4ca"sv },
    PinnedSource { "resources/replace-argument.js"sv, "667a602eee73ced208f9f42a6eba85300a0fb81b6dedbd6abbbc1a974a6cde10"sv },
    PinnedSource { "resources/run-at.js"sv, "12daa1b79691095b8ba782b77122ef68923ff2dd1020f3b1b008fc33adf95a6c"sv },
    PinnedSource { "resources/safe-self.js"sv, "75739a88e26b0c389d800e1c145cb7ea9def918136a99cf0c0fe1455729d27d8"sv },
    PinnedSource { "resources/scriptlets.js"sv, "fadafd1f9b3b25ccfe29b98fb791014c169fd6337edd58d63fbe3633bfb50b91"sv },
    PinnedSource { "resources/set-constant.js"sv, "827d8ca244d2fbcdb967592c9247958e9e6eb7ebbe7186d0165015093ced0ab9"sv },
    PinnedSource { "resources/shared.js"sv, "26b04fa095d81230f46ac90addf6810a01bbf096f06afd14304dfbb9001995e2"sv },
    PinnedSource { "resources/spoof-css.js"sv, "dd30b098802b23ef0b46c62d9242c0af49997a6d66afac54493791d7fbcee225"sv },
    PinnedSource { "resources/stack-trace.js"sv, "7a912904f5816f09605cbafa6e40be595e520f96eeb8e267e4f628f29a9767db"sv },
    PinnedSource { "resources/utils.js"sv, "9d8781cc4ae1e16aa5330f18377addcbd2cd8f67d86edc20136f73df5ac2e40d"sv },
    PinnedSource { "resources/vod.js"sv, "8de2a299d79f51336ebaa5ac66c2c8f73e0ca34dfe562e1e18da557d0b594899"sv },
    PinnedSource { "urlskip.js"sv, "1d71ddafee30b70137e603e32c79b5ae65af65e7b71f4b61ae65301d76216d6d"sv },
};

static constexpr size_t maximum_source_size = 4 * MiB;

// Where a pinned file is kept: a folder for the commit, so that files of another release are never mixed in.
static ByteString cached_source_path(ByteString const& lists_directory, PinnedSource const& source)
{
    auto file_name = ByteString { source.path }.replace("/"sv, "__"sv);
    return LexicalPath::join(lists_directory, "ScriptletSources"sv, pinned_commit, file_name).string();
}

static bool matches_pin(PinnedSource const& source, ReadonlyBytes contents)
{
    return encode_hex(Crypto::Hash::digest(Crypto::Hash::HashKind::SHA256, contents).bytes()) == source.sha256;
}

// Each refusal is told once, so that a file that keeps failing doesn't fill the log.
static void warn_once(StringView message)
{
    static bool warned = false;
    if (exchange(warned, true))
        return;
    warnln("Scriptlet resources: {}", message);
}

// The pinned file as it is kept, or none where it's missing or doesn't match its pin.
static Optional<ByteBuffer> read_cached_source(ByteString const& lists_directory, PinnedSource const& source)
{
    auto path = cached_source_path(lists_directory, source);
    if (!FileSystem::is_regular_file(path))
        return {};
    auto file = Core::File::open(path, Core::File::OpenMode::Read);
    if (file.is_error())
        return {};
    auto contents = file.value()->read_until_eof();
    if (contents.is_error())
        return {};
    if (!matches_pin(source, contents.value().bytes())) {
        warn_once(ByteString::formatted("a kept file of uBlock Origin {} doesn't match its pin; scriptlets stay off until it is downloaded again", pinned_release));
        return {};
    }
    return contents.release_value();
}

ErrorOr<bool> Application::load_content_blocker_scriptlet_resources()
{
    // NB: The resources come from pinned files only, so once made they stay what they are.
    if (m_content_blocker_scriptlet_resources_buffer.has_value() && m_content_blocker_scriptlet_resources_buffer->size() > 0)
        return false;

    ByteBuffer sources;
    for (auto const& source : pinned_sources) {
        auto contents = read_cached_source(m_content_blocker_lists_directory, source);
        if (!contents.has_value()) {
            sources.clear();
            break;
        }
        TRY(sources.try_append(contents->bytes()));
        TRY(sources.try_append('\0'));
    }

    ByteBuffer resources;
    if (!sources.is_empty()) {
        auto made = Web::ContentBlocker::scriptlet_resources_from_ubo_sources(sources.bytes());
        if (made.is_error())
            warn_once(ByteString::formatted("uBlock Origin {}'s sources couldn't be read: {}", pinned_release, made.error()));
        else
            resources = made.release_value();
    }

    if (m_content_blocker_scriptlet_resources_buffer.has_value() && m_content_blocker_scriptlet_resources_buffer->bytes() == resources.bytes())
        return false;
    auto buffer = TRY(Core::AnonymousBuffer::create_with_size(resources.size()));
    if (!resources.is_empty())
        resources.bytes().copy_to(Bytes { buffer.data<u8>(), buffer.size() });
    m_content_blocker_scriptlet_resources_buffer = move(buffer);
    return true;
}

void Application::send_content_blocker_scriptlet_resources(WebContentClient& client)
{
    if (m_content_blocker_scriptlet_resources_buffer.has_value())
        client.async_set_content_blocker_scriptlet_resources(*m_content_blocker_scriptlet_resources_buffer);
}

void Application::start_content_blocker_scriptlet_sources_update()
{
    if (m_content_blocker_scriptlet_sources_update.has_value() || !content_blocking_enabled())
        return;
    // NB: The pinned files never change, so ones that are kept and match are never downloaded again.
    if (m_content_blocker_scriptlet_resources_buffer.has_value() && m_content_blocker_scriptlet_resources_buffer->size() > 0)
        return;

    m_content_blocker_scriptlet_sources_update = ContentBlockerScriptletSourcesUpdate {};
    fetch_next_content_blocker_scriptlet_source();
}

void Application::fetch_next_content_blocker_scriptlet_source()
{
    if (!m_content_blocker_scriptlet_sources_update.has_value())
        return;
    auto& update = *m_content_blocker_scriptlet_sources_update;

    // The files that are kept and match their pins are skipped.
    while (update.next < pinned_sources.size() && read_cached_source(m_content_blocker_lists_directory, pinned_sources[update.next]).has_value())
        ++update.next;
    if (update.next >= pinned_sources.size()) {
        finish_content_blocker_scriptlet_sources_update();
        return;
    }

    auto const& source = pinned_sources[update.next];
    auto url = URL::Parser::basic_parse(ByteString::formatted("https://raw.githubusercontent.com/gorhill/uBlock/{}/src/js/{}", pinned_commit, source.path));
    auto client = request_server_client();
    if (!url.has_value() || client.is_error()) {
        m_content_blocker_scriptlet_sources_update.clear();
        return;
    }

    auto request_headers = HTTP::HeaderList::create();
    request_headers->set({ "User-Agent"sv, Web::default_user_agent });
    update.ok = false;
    update.overflowed = false;
    update.contents.clear();
    update.request = client.value()->start_request(
        "GET"sv, *url, {}, *request_headers, {}, HTTP::CacheMode::NoStore,
        HTTP::Cookie::IncludeCredentials::No);
    if (!update.request) {
        m_content_blocker_scriptlet_sources_update.clear();
        return;
    }

    auto timeout = Core::Timer::create_single_shot(AK::Duration::from_seconds(30), [this] {
        if (!m_content_blocker_scriptlet_sources_update.has_value())
            return;
        warn_once("a download of uBlock Origin's sources timed out"sv);
        if (auto request = m_content_blocker_scriptlet_sources_update->request)
            request->stop();
        m_content_blocker_scriptlet_sources_update.clear();
    });
    update.request->set_stop_callback([timeout] { timeout->stop(); });
    timeout->start();

    // NB: The body may start to come before the status does, so it's all kept, and the status is looked at once it
    //     has all come.
    auto append = [this](ReadonlyBytes data) {
        if (!m_content_blocker_scriptlet_sources_update.has_value() || m_content_blocker_scriptlet_sources_update->overflowed)
            return;
        auto& contents = m_content_blocker_scriptlet_sources_update->contents;
        if (contents.size() + data.size() > maximum_source_size || contents.try_append(data).is_error())
            m_content_blocker_scriptlet_sources_update->overflowed = true;
    };
    update.request->set_unbuffered_request_callbacks(
        [this](NonnullRefPtr<HTTP::HeaderList>, Optional<u32> response_code, Optional<String> const&, Requests::CacheState) {
            if (m_content_blocker_scriptlet_sources_update.has_value())
                m_content_blocker_scriptlet_sources_update->ok = response_code.has_value() && *response_code >= 200 && *response_code < 300;
        },
        [append](Requests::ResponseData data) { append(data.bytes()); },
        // NB: Once the response is in the disk cache, its whole body comes again here, besides what came above.
        [](Core::ImmutableBytes) {},
        [this, timeout](u64, Requests::RequestTimingInfo const&, Optional<Requests::NetworkError> network_error) {
            timeout->stop();
            Core::deferred_invoke([this, failed = network_error.has_value()] {
                if (!m_content_blocker_scriptlet_sources_update.has_value())
                    return;
                auto& update = *m_content_blocker_scriptlet_sources_update;
                update.request = nullptr;
                auto const& source = pinned_sources[update.next];
                if (failed || !update.ok || update.overflowed) {
                    warn_once(ByteString::formatted("{} of uBlock Origin {} couldn't be downloaded", source.path, pinned_release));
                    m_content_blocker_scriptlet_sources_update.clear();
                    return;
                }
                if (!matches_pin(source, update.contents.bytes())) {
                    warn_once(ByteString::formatted("{} of uBlock Origin {} doesn't match its pin ({} bytes came), so it was refused", source.path, pinned_release, update.contents.size()));
                    m_content_blocker_scriptlet_sources_update.clear();
                    return;
                }

                auto path = cached_source_path(m_content_blocker_lists_directory, source);
                if (auto result = Core::Directory::create(LexicalPath { path }.parent(), Core::Directory::CreateDirectories::Yes); result.is_error()
                    || save_content_blocker_list(path, update.contents.bytes()).is_error()) {
                    warn_once("uBlock Origin's sources couldn't be kept"sv);
                    m_content_blocker_scriptlet_sources_update.clear();
                    return;
                }
                ++update.next;
                fetch_next_content_blocker_scriptlet_source();
            });
        });
}

void Application::finish_content_blocker_scriptlet_sources_update()
{
    m_content_blocker_scriptlet_sources_update.clear();
    apply_content_blocker_settings();
}

}
