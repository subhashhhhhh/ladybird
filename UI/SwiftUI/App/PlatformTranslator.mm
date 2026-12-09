/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#include <UI/Qt/TranslatorMac.h>
#include <UI/SwiftUI/Engine/HubConnection.h>

// Qt's translator (UI/Qt/TranslatorMac.mm) uses the Swift classes of UI/Qt/TranslationServiceMac.swift, so both are
// built into the app, and the app hands the bridge the way to make one when it starts.
__attribute__((constructor)) static void register_platform_translator()
{
    Ladybird::SwiftUIHubConnection::create_translator = Ladybird::create_platform_translator;
}
