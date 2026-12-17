/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <AK/OwnPtr.h>
#include <AK/RefCounted.h>
#include <LibURL/Parser.h>
#include <LibWebView/StringConversionsMacOS.h>
#include <LibWebView/URL.h>
#include <LibWebView/ExternalURLHandler.h>
#include <LibWebView/Utilities.h>
#include <UI/Qt/ExternalURLHandler.h>
#include <UI/SwiftUI/Engine/HubConnection.h>
#include <UI/SwiftUI/Engine/View.h>

#import "LBTabInternal.h"
#import "PageContextMenu.h"
#import <UI/Qt/DictionaryLookup.h>
#import <IOKit/pwr_mgt/IOPMLib.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>

static NSURL* ns_url(URL::URL const& url)
{
    auto serialized = url.serialize();
    return [NSURL URLWithString:WebView::string_to_ns_string(serialized)];
}

// A bitmap as an NSImage, such as a favicon or a cursor, copying the bitmap's pixels in whatever layout the engine gave them.
NSImage* LBImageFromBitmap(Gfx::Bitmap const& bitmap)
{
    // NB: CoreGraphics declares the byte orders and alpha layouts as different enums, which are OR-ed into one value.
    auto layout = [](u32 byte_order, CGImageAlphaInfo alpha) { return static_cast<CGBitmapInfo>(byte_order) | static_cast<CGBitmapInfo>(alpha); };
    CGBitmapInfo info = 0;
    auto premultiplied = bitmap.alpha_type() == Gfx::AlphaType::Premultiplied;
    switch (bitmap.format()) {
    case Gfx::BitmapFormat::BGRA8888:
        info = layout(kCGBitmapByteOrder32Little, premultiplied ? kCGImageAlphaPremultipliedFirst : kCGImageAlphaFirst);
        break;
    case Gfx::BitmapFormat::BGRx8888:
        info = layout(kCGBitmapByteOrder32Little, kCGImageAlphaNoneSkipFirst);
        break;
    case Gfx::BitmapFormat::RGBA8888:
        info = layout(kCGBitmapByteOrder32Big, premultiplied ? kCGImageAlphaPremultipliedLast : kCGImageAlphaLast);
        break;
    case Gfx::BitmapFormat::RGBx8888:
        info = layout(kCGBitmapByteOrder32Big, kCGImageAlphaNoneSkipLast);
        break;
    case Gfx::BitmapFormat::Invalid:
        return nil;
    }

    auto* data = CFDataCreate(kCFAllocatorDefault, bitmap.scanline_u8(0), bitmap.size_in_bytes());
    auto* provider = CGDataProviderCreateWithCFData(data);
    auto* color_space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    auto* image = CGImageCreate(bitmap.width(), bitmap.height(), 8, 32, bitmap.pitch(), color_space, info, provider, nullptr, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(color_space);
    CGDataProviderRelease(provider);
    CFRelease(data);
    if (!image)
        return nil;

    auto* ns_image = [[NSImage alloc] initWithCGImage:image size:NSZeroSize];
    CGImageRelease(image);
    return ns_image;
}

// An answer to the page, which a block can share. It is given once; a second answer is dropped.
class RefCountedAnswer : public RefCounted<RefCountedAnswer> {
public:
    // An answer the UI never gave is the one given here, so that the page isn't stuck waiting: for beforeunload,
    // leaving the page, and for opening a link in another app, not opening it.
    explicit RefCountedAnswer(Function<void(bool)> answer, bool answer_if_never_given = true)
        : m_answer(move(answer))
        , m_answer_if_never_given(answer_if_never_given)
    {
    }
    ~RefCountedAnswer()
    {
        answer(m_answer_if_never_given);
    }
    void answer(bool leave)
    {
        if (auto answer = move(m_answer))
            answer(leave);
    }

private:
    Function<void(bool)> m_answer;
    bool m_answer_if_never_given { true };
};

@implementation LBWindowPlacement
@end

static LBWindowPlacement* placement_from_hints(Web::HTML::WebViewHints const& hints)
{
    auto* placement = [[LBWindowPlacement alloc] init];
    if (hints.screen_x.has_value())
        placement.x = @(hints.screen_x->value());
    if (hints.screen_y.has_value())
        placement.y = @(hints.screen_y->value());
    if (hints.width.has_value() && hints.width->value() > 0)
        placement.width = @(hints.width->value());
    if (hints.height.has_value() && hints.height->value() > 0)
        placement.height = @(hints.height->value());
    return placement;
}

@interface LBTab ()
- (nullable instancetype)initForNewViewPrivate:(BOOL)isPrivate container:(nullable NSString*)containerID;
- (nullable instancetype)initWithView:(OwnPtr<Ladybird::SwiftUIView>)view;
@end

static bool websites_prefer_dark()
{
    auto* appearance = NSApp.appearance ?: NSApp.effectiveAppearance;
    return [[appearance bestMatchFromAppearancesWithNames:@[ NSAppearanceNameAqua, NSAppearanceNameDarkAqua ]] isEqualToString:NSAppearanceNameDarkAqua];
}

@implementation LBSelectItem

- (instancetype)initWithKind:(LBSelectItemKind)kind itemID:(uint32_t)itemID label:(NSString*)label selected:(BOOL)selected disabled:(BOOL)disabled items:(NSArray<LBSelectItem*>*)items
{
    if (!(self = [super init]))
        return nil;
    _kind = kind;
    _itemID = itemID;
    _label = [label copy];
    _isSelected = selected;
    _isDisabled = disabled;
    _items = [items copy];
    return self;
}

@end

static LBSelectItem* select_item_from_option(Web::HTML::SelectItemOption const& option)
{
    return [[LBSelectItem alloc] initWithKind:LBSelectItemKindOption itemID:option.id label:WebView::utf16_string_to_ns_string(option.label) selected:option.selected disabled:option.disabled items:@[]];
}

static NSArray<LBSelectItem*>* select_items(Vector<Web::HTML::SelectItem> const& items)
{
    auto* result = [NSMutableArray<LBSelectItem*> arrayWithCapacity:items.size()];
    for (auto const& item : items) {
        item.visit(
            [&](Web::HTML::SelectItemOption const& option) {
                [result addObject:select_item_from_option(option)];
            },
            [&](Web::HTML::SelectItemOptionGroup const& group) {
                auto* options = [NSMutableArray<LBSelectItem*> arrayWithCapacity:group.items.size()];
                for (auto const& option : group.items)
                    [options addObject:select_item_from_option(option)];
                [result addObject:[[LBSelectItem alloc] initWithKind:LBSelectItemKindGroup itemID:0 label:WebView::utf16_string_to_ns_string(group.label) selected:NO disabled:NO items:options]];
            },
            [&](Web::HTML::SelectItemSeparator const&) {
                [result addObject:[[LBSelectItem alloc] initWithKind:LBSelectItemKindSeparator itemID:0 label:@"" selected:NO disabled:NO items:@[]]];
            },
            // NB: The suggestions of a <datalist> never reach a menu (SwiftUIHubConnection::view_request_select_dropdown).
            [&](Web::HTML::DataListSuggestion const&) {
            });
    }
    return result;
}

// The uniform type identifiers of what an <input type=file> accepts. A type macOS doesn't know is left out.
static NSArray<NSString*>* accepted_type_identifiers(Web::HTML::FileFilter const& filter)
{
    auto* result = [NSMutableArray<NSString*> array];
    for (auto const& type : filter.filters) {
        UTType* ut_type = type.visit(
            [](Web::HTML::FileFilter::FileType file_type) -> UTType* {
                switch (file_type) {
                case Web::HTML::FileFilter::FileType::Audio:
                    return UTTypeAudio;
                case Web::HTML::FileFilter::FileType::Image:
                    return UTTypeImage;
                case Web::HTML::FileFilter::FileType::Video:
                    return UTTypeMovie;
                }
                VERIFY_NOT_REACHED();
            },
            [](Web::HTML::FileFilter::MimeType const& mime_type) -> UTType* {
                return [UTType typeWithMIMEType:WebView::utf16_string_to_ns_string(mime_type.value)];
            },
            [](Web::HTML::FileFilter::Extension const& extension) -> UTType* {
                return [UTType typeWithFilenameExtension:WebView::utf16_string_to_ns_string(extension.value)];
            });
        if (ut_type && ![result containsObject:ut_type.identifier])
            [result addObject:ut_type.identifier];
    }
    return result;
}

// NB: WebView::ns_string_to_utf16_string() can't take an empty string, whose code units have no storage.
// The last context menu's items, for the tester's status line: "Back|Forward(off)|-|Copy".
static NSString* describe_context_menu(NSMenu* menu)
{
    auto* items = [NSMutableArray array];
    for (NSMenuItem* item in menu.itemArray) {
        if (item.isSeparatorItem)
            [items addObject:@"-"];
        else
            [items addObject:item.enabled ? item.title : [item.title stringByAppendingString:@"(off)"]];
    }
    return [items componentsJoinedByString:@"|"];
}

static Utf16String utf16_string_from_ns_string(NSString* string)
{
    if (string.length == 0)
        return {};
    return WebView::ns_string_to_utf16_string(string);
}

static Color color_from_ns_color(NSColor* color)
{
    auto* srgb = [color colorUsingColorSpace:NSColorSpace.sRGBColorSpace] ?: NSColor.blackColor;
    auto component = [](CGFloat value) { return static_cast<u8>(clamp(round(value * 255), 0.0, 255.0)); };
    return Color(component(srgb.redComponent), component(srgb.greenComponent), component(srgb.blueComponent));
}

// MARK: Permission prompts

@interface LBPermissionPrompt ()
- (instancetype)initWithRequest:(WebView::PermissionPromptRequest const&)request;
@end

@implementation LBPermissionPrompt

static NSString* requester_text(WebView::PermissionPromptRequest const& request)
{
    if (request.is_file)
        return @"This file";
    if (request.top_level_origin.is_opaque())
        return @"This page";
    auto* host = WebView::string_to_ns_string(request.top_level_origin.host().serialize());
    if (auto port = request.top_level_origin.port(); port.has_value())
        return [NSString stringWithFormat:@"%@:%u", host, *port];
    return host;
}

static NSString* feature_text(Web::Permissions::PermissionName name)
{
    switch (name) {
    case Web::Permissions::PermissionName::Camera:
        return @"use your camera";
    case Web::Permissions::PermissionName::Geolocation:
        return @"know your location";
    case Web::Permissions::PermissionName::Microphone:
        return @"use your microphone";
    case Web::Permissions::PermissionName::Notifications:
        return @"send you notifications";
    }
    VERIFY_NOT_REACHED();
}

static NSString* feature_name(Web::Permissions::PermissionName name)
{
    switch (name) {
    case Web::Permissions::PermissionName::Camera:
        return @"camera";
    case Web::Permissions::PermissionName::Geolocation:
        return @"location";
    case Web::Permissions::PermissionName::Microphone:
        return @"microphone";
    case Web::Permissions::PermissionName::Notifications:
        return @"notifications";
    }
    VERIFY_NOT_REACHED();
}

- (instancetype)initWithRequest:(WebView::PermissionPromptRequest const&)request
{
    if (!(self = [super init]))
        return nil;
    _feature = feature_name(request.name);
    _isSystemNotice = request.kind == WebView::PermissionPromptKind::SystemDeniedNotice;
    _title = _isSystemNotice
        ? [NSString stringWithFormat:@"Spinne can't %@", feature_text(request.name)]
        : [NSString stringWithFormat:@"%@ wants to %@", requester_text(request), feature_text(request.name)];
    if (_isSystemNotice)
        _detail = [NSString stringWithFormat:@"Your system's privacy settings don't let Spinne %@.", feature_text(request.name)];
    else if (request.show_os_hint)
        _detail = [NSString stringWithFormat:@"Your system will then ask you to let Spinne %@.", feature_text(request.name)];
    // A notification grant has no one-time form: one that lapsed while the site had no visible tab would end right when
    // a notification is wanted.
    _offersOneTimeGrant = request.name != Web::Permissions::PermissionName::Notifications;
    auto* names = [NSMutableArray array];
    _defaultDeviceIndex = -1;
    if (!_isSystemNotice && request.devices.size() > 1) {
        for (auto const& device : request.devices) {
            if (device.is_default)
                _defaultDeviceIndex = static_cast<NSInteger>(names.count);
            [names addObject:device.label.is_empty() ? @"Unnamed device" : WebView::string_to_ns_string(device.label)];
        }
        if (_defaultDeviceIndex < 0)
            _defaultDeviceIndex = 0;
    }
    _deviceNames = names;
    return self;
}

@end

@interface LBCompositorLayers ()
- (instancetype)initWithDescription:(Compositing::CompositorLayersDescription const&)description;
@end

@interface LBTranslationTarget ()
- (instancetype)initWithTarget:(Hub::TranslationTarget const&)target current:(Optional<String> const&)current;
@end

// "English" for "en-US", in English, as the Qt frontend names languages.
static NSString* language_display_name(String const& language)
{
    auto* code = WebView::string_to_ns_string(language);
    auto* primary = [code componentsSeparatedByString:@"-"].firstObject ?: code;
    auto* locale = [NSLocale localeWithLocaleIdentifier:@"en"];
    return [locale localizedStringForLanguageCode:primary] ?: primary;
}

@implementation LBTranslationTarget

- (instancetype)initWithTarget:(Hub::TranslationTarget const&)target current:(Optional<String> const&)current
{
    if (!(self = [super init]))
        return nil;
    auto* name = language_display_name(target.language);
    _translateTitle = [NSString stringWithFormat:@"Translate to %@", name];
    _canTranslate = !target.needs_download;
    _isCurrent = current.has_value() && WebView::is_same_language(*current, target.language);
    _isDownloading = target.downloading;
    if (target.needs_download || target.faster_after_download) {
        // "Download Dutch to Translate to English…" for a Dutch page, but "Download Italian to Translate…" for an
        // English one.
        NSString* names;
        NSString* to_target = @"";
        if (target.languages_to_download.is_empty()) {
            names = @"Languages";
            to_target = [NSString stringWithFormat:@" to %@", name];
        } else {
            auto* list = [NSMutableArray array];
            bool includes_target = false;
            for (auto const& language : target.languages_to_download) {
                [list addObject:language_display_name(language)];
                includes_target |= WebView::is_same_language(language, target.language);
            }
            names = [list componentsJoinedByString:@" and "];
            if (!includes_target)
                to_target = [NSString stringWithFormat:@" to %@", name];
        }
        auto* verb = target.downloading ? @"Downloading" : @"Download";
        auto* purpose = target.needs_download ? @"Translate" : @"Faster Translation";
        _downloadTitle = [NSString stringWithFormat:@"%@ %@ %@ %@%@…", verb, names, target.needs_download ? @"to" : @"for", purpose, to_target];
    }
    return self;
}

@end

@interface LBSitePermission ()
- (instancetype)initWithRow:(WebView::SitePermissionRow const&)row;
@end

@implementation LBSitePermission

- (instancetype)initWithRow:(WebView::SitePermissionRow const&)row
{
    if (!(self = [super init]))
        return nil;
    _feature = feature_name(row.name);
    _oneTimeGrantIsLive = row.one_time_grant_is_live;
    _decision = LBSitePermissionDecisionAsk;
    if (row.decision.has_value()) {
        switch (*row.decision) {
        case WebView::PermissionDecision::Allow:
            _decision = LBSitePermissionDecisionAllow;
            break;
        case WebView::PermissionDecision::AllowOnce:
            _decision = LBSitePermissionDecisionAllowOnce;
            break;
        case WebView::PermissionDecision::Block:
            _decision = LBSitePermissionDecisionBlock;
            break;
        }
    }
    return self;
}

@end

static Optional<Web::Permissions::PermissionName> permission_name_from_feature(NSString* feature)
{
    if ([feature isEqualToString:@"camera"])
        return Web::Permissions::PermissionName::Camera;
    if ([feature isEqualToString:@"microphone"])
        return Web::Permissions::PermissionName::Microphone;
    if ([feature isEqualToString:@"location"])
        return Web::Permissions::PermissionName::Geolocation;
    if ([feature isEqualToString:@"notifications"])
        return Web::Permissions::PermissionName::Notifications;
    return {};
}

struct PendingPermissionPrompt {
    WebView::PermissionPromptRequest request;
    Function<void(Web::Permissions::PromptOutcome)> on_outcome;
};

// MARK: Passkey prompts

static constexpr NSInteger shortest_security_key_pin = 4;
static uint64_t s_next_passkey_step_id = 1;

@interface LBPasskeyPrompt () {
@public
    LBPasskeyStep _step;
    uint64_t _stepID;
    NSString* _title;
    NSString* _body;
    NSArray<NSString*>* _options;
    NSArray<NSNumber*>* _optionKinds;
    NSInteger _separatedOptionIndex;
    BOOL _leavesKeyboardToPage;
    NSData* _qrCode;
    NSInteger _qrCodeSize;
    NSString* _phoneStatus;
    NSString* _pinFieldName;
    NSInteger _shortestPin;
    BOOL _asksForNewPin;
    NSString* _pinError;
    BOOL _isWaiting;
}
@end

@implementation LBPasskeyPrompt
- (instancetype)initWithStep:(LBPasskeyStep)step title:(NSString*)title body:(nullable NSString*)body
{
    if (!(self = [super init]))
        return nil;
    _step = step;
    _stepID = s_next_passkey_step_id++;
    _title = [title copy];
    _body = [body copy];
    _options = @[];
    _optionKinds = @[];
    _separatedOptionIndex = -1;
    return self;
}

// The same step, for a change within it.
- (LBPasskeyPrompt*)copyOfStep
{
    LBPasskeyPrompt* copy = [[LBPasskeyPrompt alloc] init];
    copy->_step = _step;
    copy->_stepID = _stepID;
    copy->_title = _title;
    copy->_body = _body;
    copy->_options = _options;
    copy->_optionKinds = _optionKinds;
    copy->_separatedOptionIndex = _separatedOptionIndex;
    copy->_leavesKeyboardToPage = _leavesKeyboardToPage;
    copy->_qrCode = _qrCode;
    copy->_qrCodeSize = _qrCodeSize;
    copy->_phoneStatus = _phoneStatus;
    copy->_pinFieldName = _pinFieldName;
    copy->_shortestPin = _shortestPin;
    copy->_asksForNewPin = _asksForNewPin;
    copy->_pinError = _pinError;
    copy->_isWaiting = _isWaiting;
    return copy;
}

- (LBPasskeyStep)step { return _step; }
- (uint64_t)stepID { return _stepID; }
- (NSString*)title { return _title; }
- (NSString*)body { return _body; }
- (NSArray<NSString*>*)options { return _options; }
- (NSArray<NSNumber*>*)optionKinds { return _optionKinds; }
- (NSInteger)separatedOptionIndex { return _separatedOptionIndex; }
- (BOOL)leavesKeyboardToPage { return _leavesKeyboardToPage; }
- (NSData*)qrCode { return _qrCode; }
- (NSInteger)qrCodeSize { return _qrCodeSize; }
- (NSString*)phoneStatus { return _phoneStatus; }
- (NSString*)pinFieldName { return _pinFieldName; }
- (NSInteger)shortestPin { return _shortestPin; }
- (BOOL)asksForNewPin { return _asksForNewPin; }
- (NSString*)pinError { return _pinError; }
- (BOOL)isWaiting { return _isWaiting; }
@end

static LBPasskeyPrompt* passkey_choice_prompt(WebView::PasskeyChoiceKind kind, NSString* site, Vector<Utf16String> const& options)
{
    if (options.is_empty()) {
        return [[LBPasskeyPrompt alloc] initWithStep:LBPasskeyStepChoice
                                               title:[NSString stringWithFormat:@"No passkey for %@", site]
                                                body:@"Passkeys from other browsers and from iCloud Keychain are not available in Spinne. Sign in another way, then create a passkey here."];
    }
    auto is_other_ways = kind == WebView::PasskeyChoiceKind::OtherWaysToSignIn || kind == WebView::PasskeyChoiceKind::OtherWaysToCreate || kind == WebView::PasskeyChoiceKind::PasskeysNotRead;
    auto is_for_new_passkey = kind == WebView::PasskeyChoiceKind::Authenticator || kind == WebView::PasskeyChoiceKind::OtherWaysToCreate;
    NSString* body = is_for_new_passkey ? @"Choose where to keep the passkey." : @"Choose a passkey to sign in with.";
    if (is_other_ways)
        body = @"Spinne could not confirm that it is you.";
    if (kind == WebView::PasskeyChoiceKind::PasskeysNotRead)
        body = @"Spinne could not read your passkeys from the keychain.";
    auto* prompt = [[LBPasskeyPrompt alloc] initWithStep:LBPasskeyStepChoice
                                                   title:[NSString stringWithFormat:is_for_new_passkey ? @"Create a passkey for %@" : @"Sign in to %@", site]
                                                    body:body];
    NSMutableArray<NSString*>* names = [NSMutableArray array];
    NSMutableArray<NSNumber*>* kinds = [NSMutableArray array];
    for (size_t index = 0; index < options.size(); ++index) {
        auto is_last = index + 1 == options.size();
        auto option_kind = LBPasskeyOptionKindAccount;
        if (is_for_new_passkey || is_other_ways)
            option_kind = index == 0 ? LBPasskeyOptionKindPasskey : LBPasskeyOptionKindSecurityKey;
        else if (kind == WebView::PasskeyChoiceKind::AccountOrSecurityKey && is_last)
            option_kind = LBPasskeyOptionKindSecurityKey;
        // The security key is another way to sign in than the passkeys above it.
        if (option_kind == LBPasskeyOptionKindSecurityKey && !is_for_new_passkey && !is_other_ways && prompt->_separatedOptionIndex < 0)
            prompt->_separatedOptionIndex = static_cast<NSInteger>(index);
        [names addObject:WebView::utf16_string_to_ns_string(options[index])];
        [kinds addObject:@(option_kind)];
    }
    prompt->_options = names;
    prompt->_optionKinds = kinds;
    prompt->_leavesKeyboardToPage = kind == WebView::PasskeyChoiceKind::AccountForFormControl;
    return prompt;
}

static Optional<NSInteger> qr_code_size(ByteBuffer const& modules)
{
    // NB: A QR code has from 21 to 177 modules on a side.
    for (NSInteger size = 21; size <= 177; size += 4) {
        if (modules.size() == static_cast<size_t>(size * size))
            return size;
    }
    return {};
}

static LBPasskeyPrompt* security_key_prompt(WebView::SecurityKeyPromptKind kind, NSString* site, ByteBuffer const& qr_code)
{
    auto size = qr_code_size(qr_code);
    auto* prompt = [[LBPasskeyPrompt alloc] initWithStep:LBPasskeyStepSecurityKey
                                                   title:[NSString stringWithFormat:kind == WebView::SecurityKeyPromptKind::SignIn ? @"Sign in to %@" : @"Create a passkey for %@", site]
                                                    body:size.has_value() ? @"Connect your security key and touch it, or use a phone or tablet." : @"Connect your security key and touch it."];
    if (size.has_value()) {
        prompt->_qrCode = [NSData dataWithBytes:qr_code.data() length:qr_code.size()];
        prompt->_qrCodeSize = *size;
    }
    return prompt;
}

static NSString* phone_status_text(WebView::PhonePromptState state)
{
    switch (state) {
    case WebView::PhonePromptState::ShowsQRCode:
        return nil;
    case WebView::PhonePromptState::BluetoothIsOff:
        return @"Turn on Bluetooth on this computer to use your phone.";
    case WebView::PhonePromptState::BluetoothIsNotAllowed:
        return @"Allow Spinne to use Bluetooth in the settings of this computer to use your phone.";
    case WebView::PhonePromptState::NoBluetooth:
        return @"This computer has no Bluetooth, so it cannot use your phone.";
    case WebView::PhonePromptState::Connecting:
        return @"Connecting to your phone…";
    case WebView::PhonePromptState::WaitingForUser:
        return @"Continue on your phone.";
    }
    return nil;
}

static LBPasskeyPrompt* pin_prompt(WebView::PinPromptReason reason, NSString* site)
{
    NSString* title;
    NSString* body;
    NSString* field_name;
    NSInteger shortest = WebView::shortest_browser_pin;
    switch (reason) {
    case WebView::PinPromptReason::SecurityKeyRequired:
    case WebView::PinPromptReason::SecurityKeyWrong:
        title = @"Enter the PIN of your security key";
        body = [NSString stringWithFormat:@"Your security key needs its PIN for %@.", site];
        field_name = @"PIN of the security key";
        shortest = shortest_security_key_pin;
        break;
    case WebView::PinPromptReason::NewBrowserPin:
        title = @"Choose a PIN for your passkeys";
        body = [NSString stringWithFormat:@"Spinne asks for this PIN each time you use a passkey that it keeps. Use at least %zu characters. If you forget the PIN, those passkeys are lost.", WebView::shortest_browser_pin];
        field_name = @"New PIN for your passkeys";
        break;
    case WebView::PinPromptReason::BrowserPinRequired:
    case WebView::PinPromptReason::BrowserPinWrong:
        title = @"Enter the PIN of your passkeys";
        body = [NSString stringWithFormat:@"Spinne needs the PIN of your passkeys for %@.", site];
        field_name = @"PIN of your passkeys";
        break;
    }
    auto* prompt = [[LBPasskeyPrompt alloc] initWithStep:LBPasskeyStepPin title:title body:body];
    prompt->_pinFieldName = field_name;
    prompt->_shortestPin = shortest;
    prompt->_asksForNewPin = reason == WebView::PinPromptReason::NewBrowserPin;
    if (reason == WebView::PinPromptReason::BrowserPinWrong)
        prompt->_pinError = @"That PIN was not correct. Try again. If you forgot the PIN, remove your passkeys in Settings to choose a new one.";
    else if (reason == WebView::PinPromptReason::SecurityKeyWrong)
        prompt->_pinError = @"That PIN was not correct. Try again.";
    return prompt;
}

static LBPasskeyPrompt* passkey_message_prompt(WebView::PasskeyMessage message, NSString* site)
{
    NSString* title = @"";
    NSString* body = nil;
    switch (message) {
    case WebView::PasskeyMessage::SecurityKeyHasNoPasskey:
        title = [NSString stringWithFormat:@"No passkey for %@ on this security key", site];
        body = @"Sign in another way, or use the security key that has your passkey for this site.";
        break;
    case WebView::PasskeyMessage::SecurityKeyAlreadyHasPasskey:
        title = @"This security key already has your passkey";
        body = [NSString stringWithFormat:@"It has a passkey for your account on %@, so it needs no other.", site];
        break;
    case WebView::PasskeyMessage::SecurityKeyPinBlocked:
        title = @"This security key takes no more PINs";
        body = @"Remove the key and connect it again to try once more. After too many wrong PINs, a key must be reset before it works again.";
        break;
    case WebView::PasskeyMessage::SecurityKeyNotSupported:
        title = [NSString stringWithFormat:@"This security key cannot do what %@ asks for", site];
        break;
    case WebView::PasskeyMessage::PhoneHasNoPasskey:
        title = [NSString stringWithFormat:@"No passkey for %@ on this phone", site];
        body = @"Sign in another way, or use the device that has your passkey for this site.";
        break;
    case WebView::PasskeyMessage::PhoneAlreadyHasPasskey:
        title = @"This phone already has your passkey";
        body = [NSString stringWithFormat:@"It has a passkey for your account on %@, so it needs no other.", site];
        break;
    case WebView::PasskeyMessage::PhoneNotSupported:
        title = [NSString stringWithFormat:@"This phone cannot do what %@ asks for", site];
        break;
    }
    return [[LBPasskeyPrompt alloc] initWithStep:LBPasskeyStepMessage title:title body:body];
}

@interface LBBlockedResource ()
- (instancetype)initWithHost:(NSString*)host kind:(NSString*)kind;
@end

@implementation LBBlockedResource
- (instancetype)initWithHost:(NSString*)host kind:(NSString*)kind
{
    if (!(self = [super init]))
        return nil;
    _host = [host copy];
    _kind = [kind copy];
    return self;
}
@end

@implementation LBTab {
    NSString* _pointerLockHost;
    RefPtr<Gfx::Bitmap const> _screenshotFrame;
    NSString* _performanceStatsText;
    WebView::ContentBlockingSnapshot _contentBlocking;
    NSString* _performanceStatsNote;
    u64 _screenshotGeneration;
    // The sites' permission prompts, the first shown (LAD-35). Each is answered once.
    Vector<PendingPermissionPrompt> _permissionPrompts;
    // The passkey ceremony's step shown (LAD-36), and what answers it, as the Qt frontend's PasskeyPopover keeps them.
    LBPasskeyPrompt* _passkeyPrompt;
    Function<void(Optional<u32>)> _passkeyOnChoice;
    Function<void(Optional<String>)> _passkeyOnPin;
    Function<void()> _passkeyOnCancel;
    LBPermissionPrompt* _permissionPrompt;
    // What answers the page's request to read the clipboard, while it waits.
    Function<void(bool)> _pasteAnswer;
    // Keeps the display awake while the page holds a screen wake lock, as for a video; 0 while it doesn't.
    IOPMAssertionID _displaySleepAssertion;
    // What the page waits on the user for: a dialog, or one of its form controls' pickers. Each is answered once.
    Optional<LBPageDialogKind> _pendingDialog;
    BOOL _selectDropdownIsOpen;
    BOOL _filePickerIsOpen;
    BOOL _colorPickerIsOpen;
    BOOL _datePickerIsOpen;
    NSString* _contextMenuLog;
    OwnPtr<Ladybird::SwiftUIView> _view;
    __weak LBPageView* _pageView;
    int64_t _sessionTabID;
}

- (int64_t)sessionTabID
{
    return _sessionTabID;
}

- (void)setSessionTabID:(int64_t)sessionTabID
{
    _sessionTabID = sessionTabID;
}

- (nullable LBPageView*)pageView
{
    return _pageView;
}

- (void)setPageView:(nullable LBPageView*)pageView
{
    _pageView = pageView;
}

- (BOOL)isPrivate
{
    return _view && _view->is_private();
}

// NB: The Hub says which container a view is in, so that a tab it opened, as for a page or a notification, knows too.
- (nullable NSString*)containerID
{
    if (!_view || !_view->state().container_id.has_value())
        return nil;
    auto const& id = *_view->state().container_id;
    return [[NSString alloc] initWithBytes:id.bytes().data() length:id.bytes().size() encoding:NSUTF8StringEncoding];
}

- (BOOL)needsBeforeUnloadCheck
{
    return _view && _view->needs_beforeunload_check();
}

- (BOOL)hasDialog
{
    return _pendingDialog.has_value();
}

- (void)answerDialogAccepted:(BOOL)accepted text:(nullable NSString*)text
{
    auto kind = exchange(_pendingDialog, {});
    if (!kind.has_value() || !_view)
        return;
    switch (*kind) {
    case LBPageDialogKindAlert:
        _view->alert_closed();
        break;
    case LBPageDialogKindConfirm:
        _view->confirm_closed(accepted);
        break;
    case LBPageDialogKindPrompt:
        _view->prompt_closed(accepted ? Optional<Utf16String> { utf16_string_from_ns_string(text) } : Optional<Utf16String> {});
        break;
    }
}

- (void)showDialog:(LBPageDialogKind)kind message:(Utf16String const&)message defaultText:(Optional<Utf16String> const&)defaultText
{
    _pendingDialog = kind;
    if (!self.onDialogRequest) {
        [self answerDialogAccepted:NO text:nil];
        return;
    }
    self.onDialogRequest(kind, WebView::utf16_string_to_ns_string(message), defaultText.has_value() ? WebView::utf16_string_to_ns_string(*defaultText) : nil);
}

- (void)closeSelectDropdownWithItemID:(int64_t)itemID
{
    if (!exchange(_selectDropdownIsOpen, NO) || !_view)
        return;
    _view->select_dropdown_closed(itemID >= 0 ? Optional<u32> { static_cast<u32>(itemID) } : Optional<u32> {});
}

- (void)closeFilePickerWithPaths:(NSArray<NSString*>*)paths
{
    if (!exchange(_filePickerIsOpen, NO) || !_view)
        return;
    Vector<Web::HTML::SelectedFile> files;
    for (NSString* path in paths) {
        auto file = WebView::create_selected_file(ByteString(path.fileSystemRepresentation));
        if (file.is_error()) {
            dbgln("SwiftUI: Could not read the file {} that the user picked: {}", path.UTF8String, file.error());
            continue;
        }
        files.append(file.release_value());
    }
    _view->file_picker_closed(move(files));
}

- (void)updateColorPicker:(nullable NSColor*)color closed:(BOOL)closed
{
    if (!_colorPickerIsOpen || !_view)
        return;
    if (closed)
        _colorPickerIsOpen = NO;
    _view->color_picker_update(color ? Optional<Color> { color_from_ns_color(color) } : Optional<Color> {}, closed ? Web::HTML::ColorPickerUpdateState::Closed : Web::HTML::ColorPickerUpdateState::Update);
}

- (void)closeDatePickerWithValue:(nullable NSString*)value
{
    if (!exchange(_datePickerIsOpen, NO) || !_view)
        return;
    _view->date_picker_closed(value ? Optional<Utf16String> { utf16_string_from_ns_string(value) } : Optional<Utf16String> {});
}

- (void)requestClosePreflight:(void (^)(BOOL mayClose))completion
{
    if (!_view) {
        completion(YES);
        return;
    }
    _view->request_close_preflight([completion](bool may_close) {
        completion(may_close);
    });
}

+ (nullable LBTab*)openTab
{
    return [[LBTab alloc] initForNewViewPrivate:NO container:nil];
}

+ (nullable LBTab*)openPrivateTab:(BOOL)isPrivate
{
    return [[LBTab alloc] initForNewViewPrivate:isPrivate container:nil];
}

+ (void)deleteContainer:(NSString*)containerID
{
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected())
        hub->async_delete_container(MUST(String::from_utf8(StringView { containerID.UTF8String, strlen(containerID.UTF8String) })));
}

+ (nullable LBTab*)openPrivateTab:(BOOL)isPrivate container:(nullable NSString*)containerID
{
    return [[LBTab alloc] initForNewViewPrivate:isPrivate container:containerID];
}

+ (nullable LBTab*)tabAdoptingViewID:(uint64_t)viewID isPrivate:(BOOL)isPrivate
{
    auto view = Ladybird::SwiftUIView::adopt(viewID, websites_prefer_dark(), isPrivate);
    if (view.is_error()) {
        dbgln("SwiftUI: Could not take on view {}: {}", viewID, view.error());
        return nil;
    }
    return [[LBTab alloc] initWithView:view.release_value()];
}

- (nullable instancetype)initForNewViewPrivate:(BOOL)isPrivate container:(nullable NSString*)containerID
{
    auto* screen = [NSScreen mainScreen];
    auto dark = websites_prefer_dark();

    Ladybird::SwiftUIView::DisplayMetadata metadata;
    metadata.device_pixel_ratio = screen ? screen.backingScaleFactor : 2;
    metadata.maximum_frames_per_second = screen ? screen.maximumFramesPerSecond : 60;
    if (screen)
        metadata.display_id = [screen.deviceDescription[@"NSScreenNumber"] unsignedLongLongValue];
    metadata.websites_prefer_dark = dark;
    metadata.is_private = isPrivate;
    if (containerID)
        metadata.container_id = MUST(String::from_utf8(StringView { containerID.UTF8String, strlen(containerID.UTF8String) }));

    auto view = Ladybird::SwiftUIView::create(metadata);
    if (view.is_error()) {
        dbgln("SwiftUI: Could not open a tab: {}", view.error());
        return nil;
    }
    return [self initWithView:view.release_value()];
}

- (nullable instancetype)initWithView:(OwnPtr<Ladybird::SwiftUIView>)view
{
    if (!(self = [super init]))
        return nil;
    _view = move(view);
    // NB: A tab is hidden until a page view shows it.
    _view->set_visible(false);
    _view->set_current_tab_of_window(false);

    __weak LBTab* weak_self = self;
    _view->on_change = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onChange)
            strong_self.onChange();
    };
    _view->on_activate_tab = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onActivateRequest)
            strong_self.onActivateRequest();
    };
    _view->on_close_request = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onCloseRequest)
            strong_self.onCloseRequest();
    };
    _view->on_session_history_changed = [weak_self](WebView::SessionHistorySnapshot history, URL::URL url) {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self->_sessionTabID != 0)
            LBSessionTabHistoryChanged(strong_self->_sessionTabID, move(history), move(url));
    };
    _view->on_request_before_unload = [weak_self](Function<void(bool)> answer) {
        LBTab* strong_self = weak_self;
        if (!strong_self || !strong_self.onBeforeUnloadRequest) {
            answer(true);
            return;
        }
        // NB: The block can be copied, but a Function can't, so it is shared.
        auto shared_answer = make_ref_counted<RefCountedAnswer>(move(answer));
        strong_self.onBeforeUnloadRequest(^(BOOL leave) {
            shared_answer->answer(leave);
        });
    };
    _view->on_request_alert = [weak_self](Utf16String const& message) {
        [weak_self showDialog:LBPageDialogKindAlert message:message defaultText:{}];
    };
    _view->on_request_confirm = [weak_self](Utf16String const& message) {
        [weak_self showDialog:LBPageDialogKindConfirm message:message defaultText:{}];
    };
    _view->on_request_prompt = [weak_self](Utf16String const& message, Utf16String const& default_value) {
        [weak_self showDialog:LBPageDialogKindPrompt message:message defaultText:default_value];
    };
    _view->on_request_set_prompt_text = [weak_self](Utf16String const& text) {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onDialogTextChange)
            strong_self.onDialogTextChange(WebView::utf16_string_to_ns_string(text));
    };
    _view->on_request_accept_dialog = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onDialogAcceptRequest)
            strong_self.onDialogAcceptRequest();
        else
            [strong_self answerDialogAccepted:YES text:nil];
    };
    _view->on_request_dismiss_dialog = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onDialogDismissRequest)
            strong_self.onDialogDismissRequest();
        else
            [strong_self answerDialogAccepted:NO text:nil];
    };
    _view->on_before_browser_initiated_navigation = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onBrowserInitiatedNavigation)
            strong_self.onBrowserInitiatedNavigation();
    };
    _view->on_request_select_dropdown = [weak_self](Gfx::IntPoint content_position, i32 minimum_width, Vector<Web::HTML::SelectItem> items) {
        LBTab* strong_self = weak_self;
        if (!strong_self)
            return;
        strong_self->_selectDropdownIsOpen = YES;
        if (!strong_self.onSelectDropdownRequest) {
            [strong_self closeSelectDropdownWithItemID:-1];
            return;
        }
        auto scale = strong_self->_view ? strong_self->_view->device_pixel_ratio() : 1;
        if (scale <= 0)
            scale = 1;
        strong_self.onSelectDropdownRequest(NSMakePoint(content_position.x() / scale, content_position.y() / scale), minimum_width / scale, select_items(items));
    };
    _view->on_close_select_dropdown = [weak_self] {
        LBTab* strong_self = weak_self;
        if (!strong_self || !exchange(strong_self->_selectDropdownIsOpen, NO))
            return;
        if (strong_self.onSelectDropdownClosedByPage)
            strong_self.onSelectDropdownClosedByPage();
    };
    _view->on_request_file_picker = [weak_self](Web::HTML::FileFilter const& accepted_file_types, Web::HTML::AllowMultipleFiles allow_multiple_files) {
        LBTab* strong_self = weak_self;
        if (!strong_self)
            return;
        strong_self->_filePickerIsOpen = YES;
        if (!strong_self.onFilePickerRequest) {
            [strong_self closeFilePickerWithPaths:@[]];
            return;
        }
        strong_self.onFilePickerRequest(allow_multiple_files == Web::HTML::AllowMultipleFiles::Yes, accepted_type_identifiers(accepted_file_types));
    };
    _view->on_request_color_picker = [weak_self](Color current_color) {
        LBTab* strong_self = weak_self;
        if (!strong_self)
            return;
        strong_self->_colorPickerIsOpen = YES;
        if (!strong_self.onColorPickerRequest) {
            [strong_self updateColorPicker:nil closed:YES];
            return;
        }
        strong_self.onColorPickerRequest([NSColor colorWithSRGBRed:current_color.red() / 255.0 green:current_color.green() / 255.0 blue:current_color.blue() / 255.0 alpha:1]);
    };
    _view->on_request_date_picker = [weak_self](Utf16String const& input_type, Utf16String const& value, Utf16String const& minimum, Utf16String const& maximum) {
        LBTab* strong_self = weak_self;
        if (!strong_self)
            return;
        // NB: The page asks again only after its picker closed, but an answer must still go to each request.
        if (strong_self->_datePickerIsOpen && strong_self->_view) {
            strong_self->_view->date_picker_closed({});
            return;
        }
        strong_self->_datePickerIsOpen = YES;
        if (!strong_self.onDatePickerRequest) {
            [strong_self closeDatePickerWithValue:nil];
            return;
        }
        strong_self.onDatePickerRequest(WebView::utf16_string_to_ns_string(input_type), WebView::utf16_string_to_ns_string(value), WebView::utf16_string_to_ns_string(minimum), WebView::utf16_string_to_ns_string(maximum));
    };
    _view->on_find_in_page_result = [weak_self](size_t current_match_index, Optional<size_t> total_match_count) {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onFindResult)
            strong_self.onFindResult(static_cast<NSInteger>(current_match_index), total_match_count.has_value() ? static_cast<NSInteger>(*total_match_count) : -1);
    };
    _view->on_submit_sign_in_form = [weak_self](URL::URL const& url, String const& username, String const& password) {
        LBTab* strong_self = weak_self;
        auto* ns_url = [NSURL URLWithString:WebView::string_to_ns_string(url.serialize())];
        if (strong_self && strong_self.onSubmitSignInForm && ns_url)
            strong_self.onSubmitSignInForm(ns_url, WebView::string_to_ns_string(username), WebView::string_to_ns_string(password));
    };
    _view->on_interact_with_sign_in_field = [weak_self](URL::URL const& url, Gfx::IntRect field_rect) {
        LBTab* strong_self = weak_self;
        auto* ns_url = [NSURL URLWithString:WebView::string_to_ns_string(url.serialize())];
        if (!strong_self || !strong_self.onInteractWithSignInField || !ns_url || !strong_self->_view)
            return;
        auto scale = strong_self->_view->device_pixel_ratio();
        strong_self.onInteractWithSignInField(ns_url, NSMakeRect(field_rect.x() / scale, field_rect.y() / scale, field_rect.width() / scale, field_rect.height() / scale));
    };
    _view->on_check_for_sign_in_form = [weak_self](bool shows_sign_in_form) {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onCheckForSignInForm)
            strong_self.onCheckForSignInForm(shows_sign_in_form);
    };
    _view->on_link_hover = [weak_self](URL::URL const& url) {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onLinkHover)
            strong_self.onLinkHover(WebView::string_to_ns_string(url.serialize()));
    };
    _view->on_request_paste_confirmation = [weak_self](Function<void(bool)> on_answer) {
        LBTab* strong_self = weak_self;
        if (!strong_self) {
            on_answer(false);
            return;
        }
        if ([NSUserDefaults.standardUserDefaults boolForKey:@"LadybirdLogWindows"])
            fprintf(stderr, "Windows: paste request received, one waiting already %d\n", static_cast<bool>(strong_self->_pasteAnswer));
        // NB: A request still waiting is refused, as only one card shows. The engine itself joins a second request of
        //     the same site to the one waiting, which then answers both, so such a second never comes here.
        if (strong_self->_pasteAnswer)
            strong_self->_pasteAnswer(false);
        strong_self->_pasteAnswer = move(on_answer);
        if (strong_self.onPasteRequestChange)
            strong_self.onPasteRequestChange();
    };
    _view->on_cancel_paste_confirmation = [weak_self] {
        LBTab* strong_self = weak_self;
        if (!strong_self || !strong_self->_pasteAnswer)
            return;
        strong_self->_pasteAnswer = nullptr;
        if (strong_self.onPasteRequestChange)
            strong_self.onPasteRequestChange();
    };
    _view->on_screen_wake_lock_state_changed = [weak_self](Web::ScreenWakeLockState state) {
        LBTab* strong_self = weak_self;
        if (strong_self)
            [strong_self setKeepsDisplayAwake:state == Web::ScreenWakeLockState::Acquired];
    };
    _view->on_show_validation_message = [weak_self](Gfx::IntPoint position, Utf16String const& message) {
        LBTab* strong_self = weak_self;
        if (!strong_self || !strong_self.onShowValidationMessage || !strong_self->_view)
            return;
        auto scale = strong_self->_view->device_pixel_ratio();
        strong_self.onShowValidationMessage(WebView::utf16_string_to_ns_string(message), NSMakePoint(position.x() / scale, position.y() / scale));
    };
    _view->on_link_unhover = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self.onLinkHover)
            strong_self.onLinkHover(nil);
    };
    _view->on_request_permission = [weak_self](WebView::PermissionPromptRequest const& request, Function<void(Web::Permissions::PromptOutcome)> on_outcome) {
        LBTab* strong_self = weak_self;
        if (!strong_self) {
            on_outcome(Web::Permissions::PromptOutcome::Dismissed);
            return;
        }
        strong_self->_permissionPrompts.append({ request, move(on_outcome) });
        if (strong_self->_permissionPrompts.size() == 1)
            [strong_self permissionPromptsDidChange];
    };
    _view->on_request_external_url_confirmation = [weak_self](URL::URL const& url, URL::Origin const& initiator_origin, String const& handler_name, Function<void(bool)> on_complete) {
        LBTab* strong_self = weak_self;
        if (!strong_self || !strong_self.onExternalURLConfirmationRequest) {
            on_complete(false);
            return;
        }
        auto* initiator = initiator_origin.is_opaque() ? @"This page" : WebView::string_to_ns_string(initiator_origin.serialize());
        auto* application = handler_name.is_empty() ? @"another application" : WebView::string_to_ns_string(handler_name);
        auto* title = handler_name.is_empty() ? @"Open external application?" : [NSString stringWithFormat:@"Open %@?", application];
        auto* message = [NSString stringWithFormat:@"%@ wants to open a %@ link with %@.", initiator, WebView::string_to_ns_string(url.scheme()), application];
        auto* open_title = handler_name.is_empty() ? @"Open" : [NSString stringWithFormat:@"Open %@", application];
        auto shared_answer = make_ref_counted<RefCountedAnswer>(move(on_complete), false);
        strong_self.onExternalURLConfirmationRequest(title, message, WebView::string_to_ns_string(url.serialize()), open_title, ^(BOOL accepted) {
            shared_answer->answer(accepted);
        });
    };
    _view->on_cancel_permission_prompt = [weak_self](WebView::PermissionPromptRequest const& request) {
        LBTab* strong_self = weak_self;
        if (!strong_self || strong_self->_permissionPrompts.is_empty())
            return;
        auto was_shown = strong_self->_permissionPrompts.first().request.is_same_request_as(request);
        strong_self->_permissionPrompts.remove_all_matching([&](auto const& pending) { return pending.request.is_same_request_as(request); });
        if (was_shown)
            [strong_self permissionPromptsDidChange];
    };
    _view->on_request_passkey_choice = [weak_self](WebView::PasskeyChoiceKind kind, String const& rp_id, Vector<Utf16String> const& options, Function<void(Optional<u32>)> on_choice) {
        LBTab* strong_self = weak_self;
        if (!strong_self) {
            on_choice({});
            return;
        }
        [strong_self beginPasskeyStep:passkey_choice_prompt(kind, WebView::string_to_ns_string(rp_id), options)];
        strong_self->_passkeyOnChoice = move(on_choice);
    };
    _view->on_request_security_key_prompt = [weak_self](WebView::SecurityKeyPromptKind kind, String const& rp_id, ByteBuffer const& qr_code, Function<void()> on_cancel) {
        LBTab* strong_self = weak_self;
        if (!strong_self) {
            on_cancel();
            return;
        }
        [strong_self beginPasskeyStep:security_key_prompt(kind, WebView::string_to_ns_string(rp_id), qr_code)];
        strong_self->_passkeyOnCancel = move(on_cancel);
    };
    _view->on_update_phone_prompt = [weak_self](WebView::PhonePromptState state) {
        LBTab* strong_self = weak_self;
        if (!strong_self || !strong_self->_passkeyPrompt || strong_self->_passkeyPrompt.step != LBPasskeyStepSecurityKey || !strong_self->_passkeyPrompt.qrCode)
            return;
        auto* prompt = [strong_self->_passkeyPrompt copyOfStep];
        prompt->_phoneStatus = phone_status_text(state);
        [strong_self setPasskeyPrompt:prompt];
    };
    _view->on_request_pin = [weak_self](WebView::PinPromptReason reason, String const& rp_id, Function<void(Optional<String>)> on_pin) {
        LBTab* strong_self = weak_self;
        if (!strong_self) {
            on_pin({});
            return;
        }
        [strong_self beginPasskeyStep:pin_prompt(reason, WebView::string_to_ns_string(rp_id))];
        strong_self->_passkeyOnPin = move(on_pin);
    };
    _view->on_show_passkey_message = [weak_self](WebView::PasskeyMessage message, String const& rp_id) {
        LBTab* strong_self = weak_self;
        if (strong_self)
            [strong_self beginPasskeyStep:passkey_message_prompt(message, WebView::string_to_ns_string(rp_id))];
    };
    _view->on_dismiss_passkey_prompt = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self)
            [strong_self dismissPasskeyPrompt];
    };
    _view->on_fullscreen_window = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self.onFullscreenRequest)
            strong_self.onFullscreenRequest();
        else
            [strong_self denyFullscreen];
    };
    _view->on_exit_fullscreen_window = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self.onExitFullscreenRequest)
            strong_self.onExitFullscreenRequest();
    };
    _view->on_pointer_lock_change = [weak_self](bool locked, String const& host) {
        LBTab* strong_self = weak_self;
        if (!strong_self)
            return;
        if ([NSUserDefaults.standardUserDefaults boolForKey:@"LadybirdLogWindows"])
            fprintf(stderr, "Windows: the engine says the pointer is %s\n", locked ? "locked" : "let go");
        strong_self->_pointerLockHost = locked ? (host.is_empty() ? @"This page" : WebView::string_to_ns_string(host)) : nil;
        [strong_self.pageView pointerLockDidChange:locked];
        if (strong_self.onPointerLockChange)
            strong_self.onPointerLockChange();
    };
    _view->on_performance_stats = [weak_self](WebView::TabPerformanceStats const& stats) {
        LBTab* strong_self = weak_self;
        if (!strong_self)
            return;
        auto shared = stats.other_tabs_sharing_processes > 0;
        auto label = [&](NSString* name) { return shared ? [name stringByAppendingString:@"*"] : name; };
        auto bytes = [](u64 value) { return WebView::string_to_ns_string(WebView::format_performance_bytes(value)); };
        strong_self->_performanceStatsText = [NSString stringWithFormat:@"%@ %@  %@ %@  %@ %@  ↓ %@/s  ↑ %@/s  FPS %@",
            label(@"CPU"), stats.cpu_percent.has_value() ? [NSString stringWithFormat:@"%.0f%%", *stats.cpu_percent] : @"—",
            label(@"MEM"), stats.memory_bytes.has_value() ? bytes(*stats.memory_bytes) : @"—",
            label(@"PEAK"), stats.peak_memory_bytes.has_value() ? bytes(*stats.peak_memory_bytes) : @"—",
            bytes(stats.download_bytes_per_second), bytes(stats.upload_bytes_per_second),
            stats.frames_per_second.has_value() ? [NSString stringWithFormat:@"%.0f", *stats.frames_per_second] : @"—"];
        if (stats.other_tabs_sharing_processes == 0)
            strong_self->_performanceStatsNote = nil;
        else if (stats.other_tabs_sharing_processes == 1)
            strong_self->_performanceStatsNote = @"* CPU and memory are for processes this tab shares with 1 other tab.";
        else
            strong_self->_performanceStatsNote = [NSString stringWithFormat:@"* CPU and memory are for processes this tab shares with %u other tabs.", stats.other_tabs_sharing_processes];
        if (strong_self.onPerformanceStatsChange)
            strong_self.onPerformanceStatsChange();
    };
    _view->on_content_blocking_change = [weak_self](WebView::ContentBlockingSnapshot const& snapshot) {
        LBTab* strong_self = weak_self;
        if (!strong_self)
            return;
        strong_self->_contentBlocking = snapshot;
        if (strong_self.onContentBlockingChange)
            strong_self.onContentBlockingChange();
    };
    _view->on_request_screenshot = [weak_self] {
        LBTab* strong_self = weak_self;
        if (strong_self.onScreenshotRequest)
            strong_self.onScreenshotRequest();
    };
    _view->on_request_context_menu = [weak_self](WebView::ContextMenuRequest const& request) {
        LBTab* strong_self = weak_self;
        if (!strong_self || !strong_self->_view)
            return;
        LBPageView* page_view = strong_self.pageView;
        if (!page_view || !page_view.window)
            return;
        // For the tester's checks: -LadybirdLogContextMenu YES says on stderr what the engine asked a menu for.
        if ([NSUserDefaults.standardUserDefaults boolForKey:@"LadybirdLogContextMenu"]) {
            static constexpr char const* kinds[] = { "page", "link", "image", "media" };
            warnln("ContextMenu: kind {}, link {}, navigation {}, selected text {}, lookup {}, editable {}, at {}",
                kinds[to_underlying(request.kind)], request.link_navigation.has_value(), request.navigation.has_value(),
                request.selected_text.has_value(), request.dictionary_lookup.has_value(), request.is_editable, request.widget_position);
        }
        auto* spaces = strong_self.linkMenuSpaces ? strong_self.linkMenuSpaces() : nil;
        auto* menu = Ladybird::create_page_context_menu(strong_self->_view->view_id(), request, strong_self.isPrivate, spaces, strong_self.onOpenLinkInSpace);
        if (!strong_self.isPrivate && strong_self.linkMenuContainers)
            Ladybird::add_open_in_container_items(menu, request, strong_self.linkMenuContainers(), strong_self.onOpenLinkInContainer);
        strong_self->_contextMenuLog = describe_context_menu(menu);
        if ([NSUserDefaults.standardUserDefaults boolForKey:@"LadybirdLogContextMenu"])
            warnln("ContextMenu: showing {}", WebView::ns_string_to_string(strong_self->_contextMenuLog));
        // NB: Swift shows the description for assistive apps, and hears of it changing here, before the menu opens.
        if (strong_self.onChange)
            strong_self.onChange();
        auto scale = strong_self->_view->device_pixel_ratio();
        if (scale <= 0)
            scale = 1;
        auto point = NSMakePoint(request.widget_position.x() / scale, request.widget_position.y() / scale);
        // NB: The page view is flipped, as the page's coordinates are. The menu runs its own loop until it closes.
        // AppKit appends Services and Writing Tools items, which act on the window's focused text input rather than what
        // the menu was opened for, as the Qt frontend notes.
        menu.allowsContextMenuPlugIns = NO;
        if (@available(macOS 15.2, *))
            menu.automaticallyInsertsWritingToolsItems = NO;
        auto for_assistive_app = strong_self.nextMenuIsForAssistiveApp;
        strong_self.nextMenuIsForAssistiveApp = NO;
        dispatch_async(dispatch_get_main_queue(), ^{
            auto logs = [NSUserDefaults.standardUserDefaults boolForKey:@"LadybirdLogContextMenu"];
            if (for_assistive_app && !NSApp.isActive) {
                if (logs)
                    warnln("ContextMenu: menu not shown: the app isn't active");
                return;
            }
            auto opened = NSProcessInfo.processInfo.systemUptime;
            if (logs)
                warnln("ContextMenu: opens, app active {}, window key {}", NSApp.isActive, page_view.window.isKeyWindow);
            [menu popUpMenuPositioningItem:nil atLocation:point inView:page_view];
            if (logs)
                warnln("ContextMenu: closed after {} ms, chose {}", static_cast<int>((NSProcessInfo.processInfo.systemUptime - opened) * 1000), menu.highlightedItem ? WebView::ns_string_to_string(menu.highlightedItem.title) : "nothing"_string);
            // The menu's tracking takes the right button's release, which the page then never gets, so it would still
            // see the button held. Send it the release once the button is up.
            auto* window = page_view.window;
            if (!window || (NSEvent.pressedMouseButtons & 2) != 0)
                return;
            auto location = [page_view convertPoint:point toView:nil];
            auto* release = [NSEvent mouseEventWithType:NSEventTypeRightMouseUp
                                               location:location
                                          modifierFlags:0
                                              timestamp:NSProcessInfo.processInfo.systemUptime
                                           windowNumber:window.windowNumber
                                                context:nil
                                            eventNumber:0
                                             clickCount:1
                                               pressure:0];
            [page_view rightMouseUp:release];
        });
    };
    _view->on_request_dictionary_lookup = [weak_self](WebView::DictionaryLookup const& lookup, Gfx::IntPoint position) {
        LBTab* strong_self = weak_self;
        if (!strong_self || !strong_self->_view)
            return;
        LBPageView* page_view = strong_self.pageView;
        if (!page_view || !page_view.window)
            return;
        auto scale = strong_self->_view->device_pixel_ratio();
        if (scale <= 0)
            scale = 1;
        // NB: The page view is flipped, as the page's coordinates are.
        Ladybird::show_dictionary_lookup(page_view, lookup, NSMakePoint(position.x() / scale, position.y() / scale));
    };
    _view->on_open_new_view = [weak_self](u64 new_view_id, Web::HTML::ActivateTab activate_tab, Web::HTML::WebViewHints const& hints) {
        LBTab* strong_self = weak_self;
        auto* opener = LBHub.tabOpener;
        // NB: What a private page opens is private too.
        auto is_private = strong_self && strong_self.isPrivate;
        // NB: And what a container's page opens is in the container, as the Hub made it; the view says which.
        auto* tab = opener ? [LBTab tabAdoptingViewID:new_view_id isPrivate:is_private] : nil;
        if (!tab) {
            if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected())
                hub->async_destroy_view(new_view_id);
            return;
        }
        if (hints.popup) {
            // NB: The popup's page lays out at the size it asked for before its first script runs, not at 0×0 until its
            //     window shows.
            auto* opener_view = strong_self.engineView;
            auto device_pixel_ratio = opener_view ? opener_view->device_pixel_ratio() : (NSScreen.mainScreen.backingScaleFactor ?: 2);
            if (hints.width.has_value() && hints.width->value() > 0 && hints.height.has_value() && hints.height->value() > 0) {
                Gfx::IntSize size { static_cast<int>(hints.width->value() * device_pixel_ratio), static_cast<int>(hints.height->value() * device_pixel_ratio) };
                tab.engineView->set_viewport(size, device_pixel_ratio);
            } else if (strong_self) {
                [tab matchViewportOfTab:strong_self];
            }
            [opener openWindowWithTabs:@[ tab ] isPrivate:is_private placement:placement_from_hints(hints)];
            return;
        }
        if (strong_self)
            [tab matchViewportOfTab:strong_self];
        [opener openTab:tab activate:activate_tab == Web::HTML::ActivateTab::Yes sourceViewID:strong_self ? strong_self.viewID : 0];
    };
    return self;
}

- (void)matchViewportOfTab:(LBTab*)tab
{
    auto* other = tab.engineView;
    if (!_view || !other || other->viewport_size().is_empty())
        return;
    _view->set_viewport(other->viewport_size(), other->device_pixel_ratio());
}

- (void)loadURL:(NSURL*)url
{
    if (!_view)
        return;
    auto parsed = URL::Parser::basic_parse(WebView::ns_string_to_string(url.absoluteString));
    if (parsed.has_value())
        _view->load(*parsed);
}

- (BOOL)loadUserInput:(NSString*)input
{
    if (!_view)
        return NO;
    // Text that isn't a URL searches with the user's search engine, if they chose one.
    Optional<WebView::SearchEngine> search_engine;
    if (auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected(); hub && hub->settings())
        search_engine = hub->settings()->search_engine_settings().engine;
    auto input_string = WebView::ns_string_to_string(input);
    auto url = WebView::sanitize_url(input_string, search_engine, WebView::AppendTLD::No);
    // A link for another app, as mailto: or facetime:, goes to that app, as in the Qt frontend's RemoteView (LAD-42).
    if (auto classified = WebView::classify_user_input(input_string); classified.classification == WebView::UserInputClassification::ExternalURL && classified.url.has_value()) {
        [self openExternalURLFromUserInput:classified.url.release_value() fallbackURL:url];
        return YES;
    }
    if (!url.has_value())
        return NO;
    // NB: As the Qt frontend's Tab::location_edit_return_pressed: the history counts it as a typed visit.
    _view->set_next_history_visit_transition(WebView::HistoryVisitTransition::Omnibox);
    _view->load(*url);
    return YES;
}

// The app the system has for the link opens it: mailto: at once, as in other browsers, anything else once the user
// agrees. Without such an app (or with only this browser), what was typed loads as it would otherwise.
- (void)openExternalURLFromUserInput:(URL::URL)url fallbackURL:(Optional<URL::URL>)fallback_url
{
    if (WebView::ExternalURLRequestPolicy::is_denied_scheme(url.scheme()))
        return;
    __weak LBTab* weak_self = self;
    Ladybird::resolve_external_url_handler(url, [weak_self, url, fallback_url](RefPtr<WebView::ExternalURLHandler> handler) {
        LBTab* strong_self = weak_self;
        if (!strong_self || !strong_self->_view)
            return;
        if (!handler || handler->is_ladybird()) {
            if (fallback_url.has_value())
                strong_self->_view->load(*fallback_url);
            return;
        }
        auto application_name = handler->application_name();
        auto launch = [handler = handler.release_nonnull(), url] {
            handler->launch(url, [](bool) { });
        };
        if (url.scheme() == "mailto"sv) {
            launch();
            return;
        }
        if (!strong_self.onExternalURLConfirmationRequest)
            return;
        auto* application = WebView::string_to_ns_string(application_name);
        auto* initiator = strong_self->_view->state().url.origin().is_opaque() ? @"This page" : WebView::string_to_ns_string(strong_self->_view->state().url.origin().serialize());
        auto* title = application.length ? [NSString stringWithFormat:@"Open %@?", application] : @"Open external application?";
        if (!application.length)
            application = @"another application";
        auto* message = [NSString stringWithFormat:@"%@ wants to open a %@ link with %@.", initiator, WebView::string_to_ns_string(url.scheme()), application];
        auto* open_title = [title isEqualToString:@"Open external application?"] ? @"Open" : [NSString stringWithFormat:@"Open %@", application];
        auto shared_launch = make_ref_counted<RefCountedAnswer>([launch = move(launch)](bool accepted) {
            if (accepted)
                launch();
        },
            false);
        strong_self.onExternalURLConfirmationRequest(title, message, WebView::string_to_ns_string(url.serialize()), open_title, ^(BOOL accepted) {
            shared_launch->answer(accepted);
        });
    });
}

- (void)goBack
{
    if (_view)
        _view->go_back();
}

- (void)goForward
{
    if (_view)
        _view->go_forward();
}

- (void)reload
{
    if (_view)
        _view->reload();
}

- (BOOL)showsCrashScreen
{
    return _view && _view->state().crash_overlay_active;
}

- (BOOL)crashWasForMemoryLimit
{
    return _view && _view->state().crash_overlay_is_for_memory_limit;
}

- (NSString*)crashedURL
{
    return _view ? WebView::string_to_ns_string(_view->state().crash_overlay_failed_url) : @"";
}

- (void)setIsFullscreen:(BOOL)isFullscreen
{
    if (_view)
        _view->set_is_fullscreen(isFullscreen);
}

- (void)denyFullscreen
{
    if (_view)
        _view->deny_fullscreen_window();
}

- (void)exitFullscreen
{
    if (_view)
        _view->exit_fullscreen();
}

- (LBContentBlockingState)contentBlockingState
{
    switch (_contentBlocking.state) {
    case WebView::ContentBlockingState::Unavailable:
        return LBContentBlockingStateUnavailable;
    case WebView::ContentBlockingState::Disabled:
        return LBContentBlockingStateDisabled;
    case WebView::ContentBlockingState::SiteDisabled:
        return LBContentBlockingStateSiteDisabled;
    case WebView::ContentBlockingState::Enabled:
        return LBContentBlockingStateEnabled;
    case WebView::ContentBlockingState::NoRules:
        return LBContentBlockingStateNoRules;
    }
    VERIFY_NOT_REACHED();
}

- (nullable NSString*)contentBlockingSite
{
    return _contentBlocking.site.has_value() ? WebView::string_to_ns_string(*_contentBlocking.site) : nil;
}

- (NSArray<LBBlockedResource*>*)blockedResources
{
    auto* resources = [NSMutableArray arrayWithCapacity:_contentBlocking.blocked_resources.size()];
    for (auto const& resource : _contentBlocking.blocked_resources)
        [resources addObject:[[LBBlockedResource alloc] initWithHost:WebView::string_to_ns_string(resource.host) kind:WebView::string_to_ns_string(resource.kind)]];
    return resources;
}

- (BOOL)canToggleContentBlocking
{
    return _contentBlocking.can_toggle();
}

- (void)setContentBlockingEnabledForSite:(BOOL)enabled
{
    if (!_contentBlocking.site.has_value() || !_contentBlocking.can_toggle())
        return;
    auto* hub = Ladybird::SwiftUIHubConnection::the_if_connected();
    if (!hub || !hub->mutable_settings())
        return;
    // NB: The setting reaches the Hub, which tells every page of the site; this page reloads to load what it blocked.
    if (hub->mutable_settings()->set_content_blocker_enabled_for_site(*_contentBlocking.site, enabled).is_error())
        return;
    [self reload];
}

- (nullable NSString*)performanceStatsText
{
    return _performanceStatsText;
}

- (nullable NSString*)performanceStatsNote
{
    return _performanceStatsNote;
}

- (nullable LBCompositorLayers*)compositorLayers
{
    if (!_view || !_view->compositor_layers().has_value())
        return nil;
    return [[LBCompositorLayers alloc] initWithDescription:*_view->compositor_layers()];
}

static Vector<u64> layer_ids(NSArray<NSNumber*>* ids)
{
    Vector<u64> result;
    for (NSNumber* id in ids)
        result.append(id.unsignedLongLongValue);
    return result;
}

- (void)setCompositorLayer:(uint64_t)layerID hidden:(BOOL)hidden
{
    if (_view)
        _view->set_compositor_layer_hidden(layerID, hidden);
}

- (void)setSelectedCompositorLayers:(NSArray<NSNumber*>*)layerIDs
{
    if (_view)
        _view->set_selected_compositor_layers(layer_ids(layerIDs));
}

- (void)showOnlyCompositorLayers:(NSArray<NSNumber*>*)layerIDs
{
    if (_view)
        _view->show_only_compositor_layers(layer_ids(layerIDs));
}

- (void)showAllCompositorLayers
{
    if (_view)
        _view->show_all_compositor_layers();
}

- (void)resetCompositorLayerRasterCounts
{
    if (_view)
        _view->reset_compositor_layer_raster_counts();
}

- (void)debugRequest:(NSString*)request
{
    if (_view)
        _view->debug_request(WebView::ns_string_to_string(request));
}

- (void)dumpGCGraph
{
    if (_view)
        _view->dump_gc_graph();
}

- (void)requestScreenshot
{
    if (self.onScreenshotRequest)
        self.onScreenshotRequest();
}

- (void)beginScreenshot:(void (^)(NSImage* _Nullable frame))completion
{
    if (!_view) {
        completion(nil);
        return;
    }
    auto generation = ++_screenshotGeneration;
    __weak LBTab* weak_self = self;
    void (^block)(NSImage* _Nullable) = [completion copy];
    _view->take_frame_snapshot([weak_self, generation, block](RefPtr<Gfx::Bitmap const> frame) {
        LBTab* strong_self = weak_self;
        // NB: A screenshot that ended, or a newer one, has no use for this frame.
        if (!strong_self || strong_self->_screenshotGeneration != generation)
            return;
        strong_self->_screenshotFrame = frame;
        block(frame ? LBImageFromBitmap(*frame) : nil);
    });
}

- (BOOL)showsScreenshotFrame
{
    return _screenshotFrame != nullptr;
}

- (void)saveScreenshotOfFrameRect:(CGRect)unitRect
{
    if (!_view || !_screenshotFrame)
        return;
    auto width = _screenshotFrame->width();
    auto height = _screenshotFrame->height();
    auto left = clamp(static_cast<int>(round(unitRect.origin.x * width)), 0, width);
    auto top = clamp(static_cast<int>(round(unitRect.origin.y * height)), 0, height);
    auto right = clamp(static_cast<int>(round((unitRect.origin.x + unitRect.size.width) * width)), left, width);
    auto bottom = clamp(static_cast<int>(round((unitRect.origin.y + unitRect.size.height) * height)), top, height);
    if (right - left < 1 || bottom - top < 1)
        return;
    if (auto cropped = _screenshotFrame->cropped({ left, top, right - left, bottom - top }); !cropped.is_error())
        _view->save_screenshot(*cropped.value());
}

- (void)saveVisibleScreenshot
{
    if (!_view)
        return;
    // NB: The frozen frame is what the user saw when they chose it.
    if (_screenshotFrame)
        _view->save_screenshot(*_screenshotFrame);
    else
        _view->take_and_save_screenshot(WebView::ViewImplementation::ScreenshotType::Visible);
}

- (void)saveFullPageScreenshot
{
    if (_view)
        _view->take_and_save_screenshot(WebView::ViewImplementation::ScreenshotType::Full);
}

- (void)endScreenshot
{
    ++_screenshotGeneration;
    _screenshotFrame = nullptr;
}

- (void)didCapturePointer
{
    if (_view && _pointerLockHost)
        _view->did_capture_pointer();
}

- (void)exitPointerLock
{
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"LadybirdLogWindows"])
        fprintf(stderr, "Windows: the UI tells the engine to let the pointer go\n");
    if (_view && _pointerLockHost)
        _view->exit_pointer_lock();
}

// MARK: Passkeys

- (LBPasskeyPrompt*)passkeyPrompt
{
    return _passkeyPrompt;
}

- (void)setPasskeyPrompt:(LBPasskeyPrompt*)prompt
{
    _passkeyPrompt = prompt;
    if (self.onPasskeyPromptChange)
        self.onPasskeyPromptChange();
}

// Answers what the step waits on with nothing, as when the user leaves it, or a step takes its place.
- (void)givePasskeyStepNoAnswer
{
    auto on_choice = move(_passkeyOnChoice);
    auto on_pin = move(_passkeyOnPin);
    auto on_cancel = move(_passkeyOnCancel);
    if (on_choice)
        on_choice({});
    if (on_pin)
        on_pin({});
    if (on_cancel)
        on_cancel();
}

- (void)beginPasskeyStep:(LBPasskeyPrompt*)prompt
{
    // A step that takes the place of one the user did not answer leaves that one without an answer.
    [self givePasskeyStepNoAnswer];
    [self setPasskeyPrompt:prompt];
}

- (void)waitForNextPasskeyStep
{
    if (!_passkeyPrompt || _passkeyPrompt.isWaiting)
        return;
    auto* prompt = [_passkeyPrompt copyOfStep];
    prompt->_isWaiting = YES;
    [self setPasskeyPrompt:prompt];
}

- (void)choosePasskeyOption:(NSInteger)index
{
    if (!_passkeyOnChoice || index < 0 || index >= static_cast<NSInteger>(_passkeyPrompt.options.count))
        return;
    auto on_choice = move(_passkeyOnChoice);
    [self waitForNextPasskeyStep];
    on_choice(static_cast<u32>(index));
}

- (void)submitPasskeyPin:(NSString*)pin
{
    if (!_passkeyOnPin)
        return;
    auto on_pin = move(_passkeyOnPin);
    [self waitForNextPasskeyStep];
    on_pin(WebView::ns_string_to_string(pin));
}

- (void)usePhoneForPasskey
{
    if (_view && _passkeyPrompt && _passkeyPrompt.step == LBPasskeyStepSecurityKey && _passkeyPrompt.qrCode)
        _view->use_phone_for_passkey();
}

- (void)leavePasskeyPrompt
{
    if (!_passkeyPrompt && !_passkeyOnChoice && !_passkeyOnPin && !_passkeyOnCancel)
        return;
    _passkeyPrompt = nil;
    [self givePasskeyStepNoAnswer];
    if (self.onPasskeyPromptChange)
        self.onPasskeyPromptChange();
}

- (void)dismissPasskeyPrompt
{
    if (!_passkeyPrompt || _passkeyPrompt.step == LBPasskeyStepMessage)
        return;
    // The prompt for the touch of a security key answers only when the user cancels it, and here the user did not.
    _passkeyOnCancel = nullptr;
    [self givePasskeyStepNoAnswer];
    [self waitForNextPasskeyStep];
    // The next step of the ceremony can be on its way, and then takes the place of this one.
    auto step_id = _passkeyPrompt.stepID;
    __weak LBTab* weak_self = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        LBTab* strong_self = weak_self;
        if (strong_self && strong_self->_passkeyPrompt && strong_self->_passkeyPrompt.stepID == step_id)
            [strong_self leavePasskeyPrompt];
    });
}

- (void)permissionPromptsDidChange
{
    _permissionPrompt = _permissionPrompts.is_empty() ? nil : [[LBPermissionPrompt alloc] initWithRequest:_permissionPrompts.first().request];
    if (self.onPermissionPromptChange)
        self.onPermissionPromptChange();
}

- (BOOL)translationOffered
{
    return _view && _view->state().translation_offered;
}

- (BOOL)isTranslated
{
    return _view && _view->state().is_translated;
}

- (BOOL)isDownloadingTranslationLanguages
{
    if (!_view)
        return NO;
    for (auto const& target : _view->state().translation_targets) {
        if (target.downloading)
            return YES;
    }
    return NO;
}

- (NSArray<LBTranslationTarget*>*)translationTargets
{
    auto* targets = [NSMutableArray array];
    if (!_view)
        return targets;
    for (auto const& target : _view->state().translation_targets)
        [targets addObject:[[LBTranslationTarget alloc] initWithTarget:target current:_view->state().translation_target_language]];
    return targets;
}

- (nullable NSString*)higherQualityTranslationTitle
{
    auto* translator = Ladybird::SwiftUIHubConnection::translator();
    auto name = translator ? translator->higher_quality_models_name() : Optional<StringView> {};
    if (!_view || !name.has_value())
        return nil;
    for (auto const& target : _view->state().translation_targets) {
        if (target.higher_quality_available)
            return [NSString stringWithFormat:@"Use %@ (Slower)", WebView::string_to_ns_string(*name)];
    }
    return nil;
}

- (BOOL)prefersHigherQualityTranslation
{
    return _view && _view->state().translation_prefers_higher_quality;
}

- (void)translateToTargetAtIndex:(NSInteger)index
{
    if (!_view || index < 0 || static_cast<size_t>(index) >= _view->state().translation_targets.size())
        return;
    auto const& target = _view->state().translation_targets[index];
    if (!target.needs_download)
        _view->translate_to(target.language);
}

- (void)downloadLanguagesForTargetAtIndex:(NSInteger)index
{
    if (!_view || index < 0 || static_cast<size_t>(index) >= _view->state().translation_targets.size())
        return;
    _view->download_translation_languages(_view->state().translation_targets[index].language);
}

- (void)showOriginal
{
    if (_view)
        _view->show_original();
}

- (void)setPrefersHigherQualityTranslation:(BOOL)prefers
{
    if (_view)
        _view->prefer_higher_quality_translation(prefers);
}

- (nullable NSString*)permissionSite
{
    if (!_view)
        return nil;
    auto const& origin = _view->state().permission_origin;
    if (!origin.has_value() || origin->is_opaque())
        return nil;
    auto* host = WebView::string_to_ns_string(origin->host().serialize());
    if (auto port = origin->port(); port.has_value())
        return [NSString stringWithFormat:@"%@:%u", host, *port];
    return host;
}

// NB: A permission the user never decided and the page never asked for has no row, as in the Qt frontend.
- (NSArray<LBSitePermission*>*)sitePermissions
{
    auto* permissions = [NSMutableArray array];
    if (!_view)
        return permissions;
    for (auto const& row : _view->state().site_permission_rows) {
        if (!row.decision.has_value() && !row.requested_by_page)
            continue;
        [permissions addObject:[[LBSitePermission alloc] initWithRow:row]];
    }
    return permissions;
}

- (void)setSitePermission:(NSString*)feature decision:(LBSitePermissionDecision)decision
{
    auto name = permission_name_from_feature(feature);
    if (!_view || !name.has_value() || !_view->state().permission_origin.has_value())
        return;
    Optional<WebView::PermissionDecision> engine_decision;
    switch (decision) {
    case LBSitePermissionDecisionAsk:
        break;
    case LBSitePermissionDecisionAllow:
        engine_decision = WebView::PermissionDecision::Allow;
        break;
    case LBSitePermissionDecisionAllowOnce:
        engine_decision = WebView::PermissionDecision::AllowOnce;
        break;
    case LBSitePermissionDecisionBlock:
        engine_decision = WebView::PermissionDecision::Block;
        break;
    }
    _view->set_site_permission(*_view->state().permission_origin, *name, engine_decision);
}

- (void)resetSitePermissions
{
    if (_view && _view->state().permission_origin.has_value())
        _view->reset_site_permissions(*_view->state().permission_origin);
}

- (nullable LBPermissionPrompt*)permissionPrompt
{
    return _permissionPrompt;
}

- (void)permissionPromptWasShown
{
    if (_view && !_permissionPrompts.is_empty())
        _view->did_show_permission_prompt(_permissionPrompts.first().request);
}

// As the Qt frontend's DisplaySleepInhibitor, with the same reason, which names the site unless the tab is private.
- (void)setKeepsDisplayAwake:(BOOL)keepsAwake
{
    if (!keepsAwake) {
        if (_displaySleepAssertion != 0)
            IOPMAssertionRelease(_displaySleepAssertion);
        _displaySleepAssertion = 0;
        return;
    }
    if (_displaySleepAssertion != 0 || !_view)
        return;
    auto reason = WebView::sleep_inhibition_reason("Playing video"sv, _view->state().url, _view->is_private() ? WebView::IsPrivate::Yes : WebView::IsPrivate::No);
    auto result = IOPMAssertionCreateWithName(kIOPMAssertionTypePreventUserIdleDisplaySleep, kIOPMAssertionLevelOn, (__bridge CFStringRef)WebView::string_to_ns_string(reason), &_displaySleepAssertion);
    if (result != kIOReturnSuccess) {
        warnln("Unable to keep the display awake: {}", result);
        _displaySleepAssertion = 0;
    }
}

- (BOOL)asksToPaste
{
    return static_cast<bool>(_pasteAnswer);
}

- (void)answerPaste:(BOOL)allowed
{
    if (!_pasteAnswer)
        return;
    auto answer = move(_pasteAnswer);
    _pasteAnswer = nullptr;
    if ([NSUserDefaults.standardUserDefaults boolForKey:@"LadybirdLogWindows"])
        fprintf(stderr, "Windows: paste request answered %s\n", allowed ? "allowed" : "refused");
    answer(allowed);
    if (self.onPasteRequestChange)
        self.onPasteRequestChange();
}

- (BOOL)closePromptForEscape
{
    if (_pasteAnswer) {
        [self answerPaste:NO];
        return YES;
    }
    if (_passkeyPrompt) {
        [self leavePasskeyPrompt];
        return YES;
    }
    if (_permissionPrompt) {
        [self answerPermissionPrompt:LBPermissionOutcomeDismissed deviceIndex:-1];
        return YES;
    }
    return NO;
}

- (void)answerPermissionPrompt:(LBPermissionOutcome)outcome deviceIndex:(NSInteger)deviceIndex
{
    if (_permissionPrompts.is_empty())
        return;
    auto pending = _permissionPrompts.take_first();
    Web::Permissions::PromptOutcome prompt_outcome = Web::Permissions::PromptOutcome::Dismissed;
    switch (outcome) {
    case LBPermissionOutcomeAllowAlways:
        prompt_outcome = Web::Permissions::PromptOutcome::AllowAlways;
        break;
    case LBPermissionOutcomeAllowOnce:
        prompt_outcome = Web::Permissions::PromptOutcome::AllowOnce;
        break;
    case LBPermissionOutcomeBlock:
        prompt_outcome = Web::Permissions::PromptOutcome::Block;
        break;
    case LBPermissionOutcomeDismissed:
        break;
    }
    // Where the site left the choice of device to the user, the allowing answers are for the one picked.
    auto allowed = prompt_outcome == Web::Permissions::PromptOutcome::AllowAlways || prompt_outcome == Web::Permissions::PromptOutcome::AllowOnce;
    if (allowed && _view && pending.request.devices.size() > 1 && deviceIndex >= 0 && static_cast<size_t>(deviceIndex) < pending.request.devices.size())
        _view->did_choose_permission_prompt_device(pending.request, pending.request.devices[deviceIndex].id);
    pending.on_outcome(prompt_outcome);
    [self permissionPromptsDidChange];
}

- (void)openSystemSettingsForPermissionPrompt
{
    if (_permissionPrompts.is_empty())
        return;
    auto name = _permissionPrompts.first().request.name;
    if (auto device = WebView::capture_device_of(name); device.has_value()) {
        Ladybird::SwiftUIHubConnection::capture_authorizer().open_system_settings(*device);
        return;
    }
    // NB: Location and notifications have no capture device; their panes of the Privacy & Security settings.
    auto* url = name == Web::Permissions::PermissionName::Geolocation
        ? @"x-apple.systempreferences:com.apple.preference.security?Privacy_LocationServices"
        : @"x-apple.systempreferences:com.apple.Notifications-Settings.extension";
    [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:url]];
}

- (void)fillSignInFormForURL:(NSURL*)url username:(NSString*)username password:(NSString*)password
{
    auto parsed = URL::Parser::basic_parse(WebView::ns_string_to_string(url.absoluteString));
    if (_view && parsed.has_value())
        _view->fill_sign_in_form(*parsed, WebView::ns_string_to_string(username), WebView::ns_string_to_string(password));
}

- (void)checkForSignInForm
{
    if (_view)
        _view->check_for_sign_in_form();
}

- (void)findInPage:(NSString*)query caseSensitive:(BOOL)caseSensitive
{
    if (_view)
        _view->find_in_page(utf16_string_from_ns_string(query), caseSensitive);
}

- (void)findNextMatch
{
    if (_view)
        _view->find_in_page_next_match();
}

- (void)findPreviousMatch
{
    if (_view)
        _view->find_in_page_previous_match();
}

- (void)endFindInPage
{
    if (_view)
        _view->find_in_page_end();
}

- (void)requestSelectedText:(void (^)(NSString* _Nullable text))completion
{
    if (!_view) {
        completion(nil);
        return;
    }
    _view->request_selected_text([completion](Optional<ByteString> text) {
        if (!text.has_value() || text->is_empty()) {
            completion(nil);
            return;
        }
        completion([NSString stringWithUTF8String:text->characters()]);
    });
}

- (void)reloadBypassingCache
{
    if (_view)
        _view->reload_bypassing_cache();
}

- (void)viewSource
{
    if (_view)
        _view->view_source();
}

- (NSString*)contextMenuLog
{
    return _contextMenuLog ?: @"";
}

- (BOOL)canViewSource
{
    return _view && _view->state().can_view_source;
}

- (BOOL)canUndo
{
    return _view && _view->state().can_undo;
}

- (BOOL)canRedo
{
    return _view && _view->state().can_redo;
}

- (void)stopLoading
{
    if (_view)
        _view->stop_loading();
}

- (void)zoomIn
{
    if (_view)
        _view->zoom_in();
}

- (void)zoomOut
{
    if (_view)
        _view->zoom_out();
}

- (void)resetZoom
{
    if (_view)
        _view->reset_zoom();
}

- (nullable Ladybird::SwiftUIView*)engineView
{
    return _view.ptr();
}

- (void)close
{
    // A closed tab's prompts go unanswered by the user.
    auto prompts = move(_permissionPrompts);
    for (auto& pending : prompts)
        pending.on_outcome(Web::Permissions::PromptOutcome::Ignored);
    _permissionPrompt = nil;
    [self leavePasskeyPrompt];
    [self setKeepsDisplayAwake:NO];
    // NB: The Hub destroys the page now, so it stops running.
    Ladybird::SwiftUIView::close(move(_view));
}

- (BOOL)isClosed
{
    return !_view;
}

- (uint64_t)viewID
{
    return _view ? _view->view_id() : 0;
}

- (NSString*)title
{
    if (!_view)
        return @"";
    return WebView::utf16_string_to_ns_string(_view->state().title);
}

- (nullable NSURL*)url
{
    if (!_view)
        return nil;
    auto const& url = _view->state().url;
    // NB: A view that has shown nothing yet has an empty URL.
    if (url.scheme().is_empty())
        return nil;
    return ns_url(url);
}

- (nullable NSString*)siteForDisplay
{
    if (!_view)
        return nil;
    auto const& url = _view->state().url;
    if (url.scheme().is_empty())
        return nil;
    if (url.scheme().is_one_of("http"sv, "https"sv))
        return WebView::string_to_ns_string(WebView::authority_for_display(url));
    return WebView::string_to_ns_string(url.serialize());
}

- (BOOL)isLoading
{
    return _view && _view->state().is_loading;
}

- (BOOL)isPlayingAudio
{
    return _view && _view->tab_indicator_visible(WebView::TabIndicator::PlayingAudio);
}

- (BOOL)isMuted
{
    return _view && _view->state().page_mute_state == Web::HTML::MuteState::Muted;
}

- (BOOL)usesCamera
{
    return _view && _view->tab_indicator_visible(WebView::TabIndicator::UsingCamera);
}

- (BOOL)usesMicrophone
{
    return _view && _view->tab_indicator_visible(WebView::TabIndicator::UsingMicrophone);
}

- (void)toggleMute
{
    if (_view)
        _view->toggle_page_mute_state();
}

- (BOOL)canGoBack
{
    return _view && _view->state().can_navigate_back;
}

- (BOOL)canGoForward
{
    return _view && _view->state().can_navigate_forward;
}

- (double)zoomLevel
{
    return _view ? _view->state().zoom_level : 1;
}

- (nullable NSImage*)favicon
{
    if (!_view)
        return nil;
    auto favicon = _view->favicon();
    if (!favicon)
        return nil;
    return LBImageFromBitmap(*favicon);
}

@end
