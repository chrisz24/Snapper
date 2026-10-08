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
        print("Update scheduler checks passed: periodic, no overlap, idempotent start, stop, wake")
    }
}
