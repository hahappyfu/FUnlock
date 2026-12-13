import XCTest
@testable import FUnlockUI

final class FUnlockUITests: XCTestCase {

    func testUIToneCaseCount() {
        XCTAssertEqual(UITone.allCases, [.safe, .amber, .danger, .accent, .neutral])
    }

    func testSignalStrengthBarsClamping() {
        XCTAssertEqual(SignalStrengthBars.clampedLevel(-2), 0)
        XCTAssertEqual(SignalStrengthBars.clampedLevel(0), 0)
        XCTAssertEqual(SignalStrengthBars.clampedLevel(3), 3)
        XCTAssertEqual(SignalStrengthBars.clampedLevel(5), 5)
        XCTAssertEqual(SignalStrengthBars.clampedLevel(9), 5)
    }

    func testDesignGridTokens() {
        XCTAssertEqual(FUnlockDesign.Space.xxs, 4)
        XCTAssertEqual(FUnlockDesign.Space.xs, 8)
        XCTAssertEqual(FUnlockDesign.Space.md, 16)
        XCTAssertEqual(FUnlockDesign.Radius.sm, 6)
        XCTAssertEqual(FUnlockDesign.Radius.lg, 12)
    }

    func testValueTypesEquatable() {
        let heroA = DeviceHeroData(
            deviceName: "Apple Watch Series 7",
            deviceIcon: "applewatch",
            statusTitle: "已解锁",
            statusTone: .safe,
            scenarioText: "在范围内",
            scenarioTone: .safe,
            signalText: "-56 dBm",
            activeSignalBars: 5,
            hasSignal: true
        )
        let heroB = heroA
        XCTAssertEqual(heroA, heroB)

        let railA = RangeRailValues(
            lockRSSI: -80,
            unlockRSSI: -60,
            unlockEnabled: true,
            wakeAdvance: 20,
            preUnlockTrigger: 10,
            hysteresisGap: 20,
            isBufferNarrow: false,
            minRSSI: -95,
            maxRSSI: -30,
            offsetRange: 0 ... 30,
            liveRSSI: -58
        )
        XCTAssertEqual(railA, railA)
    }
}
