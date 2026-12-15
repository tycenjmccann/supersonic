// JSONValue: tool arguments and results cross every module boundary as this,
// and go to the voice model as the text it makes.
import Foundation
import SuperSonicTypes
import Testing

@Suite struct JSONValueTests {
    @Test func textIsReadIntoEveryKindOfValue() throws {
        let text = #"{"name": "Send", "count": 3, "ratio": 0.5, "on": true, "off": false, "none": null, "list": [1, "two", [3]], "inner": {"k": "v"}}"#
        let value = try #require(JSONValue(json: text))
        #expect(
            value
                == .object([
                    "name": .string("Send"), "count": .number(3), "ratio": .number(0.5), "on": .bool(true), "off": .bool(false),
                    "none": .null, "list": .array([.number(1), .string("two"), .array([.number(3)])]), "inner": .object(["k": .string("v")]),
                ]))
        // A truth value is not a number, and a number is not a truth value.
        #expect(JSONValue(json: "[true, 1, false, 0]") == .array([.bool(true), .number(1), .bool(false), .number(0)]))
        // Digits in quotes stay text.
        #expect(JSONValue(json: #"["3"]"#) == .array([.string("3")]))
    }

    @Test(arguments: ["", "   ", "{", #"{"a": }"#, "[1, 2", "open Calculator", #"{"a": 1} trailing"#])
    func textThatIsNotJSONIsNil(text: String) {
        #expect(JSONValue(json: text) == nil)
    }

    @Test func wholeNumbersStayWholeOnTheWire() {
        // A count of 3 must reach the model as 3, not 3.0.
        #expect(JSONValue.number(3).json == "3")
        #expect(JSONValue.number(-12).json == "-12")
        #expect(JSONValue.number(0).json == "0")
        #expect(JSONValue.number(0.5).json == "0.5")
        #expect(JSONValue.number(-2.25).json == "-2.25")
        #expect(JSONValue.object(["count": 3, "ratio": 2.5]).json == #"{"count":3,"ratio":2.5}"#)
    }

    @Test func textComesOutCompactWithKeysInOneOrder() {
        let value: JSONValue = ["b": 1, "a": ["z": true, "y": nil], "c": "x/y", "d": [1, "two"]]
        // Sorted keys, no spaces, and a slash left as a slash: the same value always makes the same text.
        #expect(value.json == #"{"a":{"y":null,"z":true},"b":1,"c":"x/y","d":[1,"two"]}"#)
        #expect(JSONValue.null.json == "null")
        #expect(JSONValue.string("say \"hi\"\n").json == #""say \"hi\"\n""#)
    }

    @Test func aValueSurvivesTheTripThroughText() throws {
        let value: JSONValue = [
            "ok": true, "did": "Clicked the button <<<Send>>>.", "handles": ["e1", "e12"], "left": 0, "ratio": 0.25, "nothing": nil,
            "frame": ["x": -174, "y": 541.5],
        ]
        #expect(JSONValue(json: value.json) == value)
    }

    @Test func eachReaderAnswersOnlyForItsOwnKind() {
        let value: JSONValue = ["text": "hello", "number": 7, "flag": false, "list": ["a"], "inner": ["k": "v"]]
        #expect(value["text"]?.string == "hello")
        #expect(value["number"]?.number == 7)
        #expect(value["flag"]?.bool == false)
        #expect(value["list"]?.array == [.string("a")])
        #expect(value["inner"]?["k"]?.string == "v")
        // Nothing is converted: text that looks like a number is not one, and so on.
        #expect(value["text"]?.number == nil && value["text"]?.bool == nil && value["text"]?.array == nil)
        #expect(value["number"]?.string == nil && value["number"]?.bool == nil)
        #expect(value["flag"]?.string == nil && value["flag"]?.number == nil)
        #expect(value["list"]?.string == nil)
        // A name that is not there, and a name asked of something that has no names.
        #expect(value["missing"] == nil)
        #expect(value["text"]?["k"] == nil && value["list"]?["0"] == nil && JSONValue.null["k"] == nil)
    }

    @Test func literalsMakeTheSameValuesAsTheCases() {
        let text: JSONValue = "Send"
        let whole: JSONValue = 3
        let fraction: JSONValue = 0.5
        let flag: JSONValue = true
        let nothing: JSONValue = nil
        let list: JSONValue = [1, "two", nil]
        let object: JSONValue = ["target": "e12", "double": false]
        #expect(text == .string("Send"))
        #expect(whole == .number(3))
        #expect(fraction == .number(0.5))
        #expect(flag == .bool(true))
        #expect(nothing == .null)
        #expect(list == .array([.number(1), .string("two"), .null]))
        #expect(object == .object(["target": .string("e12"), "double": .bool(false)]))
        // A name given twice keeps its last value instead of stopping the program.
        #expect(JSONValue(dictionaryLiteral: ("a", 1), ("b", 2), ("a", 3)) == .object(["a": .number(3), "b": .number(2)]))
    }

    @Test func itDecodesAndEncodesInsideOtherTypes() throws {
        struct Envelope: Codable, Equatable {
            let name: String
            let arguments: JSONValue
        }
        let data = Data(#"{"name": "click", "arguments": {"targets": ["7", "Add", "5"], "double": false, "count": 2}}"#.utf8)
        let envelope = try JSONDecoder().decode(Envelope.self, from: data)
        #expect(envelope == Envelope(name: "click", arguments: ["targets": ["7", "Add", "5"], "double": false, "count": 2]))
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let back = String(decoding: try encoder.encode(envelope), as: UTF8.self)
        #expect(back == #"{"arguments":{"count":2,"double":false,"targets":["7","Add","5"]},"name":"click"}"#)
    }
}
