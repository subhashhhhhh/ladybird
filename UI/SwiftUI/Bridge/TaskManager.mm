/*
 * Copyright (c) 2026-present, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/HashMap.h>
#include <AK/QuickSort.h>
#include <LibURL/URL.h>
#include <LibWebView/ProcessManager.h>
#include <LibWebView/ProcessSnapshot.h>
#include <LibWebView/StringConversionsMacOS.h>
#include <UI/SwiftUI/Engine/HubConnection.h>

#import "LadybirdBridge.h"

// The Task Manager (LAD-45), as the Qt frontend's ProcessManagerWindow lists the processes.

@interface LBTaskRow ()
@property (readwrite, copy) NSString* identifier;
@property (readwrite) LBTaskRowKind kind;
@property (readwrite, copy) NSString* name;
@property (readwrite, copy, nullable) NSString* note;
@property (readwrite) BOOL hasUsage;
@property (readwrite) double cpuPercent;
@property (readwrite) uint64_t memoryBytes;
@property (readwrite) int pid;
@property (readwrite) uint64_t childID;
@property (readwrite) BOOL canEnd;
@property (readwrite, copy, nullable) NSArray<LBTaskRow*>* children;
@end

@implementation LBTaskRow
@end

@interface LBTaskManagerSnapshot ()
@property (readwrite, copy) NSArray<LBTaskRow*>* rows;
@property (readwrite) double totalCPUPercent;
@property (readwrite) uint64_t totalMemoryBytes;
@property (readwrite) NSInteger siteCount;
@property (readwrite) NSInteger processCount;
@end

@implementation LBTaskManagerSnapshot
@end

// The site a page's process is listed under: its registrable domain, so that www.example.com and example.com go
// together, as the processes are isolated by site.
static NSString* site_label(URL::URL const& url)
{
    if (url == URL::about_blank())
        return nil;
    if (url.host().has_value()) {
        if (auto domain = url.host()->registrable_domain(); domain.has_value())
            return WebView::string_to_ns_string(*domain);
        auto host = url.serialized_host();
        if (!host.is_empty())
            return WebView::string_to_ns_string(host);
    }
    if (url.scheme() == "file"sv && !url.basename().is_empty())
        return WebView::string_to_ns_string(url.basename());
    return [WebView::string_to_ns_string(url.scheme()) stringByAppendingString:@":"];
}

static bool is_browser_process(WebView::ProcessType type)
{
    return first_is_one_of(type, WebView::ProcessType::Browser, WebView::ProcessType::UI, WebView::ProcessType::Hub);
}

static NSString* count_text(size_t count, NSString* one, NSString* many)
{
    return count == 1 ? [NSString stringWithFormat:@"1 %@", one] : [NSString stringWithFormat:@"%zu %@", count, many];
}

static LBTaskRow* process_row(WebView::ProcessSnapshot const& process, bool is_ungrouped)
{
    auto* row = [LBTaskRow new];
    row.identifier = [NSString stringWithFormat:@"process-%llu", process.child_id];
    row.kind = LBTaskRowKindProcess;
    NSString* name = WebView::string_to_ns_string(WebView::process_name_from_type(process.type));
    if (is_ungrouped) {
        if (process.title.has_value() && process.type != WebView::ProcessType::WebContent)
            name = [NSString stringWithFormat:@"%@ — %@", name, WebView::utf16_string_to_ns_string(*process.title)];
        if (process.is_private == WebView::IsPrivate::Yes)
            name = [NSString stringWithFormat:@"%@ (Private)", name];
    }
    row.name = name;
    row.hasUsage = YES;
    row.cpuPercent = process.cpu_percent;
    row.memoryBytes = process.memory_usage_bytes;
    row.pid = process.pid;
    row.childID = process.child_id;
    row.canEnd = !is_browser_process(process.type);

    auto* children = [NSMutableArray array];
    size_t index = 0;
    for (auto const& tab : process.tabs) {
        auto* tab_row = [LBTaskRow new];
        tab_row.identifier = [NSString stringWithFormat:@"tab-%llu-%zu", process.child_id, index++];
        tab_row.kind = LBTaskRowKindPage;
        tab_row.name = tab.title.is_empty() ? @"Untitled" : WebView::utf16_string_to_ns_string(tab.title);
        [children addObject:tab_row];
    }
    size_t sandboxed = 0;
    for (auto const& frame : process.frames) {
        auto* frame_row = [LBTaskRow new];
        frame_row.identifier = [NSString stringWithFormat:@"frame-%llu-%zu", process.child_id, index++];
        frame_row.kind = LBTaskRowKindPage;
        frame_row.name = site_label(frame.url) ?: WebView::string_to_ns_string(frame.url.serialize_for_display());
        if (frame.is_sandboxed) {
            frame_row.note = @"Sandboxed";
            ++sandboxed;
        }
        [children addObject:frame_row];
    }
    if (auto frames = process.frames.size(); frames > 0) {
        if (sandboxed == frames)
            row.note = count_text(frames, @"sandboxed frame", @"sandboxed frames");
        else if (sandboxed > 0)
            row.note = [NSString stringWithFormat:@"%zu frames, %zu sandboxed", frames, sandboxed];
        else
            row.note = count_text(frames, @"frame", @"frames");
    }
    row.children = children.count ? children : nil;
    return row;
}

static LBTaskRow* group_row(NSString* name)
{
    auto* row = [LBTaskRow new];
    row.identifier = [@"group-" stringByAppendingString:name];
    row.kind = LBTaskRowKindGroup;
    row.name = name;
    return row;
}

static void sort_by_memory(NSMutableArray<LBTaskRow*>* rows)
{
    [rows sortUsingComparator:^NSComparisonResult(LBTaskRow* a, LBTaskRow* b) {
        if (a.memoryBytes != b.memoryBytes)
            return a.memoryBytes > b.memoryBytes ? NSOrderedAscending : NSOrderedDescending;
        return [a.name localizedStandardCompare:b.name];
    }];
}

@implementation LBHub (TaskManager)

+ (nullable LBTaskManagerSnapshot*)taskManagerSnapshot
{
    auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return nil;
    auto result = hub->try_process_snapshots();
    if (result.is_error())
        return nil;
    auto processes = result.release_value();

    HashMap<u64, WebView::ProcessSnapshot const*> by_child_id;
    for (auto const& process : processes)
        by_child_id.set(process.child_id, &process);

    auto is_spare = [](WebView::ProcessSnapshot const& process) {
        return process.type == WebView::ProcessType::WebContent && process.title.has_value() && *process.title == "(spare)"_utf16;
    };
    // A page's process, and a request server or image decoder bound to a site, belong to that site.
    auto site_of = [](WebView::ProcessSnapshot const& process) -> NSString* {
        if (!first_is_one_of(process.type, WebView::ProcessType::WebContent, WebView::ProcessType::RequestServer, WebView::ProcessType::ImageDecoder) || !process.site_url.has_value())
            return nil;
        return site_label(*process.site_url);
    };
    // A process that works for another goes where that one does.
    auto section_process = [&](WebView::ProcessSnapshot const& process) -> WebView::ProcessSnapshot const& {
        auto const* section = &process;
        for (size_t depth = 0; depth < processes.size() && section->owner_child_id.has_value() && !site_of(*section); ++depth) {
            auto owner = by_child_id.get(*section->owner_child_id);
            if (!owner.has_value())
                break;
            section = *owner;
        }
        return *section;
    };

    auto* snapshot = [LBTaskManagerSnapshot new];
    auto* browser_rows = [NSMutableArray<LBTaskRow*> array];
    auto* own_rows = [NSMutableArray<LBTaskRow*> array];
    auto* spare_rows = [NSMutableArray<LBTaskRow*> array];
    auto* sites = [NSMutableDictionary<NSString*, LBTaskRow*> dictionary];
    auto* site_children = [NSMutableDictionary<NSString*, NSMutableArray<LBTaskRow*>*> dictionary];
    auto* site_tab_counts = [NSMutableDictionary<NSString*, NSNumber*> dictionary];
    double total_cpu = 0;
    u64 total_memory = 0;

    for (auto const& process : processes) {
        total_cpu += process.cpu_percent;
        total_memory += process.memory_usage_bytes;
        auto const& section = section_process(process);
        if (is_spare(section)) {
            [spare_rows addObject:process_row(process, true)];
            continue;
        }
        NSString* site = site_of(section);
        if (!site) {
            auto* row = process_row(process, true);
            if (process.type == WebView::ProcessType::UI)
                [browser_rows insertObject:row atIndex:0];
            else if (is_browser_process(process.type))
                [browser_rows addObject:row];
            else
                [own_rows addObject:row];
            continue;
        }
        auto is_private = process.is_private == WebView::IsPrivate::Yes;
        auto* key = [(is_private ? @"private:" : @"regular:") stringByAppendingString:site];
        auto* site_row = sites[key];
        if (!site_row) {
            site_row = [LBTaskRow new];
            site_row.identifier = [@"site-" stringByAppendingString:key];
            site_row.kind = LBTaskRowKindSite;
            site_row.name = is_private ? [NSString stringWithFormat:@"%@ (Private)", site] : site;
            site_row.hasUsage = YES;
            sites[key] = site_row;
            site_children[key] = [NSMutableArray array];
        }
        site_row.cpuPercent += process.cpu_percent;
        site_row.memoryBytes += process.memory_usage_bytes;
        site_tab_counts[key] = @(site_tab_counts[key].unsignedLongValue + process.tabs.size());
        [site_children[key] addObject:process_row(process, false)];
    }

    auto* rows = [NSMutableArray<LBTaskRow*> array];
    [rows addObjectsFromArray:browser_rows];
    sort_by_memory(own_rows);
    [rows addObjectsFromArray:own_rows];
    if (sites.count) {
        [rows addObject:group_row(@"Sites")];
        auto* site_rows = [NSMutableArray<LBTaskRow*> array];
        for (NSString* key in sites) {
            auto* site_row = sites[key];
            sort_by_memory(site_children[key]);
            site_row.children = site_children[key];
            if (auto tabs = site_tab_counts[key].unsignedLongValue; tabs > 0)
                site_row.note = count_text(tabs, @"tab", @"tabs");
            [site_rows addObject:site_row];
        }
        sort_by_memory(site_rows);
        [rows addObjectsFromArray:site_rows];
    }
    if (spare_rows.count) {
        [rows addObject:group_row(@"Spare")];
        [rows addObjectsFromArray:spare_rows];
    }

    snapshot.rows = rows;
    snapshot.totalCPUPercent = total_cpu;
    snapshot.totalMemoryBytes = total_memory;
    snapshot.siteCount = sites.count;
    snapshot.processCount = processes.size();
    return snapshot;
}

+ (BOOL)endProcessWithChildID:(uint64_t)childID
{
    auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    if (!hub)
        return NO;
    auto result = hub->try_terminate_process(childID);
    return !result.is_error() && result.value();
}

+ (void)toggleDevTools
{
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected())
        hub->async_toggle_devtools_enabled();
}

@end
