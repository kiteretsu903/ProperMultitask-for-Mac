import AppKit
import XCTest
@testable import MacTaskbar

final class WindowNotificationTransportTests: XCTestCase {
    private final class Calls {
        private let lock = NSLock()
        private var entries: [String] = []
        func append(_ value: String) -> Int {
            lock.lock(); defer { lock.unlock() }
            entries.append(value); return entries.count
        }
        var values: [String] { lock.lock(); defer { lock.unlock() }; return entries }
    }

    @MainActor func testSlowRegistrationLeavesMainRunLoopResponsiveAndDoesNotDuplicatePendingWork() async throws {
        _ = NSApplication.shared
        let entered = expectation(description:"IPC entered"), pulse = expectation(description:"main run loop remains responsive")
        let release = DispatchSemaphore(value:0), calls = Calls()
        let transport = WindowNotificationTransport(add: { _,_,_,_ in
            XCTAssertFalse(Thread.isMainThread)
            if calls.append("add") == 1 { entered.fulfill(); _ = release.wait(timeout:.now()+2) }
            return .success
        })
        let service = WindowService(notificationTransport:transport)
        defer { release.signal(); service.resetObservers() }
        service.observeApplicationEarly(getpid())
        await fulfillment(of:[entered],timeout:1)
        // Repeated scans/startup retries must coalesce an in-flight registration.
        for _ in 0..<8 { service.observeApplicationEarly(getpid()) }
        DispatchQueue.main.asyncAfter(deadline:.now()+0.05) { pulse.fulfill() }
        await fulfillment(of:[pulse],timeout:0.3)
        XCTAssertEqual(calls.values.count,1)
        release.signal()
        try await Task.sleep(nanoseconds:450_000_000)
        XCTAssertEqual(calls.values.count,4)
    }

    @MainActor func testResetRejectsLateFailureAndKeepsReplacementRegistration() async throws {
        _ = NSApplication.shared
        let entered = expectation(description:"old IPC entered")
        let release = DispatchSemaphore(value:0), calls = Calls()
        let transport = WindowNotificationTransport(add: { _,_,_,_ in
            let index = calls.append("add")
            if index == 1 { entered.fulfill(); _ = release.wait(timeout:.now()+2) }
            return index == 1 ? .cannotComplete : .success
        })
        let service = WindowService(notificationTransport:transport)
        defer { release.signal(); service.resetObservers() }
        service.observeApplicationEarly(getpid())
        await fulfillment(of:[entered],timeout:1)
        service.resetObservers()
        service.observeApplicationEarly(getpid())
        release.signal()
        try await Task.sleep(nanoseconds:650_000_000)
        // Only the old IPC already in progress may finish. Three queued old
        // requests are cancelled, and cannot delay or retry over the replacement.
        XCTAssertEqual(calls.values.count,5)
    }

    @MainActor func testCancelledBacklogDoesNotEnterAXBeforeReplacement() async throws {
        var observer: AXObserver?
        XCTAssertEqual(AXObserverCreate(getpid(), { _,_,_,_ in },&observer),.success)
        let observerValue = try XCTUnwrap(observer)
        let element = AXUIElementCreateApplication(getpid()), calls = Calls()
        let entered = expectation(description:"first registration entered AX")
        let replacement = expectation(description:"replacement passed retired backlog")
        let release = DispatchSemaphore(value:0), lifetime = WindowNotificationLifetime()
        defer { release.signal() }
        let transport = WindowNotificationTransport(add: { _,_,name,_ in
            let index = calls.append(name as String)
            if index == 1 { entered.fulfill(); _ = release.wait(timeout:.now()+2) }
            return .success
        })
        let context = Unmanaged.passUnretained(self).toOpaque()
        transport.register(observerValue,element:element,name:"current",context:context,lifetime:lifetime) { _ in }
        await fulfillment(of:[entered],timeout:1)
        // Closing/resetting a many-window app used to leave all of these queued
        // IPCs ahead of the new observer, even though every result was stale.
        for index in 0..<48 {
            transport.register(observerValue,element:element,name:"retired-\(index)",context:context,lifetime:lifetime) { _ in
                XCTFail("A retired queued registration should never complete")
            }
        }
        lifetime.cancel()
        transport.register(observerValue,element:element,name:"replacement",context:context) { _ in replacement.fulfill() }
        release.signal()
        await fulfillment(of:[replacement],timeout:1)
        XCTAssertEqual(calls.values,["current","replacement"])
    }

    @MainActor func testRemovalStaysOffMainAndFollowsPendingAdd() async throws {
        var observer: AXObserver?
        let error = AXObserverCreate(getpid(), { _,_,_,_ in },&observer)
        XCTAssertEqual(error,.success)
        let observerValue = try XCTUnwrap(observer)
        let element = AXUIElementCreateApplication(getpid()), calls = Calls()
        let entered = expectation(description:"add started"), removed = expectation(description:"remove completed")
        let completed = expectation(description:"completion on main")
        let release = DispatchSemaphore(value:0)
        defer { release.signal() }
        let transport = WindowNotificationTransport(add: { _,_,_,_ in
            XCTAssertFalse(Thread.isMainThread)
            _ = calls.append("add"); entered.fulfill(); _ = release.wait(timeout:.now()+2)
            return .success
        },remove: { _,_,_ in
            XCTAssertFalse(Thread.isMainThread)
            _ = calls.append("remove"); removed.fulfill(); return .success
        })
        transport.register(observerValue,element:element,name:kAXWindowCreatedNotification,
                           context:Unmanaged.passUnretained(self).toOpaque()) { error in
            XCTAssertTrue(Thread.isMainThread); XCTAssertEqual(error,.success); completed.fulfill()
        }
        await fulfillment(of:[entered],timeout:1)
        transport.unregister(observerValue,element:element,name:kAXWindowCreatedNotification)
        XCTAssertEqual(calls.values,["add"])
        release.signal()
        await fulfillment(of:[removed,completed],timeout:1)
        XCTAssertEqual(calls.values,["add","remove"])
    }
}
