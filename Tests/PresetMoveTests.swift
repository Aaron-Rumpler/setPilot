import XCTest

final class PresetMoveTests: XCTestCase {
    // Reading (starred), Evening, Movie, Night (starred).
    private let presets = [
        Preset(name: "Reading", colour: .temp(4200), dimming: 100, favourite: true),
        Preset(name: "Evening", colour: .temp(2700), dimming: 60),
        Preset(name: "Movie", colour: .temp(2200), dimming: 20),
        Preset(name: "Night", colour: .temp(2200), dimming: 5, favourite: true),
    ]

    func testFavouritesOnlyStepsPastTheNextFavourite() {
        let night = presets[3].id, reading = presets[0].id
        XCTAssertEqual(presets.moveOffset(night, by: -1, favouritesOnly: true), -3)
        XCTAssertEqual(presets.moveOffset(reading, by: 1, favouritesOnly: true), 3)
        XCTAssertNil(presets.moveOffset(reading, by: -1, favouritesOnly: true))
        XCTAssertNil(presets.moveOffset(night, by: 1, favouritesOnly: true))
        // Not a favourite: not shown, so not moved.
        XCTAssertNil(presets.moveOffset(presets[1].id, by: 1, favouritesOnly: true))
    }

    func testAllPresetsStepsByOne() {
        XCTAssertEqual(presets.moveOffset(presets[3].id, by: -1, favouritesOnly: false), -1)
        XCTAssertEqual(presets.moveOffset(presets[1].id, by: 1, favouritesOnly: false), 1)
        XCTAssertNil(presets.moveOffset(presets[0].id, by: -1, favouritesOnly: false))
        XCTAssertNil(presets.moveOffset(UUID(), by: 1, favouritesOnly: false))
    }
}
