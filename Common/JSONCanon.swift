import Foundation

/// JSON in one fixed form, so the same content always compares the same whichever encoder wrote
/// it (JSONEncoder writes 0.1 as 0.1, JSONSerialization as 0.10000000000000001): parsed, then
/// written out again by JSONSerialization with sorted keys. Data that isn't JSON comes back as is.
enum JSONCanon {
    static func canonical(_ data: Data) -> Data {
        guard let object = try? JSONSerialization.jsonObject(with: data,
                                                             options: .fragmentsAllowed),
              let out = try? JSONSerialization.data(withJSONObject: object,
                                                    options: [.sortedKeys, .fragmentsAllowed])
        else { return data }
        return out
    }
}
