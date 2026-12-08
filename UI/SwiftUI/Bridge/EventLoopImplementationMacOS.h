/*
 * Copyright (c) 2023-2025, Tim Flynn <trflynn89@ladybird.org>
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

#pragma once

// Runs Ladybird's Core::EventLoop inside the macOS run loop (CFRunLoop), so the engine's timers, IPC sockets and
// deferred work run while AppKit and SwiftUI own the main thread. Restored from the AppKit port that upstream removed in
// commit 6fede798, and updated for today's LibCore.

#include <AK/Function.h>
#include <AK/NonnullOwnPtr.h>
#include <AK/Time.h>
#include <AK/kmalloc.h>
#include <LibCore/EventLoopImplementation.h>

namespace Ladybird {

class EventLoopManagerMacOS final : public Core::EventLoopManager {
public:
    AK_ALLOC_WITH_KMALLOC;

    virtual NonnullOwnPtr<Core::EventLoopImplementation> make_implementation() override;

    virtual intptr_t register_timer(Core::EventReceiver&, AK::Duration interval, bool should_reload) override;
    virtual void unregister_timer(intptr_t timer_id) override;

    virtual void register_notifier(Core::Notifier&) override;
    virtual void unregister_notifier(Core::Notifier&) override;

    virtual void did_post_event() override;

    virtual int register_signal(int, Function<void(int)>) override;
    virtual void unregister_signal(int) override;
};

class EventLoopImplementationMacOS final : public Core::EventLoopImplementation {
public:
    AK_ALLOC_WITH_KMALLOC;

    static NonnullOwnPtr<EventLoopImplementationMacOS> create();

    virtual int exec() override;
    virtual size_t pump(PumpMode) override;
    virtual void quit(int) override;
    virtual void wake() override;
    virtual void deferred_invoke(Function<void()>&&) override;
    virtual bool was_exit_requested() const override;

    // Marks this as the event loop of the main thread, whose run loop AppKit (and so SwiftUI) runs.
    void set_main_loop();

    virtual ~EventLoopImplementationMacOS() override;

    // Public only so the manager's registry of live loops can name it; defined in the .mm.
    struct Impl;

private:
    EventLoopImplementationMacOS();

    NonnullOwnPtr<Impl> m_impl;

    bool m_main_loop { false };
    mutable bool m_saw_app_running { false };
};

}
