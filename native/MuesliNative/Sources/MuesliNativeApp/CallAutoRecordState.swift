import Foundation

/// Decides which detected calls may start recording on their own. Each call gets one
/// automatic start: after the user stops it or dismisses its prompt, it stays off.
struct CallAutoRecordState {
    private var handledCallIDs: Set<String> = []
    private var unknownBrowserCall: (id: String, since: Date)?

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

    /// Whether to ask about a call that automatic recording may take. The microphone of a
    /// browser is seen a few seconds before the page is recognized, so an unknown page waits.
    mutating func needsPrompt(for candidate: MeetingCandidate, now: Date = Date()) -> Bool {
        guard Self.startsOnItsOwn(candidate) == nil else { return false }
        guard candidate.platform == .unknown, let bundleID = candidate.sourceBundleID,
              MeetingCandidateResolver.browserApps[bundleID] != nil else { return true }
        if unknownBrowserCall?.id != candidate.id { unknownBrowserCall = (candidate.id, now) }
        return now.timeIntervalSince(unknownBrowserCall?.since ?? now) >= 6
    }

    /// A recognized meeting in an app that shows when its call connects. It needs no prompt.
    static func startsOnItsOwn(_ candidate: MeetingCandidate) -> MeetingAssertionTarget? {
        candidate.platform == .unknown ? nil : MeetingAutoStopSource(candidate: candidate).assertionTarget
    }
}
