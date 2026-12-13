import XCTest
import FUnlockCore

/// CORE-P2-5 回归：冷启动首包必须以实测值初始化（不得被 -60 dBm 默认先验拉高）；
/// deviceClose 清空时间窗后仍须凭 lastProcessedAt 识别 >30s 中断并重置估计。
final class SignalPipelineColdStartTests: XCTestCase {
    func testColdStartFirstSampleUsesRawMeasurementNotDefaultPrior() {
        var pipeline = SignalPipeline()
        XCTAssertEqual(pipeline.kalmanEstimate, -60.0, "先验仍为 -60，仅首包必须对齐实测")
        let now = Date(timeIntervalSince1970: 1_000)
        let decision = pipeline.process(rssi: -82, source: .scanning, now: now)
        XCTAssertEqual(decision.kalmanEstimate, -82.0, accuracy: 0.001,
                       "低解锁阈值场景首包 -82 dBm 不得被 -60 先验拉高到误解锁区间")
        XCTAssertEqual(decision.effectiveRSSI, -82.0, accuracy: 0.001)
    }

    func testDeviceCloseWindowClearStillResetsAfterOver30sInterruption() {
        var pipeline = SignalPipeline()
        let t0 = Date(timeIntervalSince1970: 2_000)
        for i in 0..<6 {
            let t = t0.addingTimeInterval(Double(i) * 0.5)
            _ = pipeline.process(rssi: -55 - i * 5, source: .connected, now: t)
        }
        // 模拟 deviceClose：清空窗口但保留 lastProcessedAt（生产路径行为）
        pipeline.latestRSSIs.removeAll()
        pipeline.rssiTimestamps.removeAll()
        XCTAssertNotNil(pipeline.lastProcessedAt)
        let tReturn = t0.addingTimeInterval(50)
        let decision = pipeline.process(rssi: -50, source: .connected, now: tReturn)
        XCTAssertEqual(decision.kalmanEstimate, -50.0, accuracy: 0.5,
                       "清窗后 >30s 恢复仍须重置 Kalman，不得沿用陈旧估计")
        XCTAssertGreaterThanOrEqual(decision.slope, -0.5)
    }
}
