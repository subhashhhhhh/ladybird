/*
 * Copyright (c) 2026, the Ladybird developers.
 *
 * SPDX-License-Identifier: BSD-2-Clause
 */

// TESTER-OWNED strict tests for LAD-8: Core::EventLoop running inside the macOS run loop
// (UI/SwiftUI/Bridge/EventLoopImplementationMacOS.mm). lad8_event_loop.sh compiles this file with the build's own flags
// and links it against the builder's compiled objects (the implementation and its test main), so it tests exactly what
// was built. The builder must not edit it.
//
// What the app needs from the event loop, and so what is tested here:
// - timers, deferred work, fd notifiers and signals (SIGCHLD tells the UI that a helper died) all run on the main run
//   loop, in the default mode AND while AppKit tracks a resize, a drag or an open menu (NSEventTrackingRunLoopMode), or
//   runs a modal panel (NSModalPanelRunLoopMode);
// - work handed over from another thread wakes a main thread that is asleep in the run loop;
// - quit() and exec() keep their contract on the main loop and on worker threads.

#include <AK/Atomic.h>
#include <AK/ConditionVariable.h>
#include <AK/Mutex.h>
#include <AK/Time.h>
#include <AK/Vector.h>
#include <LibCore/Event.h>
#include <LibCore/EventLoop.h>
#include <LibCore/EventReceiver.h>
#include <LibCore/Notifier.h>
#include <LibCore/ThreadEventQueue.h>
#include <LibCore/Timer.h>
#include <LibTest/TestCase.h>
#include <LibThreading/Thread.h>
#include <UI/SwiftUI/Bridge/EventLoopImplementationMacOS.h>

#import <Cocoa/Cocoa.h>

#include <pthread.h>
#include <signal.h>
#include <unistd.h>

namespace {

CFStringRef const default_mode = kCFRunLoopDefaultMode;
CFStringRef tracking_mode() { return (__bridge CFStringRef)NSEventTrackingRunLoopMode; }
CFStringRef modal_mode() { return (__bridge CFStringRef)NSModalPanelRunLoopMode; }

// Runs the main thread's run loop in one mode for a while, the way AppKit does while it tracks the mouse.
void run_run_loop(CFStringRef mode, double seconds)
{
    auto deadline = CFAbsoluteTimeGetCurrent() + seconds;
    while (CFAbsoluteTimeGetCurrent() < deadline)
        CFRunLoopRunInMode(mode, deadline - CFAbsoluteTimeGetCurrent(), false);
}

// Runs the run loop until the condition holds, or the timeout passes. Returns whether the condition held.
bool run_run_loop_until(CFStringRef mode, double timeout_seconds, Function<bool()> condition)
{
    auto deadline = CFAbsoluteTimeGetCurrent() + timeout_seconds;
    while (!condition()) {
        auto remaining = deadline - CFAbsoluteTimeGetCurrent();
        if (remaining <= 0)
            return false;
        CFRunLoopRunInMode(mode, min(remaining, 0.01), true);
    }
    return true;
}

double seconds_since(MonotonicTime start)
{
    return static_cast<double>((MonotonicTime::now() - start).to_microseconds()) / 1'000'000.0;
}

class CountingReceiver final : public Core::EventReceiver {
    C_OBJECT(CountingReceiver);

public:
    int notifier_events { 0 };
    virtual void event(Core::Event& event) override
    {
        if (event.type() == Core::Event::Type::NotifierActivation)
            ++notifier_events;
    }

private:
    CountingReceiver() = default;
};

void make_main_loop(Core::EventLoop& loop)
{
    static_cast<Ladybird::EventLoopImplementationMacOS&>(loop.impl()).set_main_loop();
}

}

// ---------------------------------------------------------------------------------------------------------------------
// Timers

TEST_CASE(single_shot_timer_fires_once_and_not_early)
{
    Core::EventLoop loop;
    int fired = 0;
    double fired_after = -1;
    auto start = MonotonicTime::now();
    auto timer = Core::Timer::create_single_shot(AK::Duration::from_milliseconds(80), [&] {
        ++fired;
        fired_after = seconds_since(start);
    });
    timer->start();

    run_run_loop(default_mode, 0.4);
    EXPECT_EQ(fired, 1);
    EXPECT(fired_after >= 0.075);
    EXPECT(fired_after < 0.3);
}

TEST_CASE(repeating_timer_keeps_its_rate_and_stop_stops_it)
{
    Core::EventLoop loop;
    int fired = 0;
    auto timer = Core::Timer::create_repeating(AK::Duration::from_milliseconds(20), [&] { ++fired; });
    timer->start();

    run_run_loop(default_mode, 0.5);
    // 25 periods. Allow for scheduling slack, but not for a timer that fires once or races.
    EXPECT(fired >= 18);
    EXPECT(fired <= 27);

    timer->stop();
    auto after_stop = fired;
    run_run_loop(default_mode, 0.2);
    EXPECT_EQ(fired, after_stop);
}

TEST_CASE(timer_fires_while_appkit_tracks_events)
{
    Core::EventLoop loop;
    int fired = 0;
    auto timer = Core::Timer::create_repeating(AK::Duration::from_milliseconds(20), [&] { ++fired; });
    timer->start();

    run_run_loop(tracking_mode(), 0.3);
    EXPECT(fired >= 10);
}

TEST_CASE(timer_fires_while_a_modal_panel_runs)
{
    Core::EventLoop loop;
    int fired = 0;
    auto timer = Core::Timer::create_repeating(AK::Duration::from_milliseconds(20), [&] { ++fired; });
    timer->start();

    run_run_loop(modal_mode(), 0.3);
    EXPECT(fired >= 10);
}

TEST_CASE(timer_stopped_from_its_own_callback_fires_once)
{
    Core::EventLoop loop;
    int fired = 0;
    RefPtr<Core::Timer> timer;
    timer = Core::Timer::create_repeating(AK::Duration::from_milliseconds(10), [&] {
        ++fired;
        timer->stop();
    });
    timer->start();

    run_run_loop(default_mode, 0.2);
    EXPECT_EQ(fired, 1);
}

TEST_CASE(timer_destroyed_before_it_fires_never_fires)
{
    Core::EventLoop loop;
    int fired = 0;
    {
        auto timer = Core::Timer::create_single_shot(AK::Duration::from_milliseconds(30), [&] { ++fired; });
        timer->start();
    }
    run_run_loop(default_mode, 0.15);
    EXPECT_EQ(fired, 0);
}

TEST_CASE(timer_restart_postpones_it)
{
    Core::EventLoop loop;
    int fired = 0;
    auto start = MonotonicTime::now();
    double fired_after = -1;
    auto timer = Core::Timer::create_single_shot(AK::Duration::from_milliseconds(100), [&] {
        ++fired;
        fired_after = seconds_since(start);
    });
    timer->start();
    run_run_loop(default_mode, 0.06);
    timer->restart();
    run_run_loop(default_mode, 0.3);
    EXPECT_EQ(fired, 1);
    EXPECT(fired_after >= 0.15);
}

// ---------------------------------------------------------------------------------------------------------------------
// Deferred work

TEST_CASE(deferred_invoke_runs_in_order)
{
    Core::EventLoop loop;
    Vector<int> order;
    for (int i = 0; i < 5; ++i)
        Core::deferred_invoke([&order, i] { order.append(i); });

    EXPECT(run_run_loop_until(default_mode, 0.5, [&] { return order.size() == 5; }));
    EXPECT_EQ(order, (Vector<int> { 0, 1, 2, 3, 4 }));
}

TEST_CASE(deferred_invoke_runs_while_appkit_tracks_events)
{
    Core::EventLoop loop;
    bool ran = false;
    Core::deferred_invoke([&] { ran = true; });
    EXPECT(run_run_loop_until(tracking_mode(), 0.5, [&] { return ran; }));
}

TEST_CASE(deferred_invoke_queued_from_deferred_work_also_runs)
{
    Core::EventLoop loop;
    int depth = 0;
    Core::deferred_invoke([&] {
        depth = 1;
        Core::deferred_invoke([&] { depth = 2; });
    });
    EXPECT(run_run_loop_until(default_mode, 0.5, [&] { return depth == 2; }));
}

TEST_CASE(deferred_invoke_from_another_thread_wakes_the_sleeping_main_thread)
{
    Core::EventLoop loop;
    auto weak_loop = Core::EventLoop::current_weak();
    Atomic<bool> ran { false };
    auto posted_at = MonotonicTime::now();

    auto thread = Threading::Thread::construct("deferred poster"sv, [&] {
        usleep(50'000);
        posted_at = MonotonicTime::now();
        weak_loop->deferred_invoke([&] { ran = true; });
        return 0;
    });
    thread->start();

    // One long sleep, as an idle app does. Only a real wake-up gets it out early.
    // Sleep in the run loop the way an idle app does: in long waits that only a real wake-up cuts short.
    auto start = MonotonicTime::now();
    while (!ran.load() && seconds_since(start) < 2.0)
        CFRunLoopRunInMode(default_mode, 2.0, true);
    auto ran_after = seconds_since(start);
    (void)thread->join();

    EXPECT(ran.load());
    EXPECT(ran_after < 0.5);
}

TEST_CASE(posted_event_is_delivered)
{
    Core::EventLoop loop;
    auto receiver = CountingReceiver::construct();
    Core::ThreadEventQueue::current().post_event(receiver.ptr(), Core::Event::Type::NotifierActivation);

    EXPECT(run_run_loop_until(default_mode, 0.5, [&] { return receiver->notifier_events == 1; }));
}

TEST_CASE(event_posted_from_another_thread_is_delivered)
{
    Core::EventLoop loop;
    auto receiver = CountingReceiver::construct();
    auto& main_queue = Core::ThreadEventQueue::current();

    auto thread = Threading::Thread::construct("event poster"sv, [&] {
        usleep(30'000);
        main_queue.post_event(receiver.ptr(), Core::Event::Type::NotifierActivation);
        return 0;
    });
    thread->start();

    auto delivered = run_run_loop_until(default_mode, 1.0, [&] { return receiver->notifier_events == 1; });
    (void)thread->join();
    EXPECT(delivered);
}

// ---------------------------------------------------------------------------------------------------------------------
// File descriptor notifiers (IPC sockets with the Hub use these)

TEST_CASE(read_notifier_fires_when_data_arrives_and_not_before)
{
    Core::EventLoop loop;
    int fds[2];
    VERIFY(pipe(fds) == 0);
    int activations = 0;
    RefPtr<Core::Notifier> notifier = Core::Notifier::construct(fds[0], Core::Notifier::Type::Read);
    notifier->on_activation = [&] {
        char byte;
        (void)read(fds[0], &byte, 1);
        ++activations;
    };

    run_run_loop(default_mode, 0.1);
    EXPECT_EQ(activations, 0);

    (void)write(fds[1], "x", 1);
    EXPECT(run_run_loop_until(default_mode, 0.5, [&] { return activations == 1; }));

    // The notifier re-arms: a second write fires it again.
    (void)write(fds[1], "y", 1);
    EXPECT(run_run_loop_until(default_mode, 0.5, [&] { return activations == 2; }));

    notifier->set_enabled(false);
    (void)write(fds[1], "z", 1);
    run_run_loop(default_mode, 0.15);
    EXPECT_EQ(activations, 2);

    notifier = nullptr;
    close(fds[0]);
    close(fds[1]);
}

TEST_CASE(read_notifier_fires_while_appkit_tracks_events)
{
    Core::EventLoop loop;
    int fds[2];
    VERIFY(pipe(fds) == 0);
    int activations = 0;
    RefPtr<Core::Notifier> notifier = Core::Notifier::construct(fds[0], Core::Notifier::Type::Read);
    notifier->on_activation = [&] {
        char byte;
        (void)read(fds[0], &byte, 1);
        ++activations;
    };

    (void)write(fds[1], "x", 1);
    EXPECT(run_run_loop_until(tracking_mode(), 0.5, [&] { return activations == 1; }));

    notifier = nullptr;
    close(fds[0]);
    close(fds[1]);
}

TEST_CASE(write_notifier_fires_when_writable)
{
    Core::EventLoop loop;
    int fds[2];
    VERIFY(pipe(fds) == 0);
    int activations = 0;
    RefPtr<Core::Notifier> notifier = Core::Notifier::construct(fds[1], Core::Notifier::Type::Write);
    notifier->on_activation = [&] {
        ++activations;
        notifier->set_enabled(false);
    };
    EXPECT(run_run_loop_until(default_mode, 0.5, [&] { return activations == 1; }));

    notifier = nullptr;
    close(fds[0]);
    close(fds[1]);
}

TEST_CASE(notifier_data_from_another_thread_wakes_the_sleeping_main_thread)
{
    Core::EventLoop loop;
    int fds[2];
    VERIFY(pipe(fds) == 0);
    int activations = 0;
    RefPtr<Core::Notifier> notifier = Core::Notifier::construct(fds[0], Core::Notifier::Type::Read);
    notifier->on_activation = [&] {
        char byte;
        (void)read(fds[0], &byte, 1);
        ++activations;
    };

    auto thread = Threading::Thread::construct("pipe writer"sv, [&] {
        usleep(50'000);
        (void)write(fds[1], "x", 1);
        return 0;
    });
    thread->start();

    auto start = MonotonicTime::now();
    auto activated = run_run_loop_until(default_mode, 2.0, [&] { return activations == 1; });
    auto activated_after = seconds_since(start);
    (void)thread->join();

    EXPECT(activated);
    EXPECT(activated_after < 0.5);

    notifier = nullptr;
    close(fds[0]);
    close(fds[1]);
}

// ---------------------------------------------------------------------------------------------------------------------
// Signals (WebView::ProcessMonitor learns that a helper died through SIGCHLD)

TEST_CASE(signal_handler_runs_on_the_main_run_loop)
{
    Core::EventLoop loop;
    signal(SIGUSR2, SIG_IGN);
    int calls = 0;
    int seen_signal = 0;
    auto id = Core::EventLoop::register_signal(SIGUSR2, [&](int signal_number) {
        ++calls;
        seen_signal = signal_number;
    });

    kill(getpid(), SIGUSR2); // NB: raise() is thread-directed on macOS, and kqueue sees only process signals.
    EXPECT(run_run_loop_until(default_mode, 0.5, [&] { return calls == 1; }));
    EXPECT_EQ(seen_signal, SIGUSR2);

    Core::EventLoop::unregister_signal(id);
    kill(getpid(), SIGUSR2); // NB: raise() is thread-directed on macOS, and kqueue sees only process signals.
    run_run_loop(default_mode, 0.15);
    EXPECT_EQ(calls, 1);
}

TEST_CASE(signal_handler_runs_while_appkit_tracks_events)
{
    Core::EventLoop loop;
    signal(SIGUSR2, SIG_IGN);
    int calls = 0;
    auto id = Core::EventLoop::register_signal(SIGUSR2, [&](int) { ++calls; });

    kill(getpid(), SIGUSR2); // NB: raise() is thread-directed on macOS, and kqueue sees only process signals.
    // A helper that dies while the user resizes the window must still be noticed, without waiting for the mouse-up.
    EXPECT(run_run_loop_until(tracking_mode(), 0.5, [&] { return calls == 1; }));

    Core::EventLoop::unregister_signal(id);
    run_run_loop(default_mode, 0.05);
}

TEST_CASE(sigchld_from_an_exiting_child_reaches_its_handler)
{
    Core::EventLoop loop;
    int calls = 0;
    auto id = Core::EventLoop::register_signal(SIGCHLD, [&](int) { ++calls; });

    auto pid = fork();
    VERIFY(pid >= 0);
    if (pid == 0)
        _exit(3);

    EXPECT(run_run_loop_until(default_mode, 1.0, [&] { return calls >= 1; }));
    int status = 0;
    EXPECT_EQ(waitpid(pid, &status, 0), pid);
    EXPECT(WIFEXITED(status) && WEXITSTATUS(status) == 3);

    Core::EventLoop::unregister_signal(id);
}

TEST_CASE(two_handlers_for_one_signal_both_run_and_one_can_remove_itself)
{
    Core::EventLoop loop;
    signal(SIGUSR2, SIG_IGN);
    int first = 0;
    int second = 0;
    int first_id = 0;
    first_id = Core::EventLoop::register_signal(SIGUSR2, [&](int) {
        ++first;
        Core::EventLoop::unregister_signal(first_id);
    });
    auto second_id = Core::EventLoop::register_signal(SIGUSR2, [&](int) { ++second; });

    kill(getpid(), SIGUSR2); // NB: raise() is thread-directed on macOS, and kqueue sees only process signals.
    EXPECT(run_run_loop_until(default_mode, 0.5, [&] { return first == 1 && second == 1; }));

    kill(getpid(), SIGUSR2); // NB: raise() is thread-directed on macOS, and kqueue sees only process signals.
    EXPECT(run_run_loop_until(default_mode, 0.5, [&] { return second == 2; }));
    EXPECT_EQ(first, 1);

    Core::EventLoop::unregister_signal(second_id);
}

// ---------------------------------------------------------------------------------------------------------------------
// Cost: work for one loop must not disturb the others or AppKit

TEST_CASE(posting_work_to_the_main_loop_does_not_wake_idle_worker_loops)
{
    Core::EventLoop loop;
    Mutex mutex;
    ConditionVariable condition { mutex };
    RefPtr<Core::WeakEventLoopReference> worker_loop;
    Atomic<int> worker_wakeups { 0 };

    auto thread = Threading::Thread::construct("idle worker"sv, [&] {
        Core::EventLoop worker;
        // Counts each time this idle thread's run loop wakes from its sleep.
        auto* observer = CFRunLoopObserverCreateWithHandler(kCFAllocatorDefault, kCFRunLoopAfterWaiting, true, 0,
            ^(CFRunLoopObserverRef, CFRunLoopActivity) { worker_wakeups++; });
        CFRunLoopAddObserver(CFRunLoopGetCurrent(), observer, kCFRunLoopCommonModes);
        {
            MutexLocker locker { mutex };
            worker_loop = Core::EventLoop::current_weak();
            condition.broadcast();
        }
        auto result = worker.exec();
        CFRunLoopRemoveObserver(CFRunLoopGetCurrent(), observer, kCFRunLoopCommonModes);
        CFRelease(observer);
        return result;
    });
    thread->start();
    {
        MutexLocker locker { mutex };
        condition.wait_while([&] { return !worker_loop; });
    }
    usleep(100'000);
    auto wakeups_before = worker_wakeups.load();

    // The main thread does its own work: 1000 deferred calls, as a busy IPC connection would.
    int ran = 0;
    for (int i = 0; i < 1000; ++i)
        Core::deferred_invoke([&] { ++ran; });
    EXPECT(run_run_loop_until(default_mode, 2.0, [&] { return ran == 1000; }));
    usleep(50'000);
    auto wakeups = worker_wakeups.load() - wakeups_before;

    {
        auto strong = worker_loop->take();
        VERIFY(strong);
        strong->quit(0);
    }
    (void)thread->join();

    // Unix's did_post_event() wakes nobody. The idle worker has no reason to wake at all; allow a little noise.
    EXPECT(wakeups <= 5);
    if (wakeups > 5)
        warnln("idle worker woke {} times while the main thread ran 1000 deferred calls", wakeups);
}

TEST_CASE(cross_thread_posting_under_loop_churn_delivers_everything_without_deadlock)
{
    // did_post_event() takes the live-loops lock, then each queue's lock. Hammer it from several threads, while other
    // threads create and destroy loops (which take the live-loops lock), and check that every call lands and none hang.
    Core::EventLoop loop;
    auto main_loop = Core::EventLoop::current_weak();
    constexpr int poster_count = 4;
    constexpr int posts_per_poster = 2000;
    Atomic<int> delivered_to_main { 0 };
    Atomic<int> delivered_to_workers { 0 };
    Atomic<bool> stop_churn { false };

    // Long-lived worker loops that receive posts.
    Vector<NonnullRefPtr<Threading::Thread>> receivers;
    Vector<RefPtr<Core::WeakEventLoopReference>> receiver_loops;
    Mutex mutex;
    ConditionVariable condition { mutex };
    receiver_loops.resize(2);
    for (int i = 0; i < 2; ++i) {
        auto thread = Threading::Thread::construct("receiver"sv, [&, i] {
            Core::EventLoop worker;
            {
                MutexLocker locker { mutex };
                receiver_loops[i] = Core::EventLoop::current_weak();
                condition.broadcast();
            }
            return worker.exec();
        });
        thread->start();
        receivers.append(thread);
    }
    {
        MutexLocker locker { mutex };
        condition.wait_while([&] { return !receiver_loops[0] || !receiver_loops[1]; });
    }

    // Churn: loops born and destroyed all the time.
    auto churn = Threading::Thread::construct("churn"sv, [&] {
        while (!stop_churn.load()) {
            Core::EventLoop short_lived;
            Core::deferred_invoke([] { });
            short_lived.pump(Core::EventLoop::WaitMode::PollForEvents);
        }
        return 0;
    });
    churn->start();

    Vector<NonnullRefPtr<Threading::Thread>> posters;
    for (int p = 0; p < poster_count; ++p) {
        auto thread = Threading::Thread::construct("poster"sv, [&, p] {
            for (int i = 0; i < posts_per_poster; ++i) {
                if (i % 2 == 0) {
                    main_loop->deferred_invoke([&] { delivered_to_main++; });
                } else {
                    receiver_loops[(p + i) % 2]->deferred_invoke([&] { delivered_to_workers++; });
                }
            }
            return 0;
        });
        thread->start();
        posters.append(thread);
    }

    auto all_main = poster_count * posts_per_poster / 2;
    auto all_workers = poster_count * posts_per_poster / 2;
    auto finished = run_run_loop_until(default_mode, 20.0, [&] {
        return delivered_to_main.load() == all_main && delivered_to_workers.load() == all_workers;
    });
    for (auto& thread : posters)
        (void)thread->join();
    stop_churn = true;
    (void)churn->join();
    for (auto& weak : receiver_loops) {
        auto strong = weak->take();
        VERIFY(strong);
        strong->quit(0);
    }
    for (auto& thread : receivers)
        (void)thread->join();

    EXPECT(finished);
    EXPECT_EQ(delivered_to_main.load(), all_main);
    EXPECT_EQ(delivered_to_workers.load(), all_workers);
}

TEST_CASE(timers_with_no_pump_waiting_leave_no_events_in_the_appkit_queue)
{
    Core::EventLoop loop;
    make_main_loop(loop);
    // Drain anything earlier tests left behind. NB: socket_notifier() posts one application event per fd activation
    // (upstream's AppKit design), and a posted event only becomes visible once the run loop has turned, so wait a little.
    while ([NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.05] inMode:NSDefaultRunLoopMode dequeue:YES]) { }

    int fired = 0;
    auto timer = Core::Timer::create_repeating(AK::Duration::from_milliseconds(10), [&] { ++fired; });
    timer->start();
    // AppKit tracking a menu or a resize runs the run loop like this, with nobody inside pump().
    run_run_loop(tracking_mode(), 0.3);
    timer->stop();
    EXPECT(fired >= 15);

    int stray = 0;
    while ([NSApp nextEventMatchingMask:NSEventMaskApplicationDefined untilDate:[NSDate distantPast] inMode:NSEventTrackingRunLoopMode dequeue:YES])
        ++stray;
    EXPECT_EQ(stray, 0);
}

// ---------------------------------------------------------------------------------------------------------------------
// The main loop (the one SwiftUI's app drives) and worker loops

TEST_CASE(spin_until_on_the_main_thread_finishes)
{
    Core::EventLoop loop;
    bool done = false;
    auto timer = Core::Timer::create_single_shot(AK::Duration::from_milliseconds(30), [&] { done = true; });
    timer->start();

    auto start = MonotonicTime::now();
    loop.spin_until([&] { return done; });
    EXPECT(done);
    // The timer fires at 30 ms; spin_until must notice then, not when something unrelated next wakes the run loop.
    EXPECT(seconds_since(start) < 0.25);
}

TEST_CASE(main_loop_does_not_report_exit_before_anyone_asked)
{
    Core::EventLoop loop;
    make_main_loop(loop);
    // initializePlatform runs in the App's init(), before AppKit's run loop starts. Nothing has asked to exit.
    EXPECT(!loop.was_exit_requested());
}

TEST_CASE(main_loop_exec_returns_the_quit_code)
{
    Core::EventLoop loop;
    make_main_loop(loop);
    auto timer = Core::Timer::create_single_shot(AK::Duration::from_milliseconds(50), [&] { loop.quit(7); });
    timer->start();

    // Watchdog: if quit() leaves [NSApp run] waiting for an event, post one after 3 s so the suite fails, not hangs.
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 3 * NSEC_PER_SEC), dispatch_get_main_queue(), ^{
        [NSApp stop:nil];
        [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeApplicationDefined location:NSZeroPoint modifierFlags:0 timestamp:0 windowNumber:0 context:nil subtype:0 data1:0 data2:0] atStart:YES];
    });
    auto start = MonotonicTime::now();
    auto exit_code = loop.exec();
    auto returned_after = seconds_since(start);
    EXPECT_EQ(exit_code, 7);
    // quit() at 50 ms must end exec() soon after, without waiting for user input.
    EXPECT(returned_after < 1.0);
    EXPECT(loop.was_exit_requested());
}

TEST_CASE(main_loop_pump_without_waiting_returns_at_once_and_runs_deferred_work)
{
    Core::EventLoop loop;
    make_main_loop(loop);
    bool ran = false;
    Core::deferred_invoke([&] { ran = true; });

    auto start = MonotonicTime::now();
    loop.pump(Core::EventLoop::WaitMode::PollForEvents);
    EXPECT(seconds_since(start) < 0.1);
    EXPECT(ran);
}

TEST_CASE(worker_thread_timer_fires_on_the_worker_thread)
{
    Atomic<bool> fired_on_worker { false };
    Atomic<bool> fired_on_main { false };
    RefPtr<Core::WeakEventLoopReference> worker_loop;
    Atomic<bool> ready { false };

    auto thread = Threading::Thread::construct("worker loop"sv, [&] {
        Core::EventLoop loop;
        worker_loop = Core::EventLoop::current_weak();
        auto timer = Core::Timer::create_single_shot(AK::Duration::from_milliseconds(30), [&] {
            if (pthread_main_np())
                fired_on_main = true;
            else
                fired_on_worker = true;
            loop.quit(5);
        });
        timer->start();
        ready = true;
        return loop.exec();
    });
    thread->start();

    auto exit_code = MUST(thread->join<void*>());
    EXPECT(fired_on_worker.load());
    EXPECT(!fired_on_main.load());
    EXPECT_EQ(reinterpret_cast<intptr_t>(exit_code), 5);
}

TEST_CASE(worker_loop_quit_from_main_thread_wakes_and_exits)
{
    Mutex mutex;
    ConditionVariable condition { mutex };
    RefPtr<Core::WeakEventLoopReference> worker_loop;

    auto thread = Threading::Thread::construct("idle worker"sv, [&] {
        Core::EventLoop loop;
        {
            MutexLocker locker { mutex };
            worker_loop = Core::EventLoop::current_weak();
            condition.broadcast();
        }
        return loop.exec();
    });
    thread->start();
    {
        MutexLocker locker { mutex };
        condition.wait_while([&] { return !worker_loop; });
    }
    usleep(50'000); // let it fall asleep in its run loop

    auto start = MonotonicTime::now();
    {
        auto strong = worker_loop->take();
        VERIFY(strong);
        strong->quit(9);
    }
    auto exit_code = MUST(thread->join<void*>());
    EXPECT_EQ(reinterpret_cast<intptr_t>(exit_code), 9);
    EXPECT(seconds_since(start) < 0.5);
}
