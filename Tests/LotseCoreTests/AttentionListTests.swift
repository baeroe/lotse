import Foundation
import Testing
@testable import LotseCore

@Suite struct AttentionListTests {
    func item(_ id: String, _ kind: AttentionItem.Kind = .permission, answers: [AttentionItem.Answer] = [.allow, .deny]) -> AttentionItem {
        AttentionItem(id: id, session: "s", kind: kind, place: "shop", tool: "Bash", preview: "make test", since: Date(), answers: answers)
    }

    @Test func visibleAndShown() {
        let items = (1...6).map { item("a\($0)") }
        let (shown, more) = AttentionList.visible(items)
        #expect(shown.map(\.id) == ["a1", "a2", "a3", "a4"] && more == 2)
        #expect(AttentionList.visible(Array(items.prefix(3))).more == 0)
        #expect(AttentionList.shown(mode: .listening(transcript: ""), confirming: false, tapped: false, enabled: true, count: 1))
        #expect(!AttentionList.shown(mode: .listening(transcript: ""), confirming: true, tapped: false, enabled: true, count: 1))
        #expect(!AttentionList.shown(mode: .listening(transcript: ""), confirming: false, tapped: false, enabled: false, count: 1))
        #expect(!AttentionList.shown(mode: .idle, confirming: false, tapped: false, enabled: true, count: 1))
        #expect(AttentionList.shown(mode: .idle, confirming: false, tapped: true, enabled: true, count: 1))
        #expect(!AttentionList.shown(mode: .idle, confirming: false, tapped: true, enabled: true, count: 0))
    }

    /// Tasten im Panel; Antworten nur, wenn der Eintrag sie anbietet.
    @Test func panelKeys() {
        #expect(AttentionList.key(keyCode: 126, characters: "", modifiers: 0) == .up)
        #expect(AttentionList.key(keyCode: 125, characters: "", modifiers: 0) == .down)
        #expect(AttentionList.key(keyCode: 36, characters: "\r", modifiers: 0) == .jump)
        #expect(AttentionList.key(keyCode: 51, characters: "", modifiers: 0) == .dismiss)
        #expect(AttentionList.key(keyCode: 53, characters: "", modifiers: 0) == .close)
        #expect(AttentionList.key(keyCode: 16, characters: "y", modifiers: 0) == .allow)
        #expect(AttentionList.key(keyCode: 6, characters: "J", modifiers: PushToTalkKey.shiftFlag) == .allow)
        #expect(AttentionList.key(keyCode: 45, characters: "n", modifiers: 0) == .deny)
        #expect(AttentionList.key(keyCode: 19, characters: "2", modifiers: 0) == .option(1))
        #expect(AttentionList.key(keyCode: 23, characters: "5", modifiers: 0) == nil)
        #expect(AttentionList.key(keyCode: 16, characters: "y", modifiers: PushToTalkKey.commandFlag) == nil)

        let permission = item("a1")
        #expect(AttentionList.answer(.allow, for: permission) == .allow)
        #expect(AttentionList.answer(.option(0), for: permission) == nil)
        let question = item("a2", .question, answers: [.option(0, "Ja"), .option(1, "Nein")])
        #expect(AttentionList.answer(.option(1), for: question) == .option(1, "Nein"))
        #expect(AttentionList.answer(.allow, for: question) == nil)
        #expect(AttentionList.answer(.deny, for: item("a3", .done, answers: [])) == nil)
    }

    /// `pills` lädt als `list`; `listKey` fehlt = ⌃⌥A, `null` = aus, Ungültiges = Standard.
    @Test func settings() throws {
        func decode(_ json: String) throws -> SessionSettings { try JSONDecoder().decode(SessionSettings.self, from: Data(json.utf8)) }
        #expect(try decode(#"{"pills": false}"#).list == false)
        #expect(try decode("{}").listKey == AttentionList.defaultKey)
        #expect(try decode(#"{"listKey": null}"#).listKey == nil)
        #expect(try decode(#"{"listKey": {"keyCode": 61, "modifiers": 0}}"#).listKey == AttentionList.defaultKey)
        #expect(try decode(#"{"listKey": {"keyCode": 1, "modifiers": 1310720}}"#).listKey == PushToTalkKey(keyCode: 1, modifiers: 0x140000))
        var off = SessionSettings()
        off.listKey = nil
        let back = try decode(String(decoding: JSONEncoder().encode(off), as: UTF8.self))
        #expect(back.listKey == nil && back.list && back.enabled)
        #expect(AttentionList.keyProblem(.rightOption) != nil)
        #expect(AttentionList.keyProblem(AttentionList.defaultKey) == nil)
        #expect(AttentionList.keyProblem(AttentionList.defaultKey, pushToTalk: AttentionList.defaultKey) != nil)
    }
}
