import Foundation

/// The meeting being recorded, as the chat sees it. A saved meeting is searched and
/// cited; this one changes every few seconds, so each question gets its text so far.
struct LiveMeetingChatContext: Sendable {
    let meetingID: Int64
    let title: String
    let transcript: String

    /// Keeps the latest part when the whole transcript does not fit the model.
    func attachment(maximumTokens: Int) -> String {
        let heading = """
        MEETING IN PROGRESS: \(title)
        This is the transcript of a meeting that is being recorded right now, up to this moment. "This meeting", "they" and "just now" \
        refer to it. "You" is the person asking. The latest words can still be missing. Answer from it directly; it has no source citations.
        """
        var remaining = maximumTokens - MeetingChatContextBudget.estimateJSONTextTokens(heading) - 64
        var kept: [Substring] = []
        let lines = transcript.split(whereSeparator: \.isNewline)
        for line in lines.reversed() {
            // The estimate includes a 32-token message envelope that a line does not need.
            remaining -= MeetingChatContextBudget.estimateJSONTextTokens(String(line)) - 30
            guard remaining >= 0 else { break }
            kept.append(line)
        }
        let omitted = kept.count < lines.count ? "[The beginning of the meeting is left out because it is too long.]\n" : ""
        return heading + "\n\n" + omitted + kept.reversed().joined(separator: "\n")
    }
}
