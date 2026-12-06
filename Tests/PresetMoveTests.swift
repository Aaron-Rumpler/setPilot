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

    // Two Move Ups in a row, each worked out from the list as it is then: two moves among the
    // favourites, and the others stay where they are.
    func testRepeatedMovesUseTheCurrentList() {
        let a = Preset(name: "A", colour: .temp(4200), dimming: 100, favourite: true)
        let x = Preset(name: "x", colour: .temp(2700), dimming: 60)
        let y = Preset(name: "y", colour: .temp(2200), dimming: 20)
        let b = Preset(name: "B", colour: .temp(2200), dimming: 5, favourite: true)
        let c = Preset(name: "C", colour: .temp(3000), dimming: 50, favourite: true)
        var list = [a, x, y, b, c]
        list.swapWithNeighbour(c.id, by: -1, favouritesOnly: true)
        XCTAssertEqual(list.map(\.name), ["A", "x", "y", "C", "B"])
        list.swapWithNeighbour(c.id, by: -1, favouritesOnly: true)
        XCTAssertEqual(list.map(\.name), ["C", "x", "y", "A", "B"])
        // At the top: nothing to swap with.
        list.swapWithNeighbour(c.id, by: -1, favouritesOnly: true)
        XCTAssertEqual(list.map(\.name), ["C", "x", "y", "A", "B"])
        // All presets: one place.
        list.swapWithNeighbour(a.id, by: 1, favouritesOnly: false)
        XCTAssertEqual(list.map(\.name), ["C", "x", "y", "B", "A"])
    }
}
