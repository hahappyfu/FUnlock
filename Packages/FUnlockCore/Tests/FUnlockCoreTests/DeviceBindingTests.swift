import XCTest
@testable import FUnlockCore

final class DeviceBindingTests: XCTestCase {
    func testRoundTripPreservesAllFields() throws {
        let id = UUID(uuidString: "CAD7A334-5D99-05CC-D22B-3E26D6EC2EEE")!
        let conn = UUID(uuidString: "9110EB8B-C17C-44A5-9B18-D092B0CD9E00")!
        let binding = DeviceBinding(advertisementUUID: id, connectionUUID: conn,
                                    displayName: "Apple Watch", model: "Watch6,7",
                                    manufacturer: "Apple Inc.", transport: .advertisementOnly,
                                    boundAt: Date(timeIntervalSince1970: 1_000))
        let data = try JSONEncoder().encode(binding)
        XCTAssertEqual(try JSONDecoder().decode(DeviceBinding.self, from: data), binding)
    }

    func testAdvertisementOnlyDefaultsToNilConnection() {
        let binding = DeviceBinding(advertisementUUID: UUID(), displayName: "Apple Watch",
                                    transport: .advertisementOnly)
        XCTAssertNil(binding.connectionUUID)
        XCTAssertEqual(binding.transport, .advertisementOnly)
    }
}
