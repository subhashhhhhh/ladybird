/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <LibURL/Parser.h>
#include <LibWebView/StringConversionsMacOS.h>
#include <UI/SwiftUI/Engine/BrowserData.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/View.h>

#import "LBTabInternal.h"
#import "LadybirdBridge.h"

using Ladybird::BookmarkItem;
using Ladybird::BookmarkStore;
using Ladybird::BrowserData;

static BookmarkStore* store()
{
    auto* data = BrowserData::the();
    return data ? &data->bookmark_store() : nullptr;
}

static NSString* ns_string(StringView string)
{
    return [[NSString alloc] initWithBytes:string.characters_without_null_termination() length:string.length() encoding:NSUTF8StringEncoding] ?: @"";
}

static Optional<String> optional_string(NSString* _Nullable string)
{
    if (!string || string.length == 0)
        return {};
    return MUST(String::from_utf8(StringView { string.UTF8String, strlen(string.UTF8String) }));
}

static Optional<URL::URL> url_from_ns_url(NSURL* url)
{
    if (!url)
        return {};
    auto const* string = url.absoluteString.UTF8String;
    return URL::Parser::basic_parse(StringView { string, strlen(string) });
}

@interface LBBookmarkItem ()
- (instancetype)initWithItem:(BookmarkItem const&)item;
@end

@implementation LBBookmarkItem

- (instancetype)initWithItem:(BookmarkItem const&)item
{
    if (!(self = [super init]))
        return nil;
    _identifier = ns_string(item.id);
    _isFolder = item.is_folder();
    if (item.is_folder()) {
        auto const& folder = item.folder();
        _title = folder.title.has_value() ? ns_string(*folder.title) : nil;
        auto* children = [NSMutableArray array];
        for (auto const& child : folder.children)
            [children addObject:[[LBBookmarkItem alloc] initWithItem:child]];
        _children = children;
        _displayTitle = _title.length ? _title : @"Untitled";
    } else {
        auto const& bookmark = item.bookmark();
        _title = bookmark.title.has_value() ? ns_string(*bookmark.title) : nil;
        _url = [NSURL URLWithString:ns_string(bookmark.url.serialize())];
        _children = @[];
        _displayTitle = _title.length ? _title : ns_string(bookmark.url.serialize());
        if (bookmark.favicon_hash.has_value()) {
            if (auto* bookmarks = store()) {
                if (auto png = bookmarks->favicon_png(*bookmark.favicon_hash); png.has_value())
                    _favicon = [[NSImage alloc] initWithData:[NSData dataWithBytes:png->data() length:png->size()]];
            }
        }
    }
    return self;
}

@end

// Tells the Swift side of each change to the store.
class LBBookmarkStoreObserver final : public Ladybird::BookmarkStoreObserver {
public:
    AK_ALLOC_WITH_KMALLOC;

    explicit LBBookmarkStoreObserver(BookmarkStore& store)
        : BookmarkStoreObserver(store)
    {
    }

    virtual void bookmarks_changed() override;
};

static void (^s_on_change)(void);
static __weak id<LBBookmarksPageDelegate> s_page_delegate;
static OwnPtr<LBBookmarkStoreObserver> s_observer;

void LBBookmarkStoreObserver::bookmarks_changed()
{
    if (s_on_change)
        s_on_change();
}

static Optional<String const&> folder_id(Optional<String> const& folder)
{
    if (!folder.has_value())
        return {};
    return *folder;
}

@implementation LBBookmarks

+ (NSArray<LBBookmarkItem*>*)rootItems
{
    auto* bookmarks = store();
    if (!bookmarks)
        return @[];
    auto* items = [NSMutableArray array];
    for (auto const& item : bookmarks->root_items())
        [items addObject:[[LBBookmarkItem alloc] initWithItem:item]];
    return items;
}

+ (nullable LBBookmarkItem*)itemWithID:(NSString*)identifier
{
    auto* bookmarks = store();
    if (!bookmarks)
        return nil;
    auto item = bookmarks->find_item_by_id(StringView { identifier.UTF8String, strlen(identifier.UTF8String) });
    return item.has_value() ? [[LBBookmarkItem alloc] initWithItem:*item] : nil;
}

+ (nullable LBBookmarkItem*)bookmarkForURL:(NSURL*)url
{
    auto* bookmarks = store();
    auto parsed = url_from_ns_url(url);
    if (!bookmarks || !parsed.has_value())
        return nil;
    auto item = bookmarks->find_bookmark_by_url(*parsed);
    return item.has_value() ? [[LBBookmarkItem alloc] initWithItem:*item] : nil;
}

+ (BOOL)isBookmarked:(NSURL*)url
{
    auto* bookmarks = store();
    auto parsed = url_from_ns_url(url);
    return bookmarks && parsed.has_value() && bookmarks->is_bookmarked(*parsed);
}

+ (void)addBookmarkForTab:(LBTab*)tab title:(nullable NSString*)title inFolder:(nullable NSString*)folderID
{
    auto* bookmarks = store();
    auto* view = tab.engineView;
    if (!bookmarks || !view)
        return;
    Optional<String> favicon_hash;
    // NB: The site's own /favicon.ico is only a stand-in, which the page's own icon replaces once one is seen.
    bool favicon_is_site_fallback = false;
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected(); hub && !view->is_private()) {
        favicon_hash = hub->favicon_hash(view->view_id());
        favicon_is_site_fallback = favicon_hash.has_value() && hub->favicon_is_root(view->view_id());
    }
    auto folder = optional_string(folderID);
    bookmarks->add_bookmark(view->state().url, optional_string(title), move(favicon_hash), folder_id(folder), favicon_is_site_fallback);
}

+ (void)addBookmarkWithURL:(NSURL*)url title:(nullable NSString*)title inFolder:(nullable NSString*)folderID
{
    auto* bookmarks = store();
    auto parsed = url_from_ns_url(url);
    if (!bookmarks || !parsed.has_value())
        return;
    auto folder = optional_string(folderID);
    bookmarks->add_bookmark(parsed.release_value(), optional_string(title), {}, folder_id(folder));
}

+ (NSString*)addFolderWithTitle:(nullable NSString*)title inFolder:(nullable NSString*)folderID
{
    auto* bookmarks = store();
    if (!bookmarks)
        return @"";
    auto folder = optional_string(folderID);
    return ns_string(bookmarks->add_folder(optional_string(title), folder_id(folder)));
}

+ (void)editBookmark:(NSString*)identifier url:(NSURL*)url title:(nullable NSString*)title
{
    auto* bookmarks = store();
    auto parsed = url_from_ns_url(url);
    if (!bookmarks || !parsed.has_value())
        return;
    // NB: A bookmark keeps its favicon unless its address changes; then it has none until that page is seen, as from
    //     the Qt frontend's bookmark popover.
    bookmarks->edit_bookmark(StringView { identifier.UTF8String, strlen(identifier.UTF8String) }, parsed.release_value(), optional_string(title), {});
}

+ (void)editFolder:(NSString*)identifier title:(nullable NSString*)title
{
    if (auto* bookmarks = store())
        bookmarks->edit_folder(StringView { identifier.UTF8String, strlen(identifier.UTF8String) }, optional_string(title));
}

+ (void)moveItem:(NSString*)identifier toFolder:(nullable NSString*)folderID atIndex:(NSInteger)index
{
    auto* bookmarks = store();
    if (!bookmarks || index < 0)
        return;
    auto folder = optional_string(folderID);
    bookmarks->move_item(StringView { identifier.UTF8String, strlen(identifier.UTF8String) }, folder_id(folder), static_cast<size_t>(index));
}

+ (void)removeItem:(NSString*)identifier
{
    if (auto* bookmarks = store())
        bookmarks->remove_item(StringView { identifier.UTF8String, strlen(identifier.UTF8String) });
}

static NSString* parent_folder_id(Vector<BookmarkItem> const& items, StringView id, NSString* parent)
{
    for (auto const& item : items) {
        if (item.id == id)
            return parent ?: @"";
        if (item.is_folder()) {
            if (auto* found = parent_folder_id(item.folder().children, id, ns_string(item.id)))
                return found;
        }
    }
    return nil;
}

+ (nullable NSString*)parentFolderIDOfItem:(NSString*)identifier
{
    auto* bookmarks = store();
    if (!bookmarks)
        return nil;
    auto* parent = parent_folder_id(bookmarks->root_items(), StringView { identifier.UTF8String, strlen(identifier.UTF8String) }, nil);
    return parent.length ? parent : nil;
}

+ (void (^)(void))onChange
{
    return s_on_change;
}

+ (void)setOnChange:(void (^)(void))onChange
{
    s_on_change = [onChange copy];
    if (!s_observer) {
        if (auto* bookmarks = store())
            s_observer = make<LBBookmarkStoreObserver>(*bookmarks);
    }
}

+ (id<LBBookmarksPageDelegate>)pageDelegate
{
    return s_page_delegate;
}

+ (void)setPageDelegate:(id<LBBookmarksPageDelegate>)pageDelegate
{
    s_page_delegate = pageDelegate;
}

@end
