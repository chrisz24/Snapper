import AppKit

@main
struct UpdateSchedulerCheck {
    @MainActor static func main() async throws {
        let center = NotificationCenter()
        var calls = 0
        var active = 0
        var maxActive = 0
        let scheduler = AutomaticUpdateScheduler(center: center, initialDelay: 10_000_000,
                                                 pollInterval: 10_000_000) {
            calls += 1
            active += 1
            maxActive = max(maxActive, active)
            try? await Task.sleep(nanoseconds: 30_000_000)
            active -= 1
        }
        scheduler.start()
        scheduler.start()
        try await Task.sleep(nanoseconds: 130_000_000)
        precondition(calls >= 2, "Must recheck without relaunch")
        precondition(maxActive == 1, "Checks must not overlap")
        scheduler.stop()
        try await Task.sleep(nanoseconds: 20_000_000)
        let stoppedCount = calls
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(nanoseconds: 30_000_000)
        precondition(calls == stoppedCount, "Stopping must remove wake handler and timer")

        var wakes = 0
        let wakeScheduler = AutomaticUpdateScheduler(center: center, initialDelay: 60_000_000_000,
                                                     pollInterval: 60_000_000_000) { wakes += 1 }
        wakeScheduler.start()
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(nanoseconds: 30_000_000)
        precondition(wakes == 1, "Wake must trigger a check before the next poll")
        wakeScheduler.stop()

        // A check abandoned by stop() keeps running — cancellation is only a request — and when it
        // finishes it must not clear the handle of the check that a later start() began. If it
        // did, the next wake would start a second check alongside the first.
        var restartCalls = 0
        var restartActive = 0
        var restartMaxActive = 0
        let restarted = AutomaticUpdateScheduler(center: center, initialDelay: 10_000_000,
                                                 pollInterval: 60_000_000_000) {
            restartCalls += 1
            restartActive += 1
            restartMaxActive = max(restartMaxActive, restartActive)
            // Deliberately ignores cancellation, as a network request in flight would.
            await withCheckedContinuation { (done: CheckedContinuation<Void, Never>) in
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.2) { done.resume() }
            }
            restartActive -= 1
        }
        restarted.start()                                   // first check: ~10 ms to ~210 ms
        try await Task.sleep(nanoseconds: 50_000_000)
        restarted.stop()
        restarted.start()                                   // second check: ~60 ms to ~260 ms
        try await Task.sleep(nanoseconds: 180_000_000)      // the first one has now finished
        center.post(name: NSWorkspace.didWakeNotification, object: nil)
        try await Task.sleep(nanoseconds: 20_000_000)
        precondition(restartCalls == 2, "A stale check must not clear the new check's handle")
        restarted.stop()
        print("Update scheduler checks passed: periodic, no overlap, idempotent start, stop, wake, restart")
    }
}
