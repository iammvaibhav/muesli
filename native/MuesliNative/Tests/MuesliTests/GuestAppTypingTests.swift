import AppKit
import Testing
@testable import MuesliNativeApp

@Suite("Typing into iPhone Mirroring and BlueStacks")
@MainActor
struct GuestAppTypingTests {
    /// Letters, digits and a few marks at made-up positions.
    private let keys: [Character: GuestAppTyping.Key] = {
        var keys: [Character: GuestAppTyping.Key] = [:]
        for (index, character) in "abcdefghijklmnopqrstuvwxyz0123456789 .,'-".enumerated() {
            keys[character] = (CGKeyCode(index), false)
            let upper = Character(character.uppercased())
            if upper != character { keys[upper] = (CGKeyCode(index), true) }
        }
        keys["\""] = (CGKeyCode(39), true)
        return keys
    }()

    /// What a phone would show: it knows only key codes and whether Shift is down.
    private func shown(_ steps: [GuestAppTyping.Step]) -> String {
        var shift = false, text = ""
        for step in steps {
            switch step {
            case .shift(let down): shift = down
            case .key(let code, _): text.append(keys.first { $0.value.code == code && $0.value.shifted == shift }?.key ?? "?")
            case .text: text += "a"
            }
        }
        return shift ? text + "<shift stuck>" : text
    }

    @Test("only device windows are typed into", arguments: [
        ("com.apple.ScreenContinuity", "iPhone Mirroring", GuestAppTyping.keys),
        ("com.now.gg.BlueStacks", "BlueStacks", .text), ("com.now.gg.BlueStacksMIM", "Multi Instance", .text),
        ("com.apple.TextEdit", "TextEdit", nil), ("at.studio.AsideBrowser", "Aside", nil), (nil, nil, nil),
    ] as [(String?, String?, GuestAppTyping?)])
    func targets(bundleID: String?, name: String?, expected: GuestAppTyping?) {
        #expect(GuestAppTyping(bundleID: bundleID, name: name) == expected)
    }

    @Test("the phone gets the same text, with Shift pressed as a key", arguments: [
        ("Kal subah meeting hai, OK. ", "Kal subah meeting hai, OK. "),
        ("“Let’s go” — now…", "\"Let's go\" - now..."),
        ("first\nsecond", "first second"),
        ("Done 👍", "Done "),
        ("ABC", "ABC"),
    ])
    func keyText(spoken: String, expected: String) {
        #expect(shown(GuestAppTyping.keySteps(for: spoken, keys: keys)) == expected)
    }

    @Test("Hindi script arrives in Latin letters, never as wrong keys")
    func otherScripts() {
        let text = shown(GuestAppTyping.keySteps(for: "कल meeting है", keys: keys))
        #expect(text.contains("meeting"))
        #expect(text.hasPrefix("kal"))
        #expect(!text.contains("?"))
        #expect(GuestAppTyping.keySteps(for: "👍", keys: keys).isEmpty)
    }

    @Test("long text reaches BlueStacks complete, without splitting a character")
    func textEvents() {
        let spoken = "कल सुबह meeting है 👨‍👩‍👧 please laptop लेकर आना और report भी भेज देना"
        let chunks = GuestAppTyping.textSteps(for: spoken).map { step -> [UniChar] in
            if case .text(let units) = step { units } else { [] }
        }
        #expect(chunks.allSatisfy { (1...20).contains($0.count) })
        #expect(chunks.map { String(decoding: $0, as: UTF16.self) }.joined() == spoken)
    }

    @Test("dictation is typed instead of pasted, and the clipboard comes back", arguments: [GuestAppTyping.text, nil])
    func pastePath(guest: GuestAppTyping?) async throws {
        let board = NSPasteboard(name: .init("GuestAppTypingTests-\(UUID().uuidString)"))
        defer { board.releaseGlobally() }
        board.clearContents()
        board.setString("before", forType: .string)
        var typed: [GuestAppTyping.Step] = [], pastes = 0
        await withCheckedContinuation { done in
            PasteController.paste(
                text: "Kal milte hain.", appendDictationSentenceSpace: true, pasteboard: board,
                targetApplicationProvider: { .current },
                simulatePasteAction: { _ in pastes += 1; return true },
                guestTyping: { _ in guest },
                sendToGuest: { steps, _ in typed = steps; return true },
                onClipboardSettled: { done.resume() })
        }
        #expect(pastes == (guest == nil ? 1 : 0))
        #expect(typed == (guest == nil ? [] : [.text(Array("Kal milte hain. ".utf16))]))
        #expect(board.string(forType: .string) == "before")
    }
}
