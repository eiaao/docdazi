import Foundation

/// The quickest of a few runs: other work on the machine only ever adds time.
func quickest(of runs: Int = 5, _ work: () throws -> Void) rethrows -> TimeInterval {
    var best = TimeInterval.infinity
    for _ in 0..<runs {
        let start = Date()
        try work()
        best = min(best, Date().timeIntervalSince(start))
    }
    return best
}
