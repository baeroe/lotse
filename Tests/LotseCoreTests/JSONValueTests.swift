import Foundation
import Testing
@testable import LotseCore

@Test func roundTrip() throws {
    let v = try JSONValue.parse(Data(#"{"a":[1,"x",true,null],"b":{"c":2.5}}"#.utf8))
    #expect(v["a"]?.arrayValue == [.number(1), .string("x"), .bool(true), .null])
    #expect(v["b"]?["c"]?.doubleValue == 2.5)
    #expect(try JSONValue.parse(v.encoded()) == v)
}

@Test func accessorsReturnNilForWrongType() {
    #expect(JSONValue.string("x").doubleValue == nil)
    #expect(JSONValue.number(1)["a"] == nil)
}

@Test func encodedSortsKeys() throws {
    let s = String(decoding: try JSONValue.object(["b": .number(1), "a": .number(2)]).encoded(), as: UTF8.self)
    #expect(s == #"{"a":2,"b":1}"#)
}
