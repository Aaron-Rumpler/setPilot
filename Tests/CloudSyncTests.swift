import XCTest

/// What iCloud sync relies on that can be checked without CloudKit.
final class CloudSyncTests: XCTestCase {
    /// As CloudLibrary encodes items.
    private let encoder: JSONEncoder = {
        let e = JSONEncoder()
        e.outputFormatting = .sortedKeys
        return e
    }()

    /// A newer build's preset: this build's fields, and some it doesn't have.
    private struct NewerPreset: Encodable {
        struct Curve: Encodable {
            var start = 0.1
            var end = 2.0 / 3.0
            var label = "warm/cool ☀︎"
        }

        var preset: Preset
        var fade = 0.1
        var curve = Curve()

        private enum Keys: String, CodingKey { case fade, curve }

        func encode(to encoder: Encoder) throws {
            try preset.encode(to: encoder)
            var c = encoder.container(keyedBy: Keys.self)
            try c.encode(fade, forKey: .fade)
            try c.encode(curve, forKey: .curve)
        }
    }

    /// An item taken from iCloud and encoded again here to send, as Library's noteExtras and
    /// withExtras do it (Library is in Core, which this target doesn't build, so its steps are
    /// mirrored here with the same calls): decoded, encoded by this build, the fields it doesn't
    /// have put back, and written out by JSONSerialization with sorted keys.
    private func reencoded<T: Codable>(_ remote: Data, as type: T.Type) throws -> Data {
        let value = try JSONDecoder().decode(T.self, from: remote)
        let element = try XCTUnwrap(JSONSerialization.jsonObject(with: remote) as? [String: Any])
        var out = try XCTUnwrap(
            JSONSerialization.jsonObject(with: encoder.encode(value)) as? [String: Any])
        for (key, extra) in element where out[key] == nil { out[key] = extra }
        return try JSONSerialization.data(withJSONObject: out, options: .sortedKeys)
    }

    /// If these differ, CloudLibrary's hash of what it took (another build's bytes) wouldn't match
    /// what it sends, which is why it notes the hash of its own encoding once an item's taken.
    func testNewerBuildsItemEncodesTheSameAgain() throws {
        let newer = NewerPreset(preset: Preset(name: "Reading / Late", colour: .temp(4200),
                                               dimming: 100, favourite: true))
        let remote = try encoder.encode(newer)
        // The bytes differ (JSONSerialization writes 0.1 as 0.10000000000000001), so CloudLibrary
        // hashes the canonical form, which is the same for both.
        XCTAssertEqual(String(decoding: JSONCanon.canonical(try reencoded(remote, as: Preset.self)),
                              as: UTF8.self),
                       String(decoding: JSONCanon.canonical(remote), as: UTF8.self))
    }

    func testUsageSentOnlyWithSomethingNew() {
        let now = Date.now
        let a = PresetUsage.Use(key: "a", at: now.addingTimeInterval(-3600))
        let b = PresetUsage.Use(key: "b", at: now.addingTimeInterval(-60))
        let expired = PresetUsage.Use(key: "a", at: now.addingTimeInterval(-61 * 86_400))
        XCTAssertTrue(PresetUsage.hasNew([a, b], over: [a]))
        XCTAssertFalse(PresetUsage.hasNew([a], over: [a, b]), "theirs has more: nothing to send")
        XCTAssertFalse(PresetUsage.hasNew([expired, a], over: [a]), "only an expired use differs")
        XCTAssertTrue(PresetUsage.hasNew([a], over: []))
    }
}
