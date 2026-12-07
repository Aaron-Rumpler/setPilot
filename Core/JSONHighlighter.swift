import SwiftUI

/// Syntax colouring for JSON (keys, strings, numbers, literals, punctuation), in the spirit of
/// Xcode's default theme. System colours, so it adapts to dark mode. Tolerant: it colours text
/// that isn't valid JSON (yet) as best it can, for editors.
enum JSONHighlighter {
    enum Kind { case key, string, number, literal, punctuation }

    /// The colour runs of `json`, as UTF-16 offsets (so they map straight onto NSRange).
    /// Works on UTF-16 code units: everything JSON gives meaning to is ASCII; anything else
    /// is inside a string.
    static func tokens(_ json: String) -> [(range: Range<Int>, kind: Kind)] {
        let u = Array(json.utf16)
        func isDigit(_ c: UInt16) -> Bool { c >= 48 && c <= 57 }
        func isLetter(_ c: UInt16) -> Bool { (c >= 65 && c <= 90) || (c >= 97 && c <= 122) }
        let quote: UInt16 = 34, backslash: UInt16 = 92, minus: UInt16 = 45
        let numberChars: Set<UInt16> = [43, 45, 46, 69, 101] // + - . E e
        var out: [(Range<Int>, Kind)] = []
        var i = 0
        while i < u.count {
            let c = u[i]
            if c == quote {
                var j = i + 1
                while j < u.count, u[j] != quote { j += u[j] == backslash ? 2 : 1 }
                j = min(j + 1, u.count)
                // A string followed by a colon is a key.
                var k = j
                while k < u.count, u[k] == 32 || u[k] == 9 || u[k] == 10 || u[k] == 13 { k += 1 }
                out.append((i..<j, k < u.count && u[k] == 58 ? .key : .string))
                i = j
            } else if c == minus || isDigit(c) {
                var j = i + 1
                while j < u.count, isDigit(u[j]) || numberChars.contains(u[j]) { j += 1 }
                out.append((i..<j, .number))
                i = j
            } else if isLetter(c) {
                var j = i + 1
                while j < u.count, isLetter(u[j]) { j += 1 }
                out.append((i..<j, .literal))
                i = j
            } else {
                var j = i + 1
                while j < u.count, u[j] != quote, u[j] != minus, !isDigit(u[j]), !isLetter(u[j]) {
                    j += 1
                }
                out.append((i..<j, .punctuation))
                i = j
            }
        }
        return out
    }

    static func color(_ kind: Kind) -> Color {
        switch kind {
        case .key: .blue
        case .string: .red
        case .number: .purple
        case .literal: .pink
        case .punctuation: .secondary
        }
    }

    /// Colours the text in place, rather than putting it together from pieces: a token edge can
    /// fall inside a character (a combining accent typed outside a string), and pieces would
    /// split it.
    static func highlight(_ json: String) -> AttributedString {
        var out = AttributedString(json)
        for (range, kind) in tokens(json) {
            let ns = NSRange(location: range.lowerBound, length: range.count)
            if let r = Range(ns, in: out) { out[r].foregroundColor = color(kind) }
        }
        return out
    }
}

/// JSON to text, for showing replies and requests.
enum JSONText {
    static func pretty(_ value: Any) -> String {
        string(value, [.prettyPrinted, .sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
    }

    static func compact(_ value: Any) -> String {
        string(value, [.sortedKeys, .fragmentsAllowed, .withoutEscapingSlashes])
    }

    private static func string(_ value: Any,
                               _ options: JSONSerialization.WritingOptions) -> String {
        guard JSONSerialization.isValidJSONObject([value]),
              let data = try? JSONSerialization.data(withJSONObject: value, options: options)
        else { return "\(value)" }
        return String(decoding: data, as: UTF8.self)
    }

    /// Parses params typed in the console: an object, or nothing (meaning `{}`). The error says
    /// what's wrong in a line.
    static func parseParams(_ text: String) -> Result<[String: Any], ParamsError> {
        let trimmed = text.trimmingCharacters(in: .whitespacesAndNewlines)
        if trimmed.isEmpty { return .success([:]) }
        do {
            let value = try JSONSerialization.jsonObject(with: Data(trimmed.utf8),
                                                         options: [.fragmentsAllowed])
            guard let object = value as? [String: Any] else {
                return .failure(ParamsError(message: "Params must be a JSON object: { … }"))
            }
            return .success(object)
        } catch {
            let detail = (error as NSError).userInfo[NSDebugDescriptionErrorKey] as? String
            return .failure(ParamsError(message: detail ?? "Not valid JSON"))
        }
    }

    struct ParamsError: Error { let message: String }

    /// Whether an object in `text` has the same key twice (as written: escapes aren't decoded).
    /// JSONSerialization keeps one of them, and another parser (the bulb's) may take the other.
    static func hasRepeatedKey(_ text: String) -> Bool { scanKeys(text).repeated }

    /// Whether a key in `text` has a backslash in it. Decoded, it may be any key ("\u0073ceneId"
    /// is sceneId, and may repeat another), so what the text means can't be judged as written.
    static func hasEscapedKey(_ text: String) -> Bool { scanKeys(text).escaped }

    private static func scanKeys(_ text: String) -> (repeated: Bool, escaped: Bool) {
        var repeated = false, escaped = false
        let b = Array(text.utf8)
        let quote = UInt8(ascii: "\""), backslash = UInt8(ascii: "\\"), colon = UInt8(ascii: ":")
        let space: Set<UInt8> = [0x20, 0x09, 0x0A, 0x0D]
        // Each open object's keys so far; nil for a list.
        var objects: [Set<[UInt8]>?] = []
        var i = 0
        while i < b.count {
            switch b[i] {
            case UInt8(ascii: "{"): objects.append([])
            case UInt8(ascii: "["): objects.append(nil)
            case UInt8(ascii: "}"), UInt8(ascii: "]"): if !objects.isEmpty { objects.removeLast() }
            case quote:
                var j = i + 1
                while j < b.count, b[j] != quote { j += b[j] == backslash ? 2 : 1 }
                let string = Array(b[(i + 1)..<min(j, b.count)])
                var k = j + 1
                while k < b.count, space.contains(b[k]) { k += 1 }
                // A string followed by a colon, in an object: a key.
                if k < b.count, b[k] == colon, let last = objects.last, var keys = last {
                    if keys.contains(string) { repeated = true }
                    if string.contains(backslash) { escaped = true }
                    if repeated, escaped { return (true, true) }
                    keys.insert(string)
                    objects[objects.count - 1] = keys
                }
                i = j
            default: break
            }
            i += 1
        }
        return (repeated, escaped)
    }
}
