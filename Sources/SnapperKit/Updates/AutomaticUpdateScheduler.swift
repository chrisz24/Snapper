import AppKit

/// Poll the daily due date throughout a long-running menu-bar session, and on wake.
/// The checker owns preferences and the last successful check; this only supplies opportunities.
@MainActor
final class AutomaticUpdateScheduler {
    private var loop: Task<Void, Never>?
    private var check: Task<Void, Never>?
    private var wakeObserver: NSObjectProtocol?
    private let center: NotificationCenter
    private let initialDelay: UInt64
    private let pollInterval: UInt64
    private let action: @MainActor () async -> Void

    init(center: NotificationCenter = NSWorkspace.shared.notificationCenter,
         initialDelay: UInt64 = 5_000_000_000,
         pollInterval: UInt64 = 900_000_000_000,
         action: @escaping @MainActor () async -> Void) {
        self.center = center
        self.initialDelay = initialDelay
        self.pollInterval = pollInterval
        self.action = action
    }

    func start() {
        guard loop == nil else { return }
        wakeObserver = center.addObserver(forName: NSWorkspace.didWakeNotification,
                                          object: nil, queue: .main) { [weak self] _ in
            Task { @MainActor [weak self] in
                guard self?.loop != nil else { return }
                self?.checkNow()
            }
        }
        loop = Task { [weak self, initialDelay, pollInterval] in
            do {
                try await Task.sleep(nanoseconds: initialDelay)
                while !Task.isCancelled {
                    self?.checkNow()
                    try await Task.sleep(nanoseconds: pollInterval)
                }
            } catch { /* Cancellation on shutdown. */ }
        }
    }

    /// Which check `check` refers to. A check abandoned by `stop()` can still be running when
    /// `start()` begins a new one, and when it finishes it must not clear the new one's handle —
    /// that would let the next poll or wake start a second, overlapping check.
    private var generation = 0

    private func checkNow() {
        guard check == nil else { return }
        generation += 1
        let mine = generation
        check = Task { [weak self, action] in
            await action()
            guard let self, self.generation == mine else { return }
            self.check = nil
        }
    }

    func stop() {
        loop?.cancel()
        loop = nil
        check?.cancel()
        check = nil
        generation += 1
        if let wakeObserver { center.removeObserver(wakeObserver) }
        wakeObserver = nil
    }

    deinit {
        loop?.cancel()
        check?.cancel()
        if let wakeObserver { center.removeObserver(wakeObserver) }
    }
}
