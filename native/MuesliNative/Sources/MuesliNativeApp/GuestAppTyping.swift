import AppKit
import Carbon

/// Types dictation into apps that show another device. Those do not act on a simulated
/// Command-V: iPhone Mirroring forwards only the V key, and BlueStacks pastes its own
/// clipboard, which does not follow the Mac's.
enum GuestAppTyping: Equatable, Sendable {
    /// Presses the real key of each character. The app ignores the text of an event.
    case keys
    /// Sends the text itself in small events.
    case text

    init?(bundleID: String?, name: String?) {
        let bundleID = bundleID?.lowercased() ?? "", name = name?.lowercased() ?? ""
        if bundleID.hasPrefix("com.apple.screencontinuity") {
            self = .keys
        } else if bundleID.hasPrefix("com.now.gg.bluestacks") || name.contains("bluestacks") {
            self = .text
        } else {
            return nil
        }
    }

    enum Step: Equatable, Sendable {
        case shift(Bool)
        case key(CGKeyCode, shifted: Bool)
        case text([UniChar])
    }

    /// Empty when nothing of the text can be typed.
    @MainActor func steps(for text: String) -> [Step] {
        switch self {
        case .keys: Self.keySteps(for: text, keys: Self.currentKeys())
        case .text: Self.textSteps(for: text)
        }
    }

    // MARK: Planning

    typealias Key = (code: CGKeyCode, shifted: Bool)

    static func keySteps(for text: String, keys: [Character: Key]) -> [Step] {
        var steps: [Step] = []
        var shifted = false
        for character in typeable(text, keys: keys) {
            guard let key = keys[character] else { continue }
            // Shift has to be a key press of its own; a flag on the letter is not forwarded.
            if key.shifted != shifted {
                shifted = key.shifted
                steps.append(.shift(shifted))
            }
            steps.append(.key(key.code, shifted: key.shifted))
        }
        if shifted { steps.append(.shift(false)) }
        return steps
    }

    /// An event carries at most 20 UTF-16 units. Characters are never split across events.
    static func textSteps(for text: String) -> [Step] {
        var steps: [Step] = [], chunk: [UniChar] = []
        for character in singleLine(text) {
            let units = Array(String(character).utf16)
            if chunk.count + units.count > 20, !chunk.isEmpty {
                steps.append(.text(chunk))
                chunk = []
            }
            chunk += units
        }
        if !chunk.isEmpty { steps.append(.text(chunk)) }
        return steps
    }

    /// Return sends the message in many chat apps, so line breaks become spaces.
    private static func singleLine(_ text: String) -> String {
        text.split(whereSeparator: \.isNewline).joined(separator: " ")
            + (text.last?.isNewline == true ? " " : "")
    }

    /// Text without a key of its own: typographic marks become plain ones and other
    /// scripts are written in Latin letters. What remains, such as emoji, is left out.
    private static func typeable(_ text: String, keys: [Character: Key]) -> String {
        var text = singleLine(text)
        for (mark, plain) in ["“": "\"", "”": "\"", "‘": "'", "’": "'", "–": "-", "—": "-", "…": "...", "।": ".", "\u{A0}": " "] {
            text = text.replacingOccurrences(of: mark, with: plain)
        }
        guard text.contains(where: { keys[$0] == nil && $0.isLetter }) else { return text }
        return text.applyingTransform(.toLatin, reverse: false)?.applyingTransform(.stripDiacritics, reverse: false) ?? text
    }

    @MainActor private static func currentKeys() -> [Character: Key] {
        var keys: [Character: Key] = [:]
        for source in [TISCopyCurrentKeyboardLayoutInputSource(), TISCopyCurrentASCIICapableKeyboardLayoutInputSource()] {
            guard keys.isEmpty, let source = source?.takeRetainedValue() else { continue }
            for shifted in [false, true] {
                for code in UInt16(0)...50 {
                    guard let value = PasteKeyboardLayout.character(keyCode: code, flags: shifted ? .maskShift : [], source: source),
                          value.count == 1, let character = value.first,
                          character.unicodeScalars.allSatisfy({ $0.value >= 0x20 && $0.value != 0x7F }),
                          keys[character] == nil else { continue }
                    keys[character] = (CGKeyCode(code), shifted)
                }
            }
        }
        return keys
    }

    // MARK: Sending

    private static let queue = DispatchQueue(label: "com.muesli.guest-app-typing", qos: .userInteractive)

    /// Runs off the main thread, which has to stay free for the app's own event tap.
    /// Stops when another app comes to the front, so the rest never lands there.
    static func send(_ steps: [Step], to processID: pid_t) -> Bool {
        guard !steps.isEmpty, let source = CGEventSource(stateID: .combinedSessionState) else { return false }
        nonisolated(unsafe) let eventSource = source
        queue.async {
            var shifted = false
            for (index, step) in steps.enumerated() {
                if index.isMultiple(of: 10), NSWorkspace.shared.frontmostApplication?.processIdentifier != processID { break }
                switch step {
                case .shift(let down):
                    post(eventSource, key: CGKeyCode(kVK_Shift), down: down, flags: down ? .maskShift : [])
                    shifted = down
                case .key(let code, let shifted):
                    post(eventSource, key: code, down: true, flags: shifted ? .maskShift : [])
                    post(eventSource, key: code, down: false, flags: shifted ? .maskShift : [])
                    usleep(1_000)
                case .text(let units):
                    post(eventSource, key: 0, down: true, flags: [], text: units)
                    usleep(8_000)
                }
            }
            if shifted { post(eventSource, key: CGKeyCode(kVK_Shift), down: false, flags: []) }
        }
        return true
    }

    private static func post(_ source: CGEventSource, key: CGKeyCode, down: Bool, flags: CGEventFlags, text: [UniChar]? = nil) {
        guard let event = CGEvent(keyboardEventSource: source, virtualKey: key, keyDown: down) else { return }
        MuesliSyntheticKeyboardEvent.mark(event)
        event.flags = flags
        if let text { event.keyboardSetUnicodeString(stringLength: text.count, unicodeString: text) }
        event.post(tap: .cghidEventTap)
    }
}
