import XCTest
import FUnlockCore

/// 回归：UnfairLock 堆分配 os_unfair_lock 后并发争用不得丢更新，抛错时也必须解锁。
final class UnfairLockContentionTests: XCTestCase {
    private final class Counter: @unchecked Sendable {
        var value = 0
    }

    func testConcurrentIncrementsAreSerialized() {
        let lock = UnfairLock()
        let counter = Counter()
        let workers = 8
        let iterations = 10_000
        DispatchQueue.concurrentPerform(iterations: workers) { _ in
            for _ in 0..<iterations {
                lock.withLock { counter.value += 1 }
            }
        }
        XCTAssertEqual(counter.value, workers * iterations)
    }

    func testWithLockReleasesOnThrow() {
        let lock = UnfairLock()
        struct Boom: Error {}
        XCTAssertThrowsError(try lock.withLock { throw Boom() })
        // 若锁未释放，第二次加锁会死锁导致测试超时
        XCTAssertTrue(lock.withLock { true })
    }
}
