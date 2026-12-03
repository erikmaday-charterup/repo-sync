import Foundation
import XCTest

// Polls `condition` on the main actor. When `timeout` passes first, the test fails here, naming what never happened, rather than
// going on and failing somewhere far from the cause. The limit is generous so a loaded Mac is slow, never failing.
@MainActor
@discardableResult
func waitUntil(
    _ what: @autoclosure () -> String, timeout: TimeInterval = 60, file: StaticString = #filePath, line: UInt = #line,
    _ condition: () -> Bool
) async -> Bool {
    let deadline = Date().addingTimeInterval(timeout)
    while !condition() {
        guard Date() < deadline else {
            XCTFail("Waited \(Int(timeout)) s for \(what()), and it never happened", file: file, line: line)
            return false
        }
        try? await Task.sleep(nanoseconds: 10_000_000)
    }
    return true
}
