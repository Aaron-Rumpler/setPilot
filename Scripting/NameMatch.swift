import Foundation

/// Finding a preset, scene, scale or bulb by what was typed (Shortcuts, links, AppleScript, the
/// command-line tool). Kept apart from Scripting, which needs the app, so it can be tested.
enum NameMatch {
    /// Curly quotes as straight ones: iOS text fields (Shortcuts) type “Mum’s” for Mum's.
    static func plainQuotes(_ s: String) -> String {
        String(s.map { "‘’".contains($0) ? "'" : "“”".contains($0) ? "\"" : $0 })
    }

    /// By ID, then exact name (ignoring case), then the only name that starts with it.
    static func find<T>(_ query: String, in list: [T], name: (T) -> String?, id: (T) -> String,
                        also: (T) -> [String] = { _ in [] }) -> T? {
        let q = plainQuotes(query.trimmingCharacters(in: .whitespaces))
        guard !q.isEmpty else { return nil } // nothing given: not the only one there is
        func plainName(_ item: T) -> String? { name(item).map(plainQuotes) }
        // A MAC in any notation (aa:bb:…, AA-BB-…); anything else (an
        // address) exactly, ignoring case.
        func norm(_ s: String) -> String {
            let hex = s.lowercased().filter { !":-. ".contains($0) }
            return hex.count == 12 && hex.allSatisfy(\.isHexDigit) ? hex : s.lowercased()
        }
        if let hit = list.first(where: {
            id($0).caseInsensitiveCompare(q) == .orderedSame
                || also($0).contains { !$0.isEmpty && norm($0) == norm(q) }
        }) {
            return hit
        }
        if let hit = list.first(where: {
            plainName($0)?.caseInsensitiveCompare(q) == .orderedSame
        }) {
            return hit
        }
        let starts = list.filter { plainName($0)?.lowercased().hasPrefix(q.lowercased()) == true }
        return starts.count == 1 ? starts[0] : nil
    }
}
