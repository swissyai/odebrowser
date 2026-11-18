import XCTest

@testable import Ode

/// Language & Region's measurement system, including a units override on top
/// of a region, maps to the one the core reads cups and tons in.
final class BrowserMeasurementSystemTests: XCTestCase {
    func testLanguageAndRegionMeasurementSystemsMapToTheCores() {
        XCTAssertEqual(BrowserMeasurementSystem.system(for: Locale(identifier: "en_US")), .us)
        XCTAssertEqual(BrowserMeasurementSystem.system(for: Locale(identifier: "en_GB")), .uk)
        XCTAssertEqual(BrowserMeasurementSystem.system(for: Locale(identifier: "en_AU")), .metric)
        XCTAssertEqual(BrowserMeasurementSystem.system(for: Locale(identifier: "de_DE")), .metric)
        XCTAssertEqual(BrowserMeasurementSystem.system(for: Locale(identifier: "en-US-u-ms-metric")), .metric)
        XCTAssertEqual(BrowserMeasurementSystem.system(for: Locale(identifier: "en-US-u-ms-uksystem")), .uk)
        XCTAssertEqual(BrowserMeasurementSystem.system(for: Locale(identifier: "en-GB-u-ms-ussystem")), .us)
    }
}
