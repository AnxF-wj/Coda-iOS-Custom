import Foundation

// MARK: - Concurrency time compatibility (iOS 15)
//
// `Duration`, `ContinuousClock` and `Task.sleep(for:)` are iOS 16+/macOS 13+.
// The app's timing code uses their familiar surface; these value types provide
// the same operations on top of `DispatchTime` and `Task.sleep(nanoseconds:)`
// so playback, sync and auto-mix logic run unchanged on iOS 15.7.

struct CompatDuration: Comparable, Hashable, Sendable {
    let timeInterval: Double

    init(timeInterval: Double) {
        self.timeInterval = timeInterval
    }

    static let zero = CompatDuration(timeInterval: 0)

    static func seconds(_ value: Double) -> CompatDuration {
        CompatDuration(timeInterval: value)
    }

    static func seconds(_ value: Int) -> CompatDuration {
        CompatDuration(timeInterval: Double(value))
    }

    static func milliseconds(_ value: Double) -> CompatDuration {
        CompatDuration(timeInterval: value / 1000)
    }

    static func milliseconds(_ value: Int) -> CompatDuration {
        CompatDuration(timeInterval: Double(value) / 1000)
    }

    var milliseconds: Double { timeInterval * 1000 }

    var components: (seconds: Int64, attoseconds: Int64) {
        let whole = timeInterval.rounded(.towardZero)
        let fraction = timeInterval - whole
        return (Int64(whole), Int64(fraction * 1_000_000_000_000_000_000))
    }

    static func + (lhs: CompatDuration, rhs: CompatDuration) -> CompatDuration {
        CompatDuration(timeInterval: lhs.timeInterval + rhs.timeInterval)
    }

    static func - (lhs: CompatDuration, rhs: CompatDuration) -> CompatDuration {
        CompatDuration(timeInterval: lhs.timeInterval - rhs.timeInterval)
    }

    static func += (lhs: inout CompatDuration, rhs: CompatDuration) {
        lhs = lhs + rhs
    }

    static func < (lhs: CompatDuration, rhs: CompatDuration) -> Bool {
        lhs.timeInterval < rhs.timeInterval
    }
}

typealias Duration = CompatDuration

struct CompatContinuousClock: Sendable {
    struct Instant: Comparable, Hashable, Sendable {
        let timeInterval: Double

        init(timeInterval: Double) {
            self.timeInterval = timeInterval
        }

        static var now: Instant {
            Instant(timeInterval: Double(DispatchTime.now().uptimeNanoseconds) / 1_000_000_000)
        }

        func advanced(by duration: CompatDuration) -> Instant {
            Instant(timeInterval: timeInterval + duration.timeInterval)
        }

        func duration(to other: Instant) -> CompatDuration {
            CompatDuration(timeInterval: other.timeInterval - timeInterval)
        }

        static func + (lhs: Instant, rhs: CompatDuration) -> Instant {
            lhs.advanced(by: rhs)
        }

        static func - (lhs: Instant, rhs: Instant) -> CompatDuration {
            CompatDuration(timeInterval: lhs.timeInterval - rhs.timeInterval)
        }

        static func < (lhs: Instant, rhs: Instant) -> Bool {
            lhs.timeInterval < rhs.timeInterval
        }
    }

    init() {}

    var now: Instant { Instant.now }

    static var now: Instant { Instant.now }

    var minimumResolution: CompatDuration { CompatDuration(timeInterval: 1e-9) }

    func sleep(until deadline: Instant, tolerance: CompatDuration? = nil) async throws {
        let remaining = Instant.now.duration(to: deadline)
        if remaining.timeInterval > 0 {
            try await Task<Never, Never>.compatSleep(for: remaining)
        }
    }

    func measure<T>(_ body: () throws -> T) rethrows -> (duration: CompatDuration, value: T) {
        let start = Instant.now
        let value = try body()
        return (start.duration(to: Instant.now), value)
    }
}

typealias ContinuousClock = CompatContinuousClock

extension Task where Success == Never, Failure == Never {
    static func compatSleep(for duration: CompatDuration) async throws {
        let clamped = min(max(0, duration.timeInterval), 1_000_000_000)
        let nanoseconds = UInt64(clamped * 1_000_000_000)
        try await Task<Never, Never>.sleep(nanoseconds: nanoseconds)
    }

    static func compatSleep(until instant: CompatContinuousClock.Instant) async throws {
        let remaining = CompatContinuousClock.Instant.now.duration(to: instant)
        if remaining.timeInterval > 0 {
            try await compatSleep(for: remaining)
        }
    }
}
