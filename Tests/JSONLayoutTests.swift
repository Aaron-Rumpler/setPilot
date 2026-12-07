import XCTest

final class JSONLayoutTests: XCTestCase {
    /// The text without the space between tokens, to compare with what was laid out.
    private func tokens(_ text: String) -> String {
        var out = "", inString = false, escaping = false
        for c in text.unicodeScalars {
            if inString {
                out.unicodeScalars.append(c)
                if escaping {
                    escaping = false
                } else if c == "\\" { escaping = true } else if c == "\"" { inString = false }
            } else if c == "\"" {
                inString = true
                out.unicodeScalars.append(c)
            } else if !" \t\n\r".unicodeScalars.contains(c) {
                out.unicodeScalars.append(c)
            }
        }
        return out
    }

    func testKeepsEveryTokenAsSent() {
        let sent = #"{"method":"setPilot","params":{"sceneId":4,"sceneId":257,"\u0073ceneId":1,"note":"a, b: {c}\"d","elm":[],"x":{}}}"#
        let laid = JSONLayout.indented(sent)
        XCTAssertEqual(tokens(laid), sent)
        XCTAssertEqual(laid.components(separatedBy: "\"sceneId\"").count, 3,
                       "a repeated key shows twice")
        XCTAssertTrue(laid.contains(#""\u0073ceneId""#), "escapes stay as written")
        XCTAssertTrue(laid.contains(#""note" : "a, b: {c}\"d""#), "strings untouched")
    }

    func testIndents() {
        XCTAssertEqual(JSONLayout.indented(#"{"a":[1,2],"b":{}}"#), """
        {
          "a" : [
            1,
            2
          ],
          "b" : {}
        }
        """)
        XCTAssertEqual(JSONLayout.indented("{ }"), "{}")
    }
}
