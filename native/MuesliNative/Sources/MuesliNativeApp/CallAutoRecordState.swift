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
        guard candidate.platform != .unknown,
              !candidate.evidence.isDisjoint(with: [.audioInputProcess, .micActive, .cameraActive]),
              !handledCallIDs.contains(candidate.suppressionID) else { return nil }
        return MeetingAutoStopSource(candidate: candidate).assertionTarget
    }
}
