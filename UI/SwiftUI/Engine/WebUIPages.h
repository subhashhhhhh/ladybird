/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

#include <AK/Function.h>
#include <AK/HashMap.h>
#include <AK/JsonValue.h>
#include <AK/NonnullOwnPtr.h>
#include <AK/String.h>
#include <AK/Vector.h>
#include <Hub/HubClientEndpoint.h>
#include <LibWebView/FileDownloader.h>

namespace Ladybird {

// The Hub's downloads, as the app shows them: the downloads page, and the toolbar's downloads button. As the Qt
// frontend's RemoteDownloads.
class SwiftUIDownloads {
public:
    using Download = WebView::FileDownloader::Download;

    static SwiftUIDownloads& the();

    void set_downloads(ReadonlySpan<Hub::DownloadState>);
    void did_add(Hub::DownloadState const&);
    void did_update(Hub::DownloadState const&);
    void did_remove(u64 id, WebView::IsPrivate);

    Vector<Download> const& downloads() const { return m_downloads; }
    Vector<Download> downloads_of_session(WebView::IsPrivate) const;
    Optional<Download const&> download(u64 id) const;
    Vector<WebView::FileDownloader::SegmentProgress> segment_progress(u64 id) const { return m_segments.get(id).value_or({}); }

    void cancel_download(u64 id);
    void pause_download(u64 id);
    void resume_download(u64 id);
    // The UI opens a download itself, as only it sees the user ask for that.
    void open(u64 id);
    void show_in_finder(u64 id);
    void prune_inactive_downloads(WebView::IsPrivate);

    // Each change: for the pages that list downloads, and for the downloads button.
    using Observer = Function<void(Download const* changed, Optional<u64> removed_id, WebView::IsPrivate)>;
    u64 add_observer(Observer);
    void remove_observer(u64);

private:
    void notify(Download const* changed, Optional<u64> removed_id, WebView::IsPrivate);

    Vector<Download> m_downloads;
    HashMap<u64, Vector<WebView::FileDownloader::SegmentProgress>> m_segments;
    HashMap<u64, Observer> m_observers;
    u64 m_next_observer_id { 1 };
};

// A save panel for a download the user asked to choose a place for: the suggestion is an absolute path in the
// downloads folder, or a bare file name. Answers with the path chosen, or none if the user canceled.
void ask_user_for_download_path(ByteString const& suggestion, Function<void(Optional<ByteString>)>);
// A download the user didn't choose a place for has finished: "<name> saved to: <path>", with Show in Finder.
void display_download_confirmation(String const& download_name, ByteString const& path);

// One open page of the browser's own, such as about:history, which the page reaches through the Hub. As the Qt
// frontend's WebUIPage.
class WebUIPage {
public:
    AK_ALLOC_WITH_KMALLOC;

    virtual ~WebUIPage() = default;
    virtual void received_message(String const& name, JsonValue const& data) = 0;

protected:
    explicit WebUIPage(u64 web_ui_id)
        : m_web_ui_id(web_ui_id)
    {
    }

    u64 web_ui_id() const { return m_web_ui_id; }
    void send_message(String name, JsonValue data) const;
    // Whether the user clicked in the page just now. This uses up the click, so only one action follows from it.
    bool consume_user_activation() const;

private:
    u64 m_web_ui_id { 0 };
};

// The pages of the browser's own that the app answers (about:history, about:downloads), and those of them open.
class WebUIPages {
public:
    static WebUIPages& the();

    // Tells the Hub which pages the app answers. Once, after the Hub connects.
    void register_pages();

    void page_opened(u64 web_ui_id, String const& host, WebView::IsPrivate);
    void page_received_message(u64 web_ui_id, String const& name, JsonValue const& data);
    void page_closed(u64 web_ui_id);

private:
    using Factory = Function<NonnullOwnPtr<WebUIPage>(u64 web_ui_id, WebView::IsPrivate)>;
    void register_page(String host, String title, Factory);

    HashMap<String, Factory> m_factories;
    HashMap<u64, NonnullOwnPtr<WebUIPage>> m_pages;
};

}
