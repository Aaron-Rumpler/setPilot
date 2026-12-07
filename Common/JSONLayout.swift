import Foundation

/// Lays JSON text out over indented lines without parsing it, for the console's log: only the
/// space between tokens changes, so every key, value and escape stays as it was sent, in its
/// order (a key given twice shows twice).
enum JSONLayout {
    static func indented(_ text: String) -> String {
        let s = Array(text.unicodeScalars)
        var out = String.UnicodeScalarView()
        var depth = 0
        var inString = false, escaping = false
        func isSpace(_ c: Unicode.Scalar) -> Bool {
            c == " " || c == "\t" || c == "\n" || c == "\r"
        }
        func newline() {
            out.append("\n")
            out.append(contentsOf: String(repeating: "  ", count: depth).unicodeScalars)
        }
        var i = 0
        while i < s.count {
            let c = s[i]
            i += 1
            if inString {
                out.append(c)
                if escaping {
                    escaping = false
                } else if c == "\\" { escaping = true } else if c == "\"" { inString = false }
                continue
            }
            switch c {
            case "\"":
                inString = true
                out.append(c)
            case "{", "[":
                out.append(c)
                // An empty one stays on its line: {} or [].
                var j = i
                while j < s.count, isSpace(s[j]) { j += 1 }
                if j < s.count, s[j] == (c == "{" ? "}" : "]") {
                    out.append(s[j])
                    i = j + 1
                } else {
                    depth += 1
                    newline()
                }
            case "}", "]":
                depth = max(0, depth - 1)
                newline()
                out.append(c)
            case ",":
                out.append(c)
                newline()
            case ":":
                out.append(contentsOf: " : ".unicodeScalars)
            default:
                if !isSpace(c) { out.append(c) }
            }
        }
        return String(out)
    }
}
