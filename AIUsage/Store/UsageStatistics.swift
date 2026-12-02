import Foundation

/// Statistics over the samples of one series, oldest first.
enum UsageStatistics {
    /// Longer gaps mean the app was not running: their usage has no known hour.
    static let maxGap: TimeInterval = 2 * 3_600
    /// A drop this large starts a new cycle even when the reset date is unknown.
    static let cycleDropThreshold: Double = 5

    struct Cycle: Equatable, Identifiable {
        let start: Date
        let end: Date
        let resetsAt: Date?
        let peak: Double
        /// When usage first reached 100% in this cycle.
        let fullAt: Date?

        var id: Date { start }
    }

    struct HourCell: Hashable {
        /// 1 = Sunday, as `Calendar` numbers weekdays.
        let weekday: Int
        let hour: Int
    }

    static func cycles(_ samples: [UsageSample]) -> [Cycle] {
        var cycles: [Cycle] = []
        var current: [UsageSample] = []

        func close() {
            guard let first = current.first, let last = current.last else { return }
            cycles.append(Cycle(
                start: first.time,
                end: last.time,
                resetsAt: last.resetsAt,
                peak: current.map(\.usedPercent).max() ?? 0,
                fullAt: current.first { $0.usedPercent >= 100 }?.time
            ))
            current = []
        }

        for sample in samples {
            if let previous = current.last, startsNewCycle(previous, sample) {
                close()
            }
            current.append(sample)
        }
        close()
        return cycles
    }

    static func timesFull(_ samples: [UsageSample]) -> [Cycle] {
        cycles(samples).filter { $0.fullAt != nil }
    }

    /// Percentage points used, by weekday and hour of the later sample of each
    /// pair within a cycle. Pairs further apart than `maxGap` are skipped.
    static func hourlyUsage(
        _ samples: [UsageSample],
        calendar: Calendar = .current
    ) -> [HourCell: Double] {
        var usage: [HourCell: Double] = [:]
        for (previous, sample) in zip(samples, samples.dropFirst()) {
            guard !startsNewCycle(previous, sample),
                  sample.time.timeIntervalSince(previous.time) <= maxGap else { continue }
            let delta = sample.usedPercent - previous.usedPercent
            guard delta > 0 else { continue }
            let parts = calendar.dateComponents([.weekday, .hour], from: sample.time)
            guard let weekday = parts.weekday, let hour = parts.hour else { continue }
            usage[HourCell(weekday: weekday, hour: hour), default: 0] += delta
        }
        return usage
    }

    private static func startsNewCycle(_ previous: UsageSample, _ sample: UsageSample) -> Bool {
        if let lhs = previous.resetsAt, let rhs = sample.resetsAt,
           !UsageHistory.sameReset(lhs, rhs) {
            return true
        }
        return previous.usedPercent - sample.usedPercent >= cycleDropThreshold
    }
}
