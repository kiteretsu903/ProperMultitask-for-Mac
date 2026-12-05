import AppKit
import TaskbarCore
import XCTest
@testable import MacTaskbar

final class StateFileWriterTests: XCTestCase {
    private final class WrittenValues: @unchecked Sendable {
        private let lock = NSLock()
        private var stored: [Int] = []
        func append(_ value: Int) { lock.lock(); stored.append(value); lock.unlock() }
        var values: [Int] { lock.lock(); defer { lock.unlock() }; return stored }
    }

    @MainActor func testFailedWriteCallsFailureHandlerAndTheNextSubmissionRetries() async {
        enum Failure: Error { case disk }
        let values = WrittenValues()
        let writer = StateFileWriter<Int>(label: "test.state-writer.failure") { value in
            values.append(value)
            if values.values.count == 1 { throw Failure.disk }
        }
        var failures = 0
        writer.onFailure = { error in
            XCTAssertTrue(error is Failure)
            failures += 1
        }
        writer.submit(7)
        await writer.flush()
        XCTAssertEqual(failures,1)
        writer.submit(7)
        await writer.flush()
        XCTAssertEqual(values.values,[7,7])
    }

}
