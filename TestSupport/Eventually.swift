import XCTest

@MainActor
func eventually(
    file: StaticString = #filePath,
    line: UInt = #line,
    _ condition: @MainActor () async -> Bool
) async {
    let deadline = ContinuousClock.now + .seconds(5)
    repeat {
        if await condition() { return }
        do {
            try await Task.sleep(for: .milliseconds(10))
        } catch {
            XCTFail("Waiting for the condition was cancelled", file: file, line: line)
            return
        }
    } while ContinuousClock.now < deadline
    XCTFail("Condition did not become true within 5 seconds", file: file, line: line)
}
