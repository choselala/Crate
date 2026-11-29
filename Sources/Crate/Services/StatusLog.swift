import Foundation
import Observation

/// The chyron: a running, honest account of what the search is doing.
/// Progress is steps finished / steps known, so the bar never lies about how far along it is.
@MainActor @Observable
final class StatusLog {
    struct Line: Identifiable, Hashable {
        let id = UUID()
        let time = Date()
        let text: String
        let isError: Bool
    }

    private(set) var lines: [Line] = []
    private(set) var stepsDone = 0
    private(set) var stepsTotal = 0
    private(set) var started: Date?
    var isActive: Bool { stepsTotal > 0 && stepsDone < stepsTotal }

    var progress: Double { stepsTotal == 0 ? 0 : Double(stepsDone) / Double(stepsTotal) }
    var current: String { lines.last?.text ?? "Ready" }

    func begin(steps: Int, _ text: String) {
        stepsDone = 0
        stepsTotal = steps
        started = Date()
        say(text)
    }

    func addSteps(_ n: Int) { stepsTotal += n }

    func step(_ text: String) {
        stepsDone = min(stepsDone + 1, stepsTotal)
        say(text)
    }

    func say(_ text: String, error: Bool = false) {
        lines.append(Line(text: text, isError: error))
        if lines.count > 300 { lines.removeFirst(lines.count - 300) }
    }

    func finish(_ text: String) {
        stepsDone = stepsTotal
        let secs = started.map { Date().timeIntervalSince($0) } ?? 0
        say(String(format: "%@ · %.1f s", text, secs))
    }
}
