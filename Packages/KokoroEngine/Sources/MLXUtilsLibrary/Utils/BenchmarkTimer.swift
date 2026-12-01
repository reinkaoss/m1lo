// Milo: upstream KokoroSwift (pinned to MLXUtilsLibrary 0.0.6) calls BenchmarkTimer, which the vendored
// MLXUtilsLibrary commit no longer has. This is a minimal stand-in that records wall-clock timings.
import Foundation

public enum BenchmarkTimer {
    nonisolated(unsafe) private static var started: [String: Date] = [:]
    nonisolated(unsafe) private static var elapsed: [String: TimeInterval] = [:]
    private static let lock = NSLock()

    public static func reset() { lock.withLock { started = [:]; elapsed = [:] } }

    @discardableResult
    public static func startTimer(_ name: String) -> String { lock.withLock { started[name] = Date() }; return name }

    @discardableResult
    public static func stopTimer(_ name: String) -> TimeInterval {
        lock.withLock {
            let t = started[name].map { Date().timeIntervalSince($0) } ?? 0
            elapsed[name] = t
            return t
        }
    }

    public static func print() {}
    public static func seconds(_ name: String) -> TimeInterval { lock.withLock { elapsed[name] ?? 0 } }
}
