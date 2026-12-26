import Foundation

/// Decides which detected calls may start recording on their own. Each call gets one
/// automatic start: after the user stops it or dismisses its prompt, it stays off.
struct CallAutoRecordState {
    private var handledCallIDs: Set<String> = []

    mutating func markHandled(_ candidate: MeetingCandidate) {
        handledCallIDs.insert(candidate.suppressionID)
    }

    /// The app that must report a connected call before recording starts. Nil when this
    /// is not a recognized meeting using the microphone or camera, or was handled before.
    func target(for candidate: MeetingCandidate) -> MeetingAssertionTarget? {
        guard !candidate.evidence.isDisjoint(with: [.audioInputProcess, .micActive, .cameraActive]),
              !handledCallIDs.contains(candidate.suppressionID) else { return nil }
        return Self.startsOnItsOwn(candidate)
    }

    /// A recognized meeting in an app that shows when its call connects. It needs no prompt.
    static func startsOnItsOwn(_ candidate: MeetingCandidate) -> MeetingAssertionTarget? {
        candidate.platform == .unknown ? nil : MeetingAutoStopSource(candidate: candidate).assertionTarget
    }
}
