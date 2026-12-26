import Foundation
import Testing
@testable import MuesliNativeApp

@Suite("MeetingMediaSessionTracker")
struct MeetingMediaSessionTrackerTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)

    private func snapshot(
        browserMeetings: [BrowserMeetingContext] = [],
        audioInputProcesses: [AudioProcessActivity] = [],
        now: Date
    ) -> MeetingSignalSnapshot {
        MeetingSignalSnapshot(
            micActive: false,
            cameraActive: false,
            calendarEvent: nil,
            runningApps: [
                RunningAppInfo(bundleID: "com.google.Chrome", isActive: true),
            ],
            browserMeetings: browserMeetings,
            audioInputProcesses: audioInputProcesses,
            foregroundBundleID: "com.google.Chrome",
            now: now
        )
    }

    private func browserURLCandidate(
        id: String = "googleMeet:meet.google.com/pwm-txwq-txy",
        url: String = "meet.google.com/pwm-txwq-txy",
        now: Date
    ) -> MeetingCandidate {
        MeetingCandidate(
            id: id,
            platform: .googleMeet,
            appName: "Chrome",
            url: url,
            evidence: [.browserURL, .audioInputProcess],
            startedAt: now,
            meetingTitle: nil,
            sourceBundleID: "com.google.Chrome",
            sourcePID: 9876,
            suppressionID: "browser:com.google.Chrome:session:1800000000"
        )
    }

    private func browserAudioCandidate(now: Date) -> MeetingCandidate {
        MeetingCandidate(
            id: "browser:com.google.Chrome:session:\(Int(now.timeIntervalSince1970))",
            platform: .unknown,
            appName: "Chrome",
            url: nil,
            evidence: [.audioInputProcess],
            startedAt: now,
            meetingTitle: nil,
            sourceBundleID: "com.google.Chrome",
            sourcePID: 9876,
            suppressionID: "browser:com.google.Chrome:session:\(Int(now.timeIntervalSince1970))"
        )
    }

    @Test("browser URL and generic browser audio candidates share a stable media session")
    func browserURLAndGenericAudioShareSession() async {
        let tracker = MeetingMediaSessionTracker(quietWindow: 30)

        let first = await tracker.stabilize(
            candidate: browserURLCandidate(now: now),
            snapshot: snapshot(now: now)
        )
        let second = await tracker.stabilize(
            candidate: browserAudioCandidate(now: now.addingTimeInterval(10)),
            snapshot: snapshot(now: now.addingTimeInterval(10))
        )

        #expect(first?.id == "meeting-session:browser:com.google.Chrome:room:meet.google.com/pwm-txwq-txy:1800000000")
        #expect(second?.id == first?.id)
        #expect(second?.suppressionID == first?.suppressionID)
        #expect(second?.platform == .googleMeet)
        #expect(second?.url == "meet.google.com/pwm-txwq-txy")
        #expect(second?.evidence.contains(.browserURL) == true)
    }

    @Test("browser media session expires after quiet window")
    func browserSessionExpiresAfterQuietWindow() async {
        let tracker = MeetingMediaSessionTracker(quietWindow: 30)

        let first = await tracker.stabilize(
            candidate: browserURLCandidate(now: now),
            snapshot: snapshot(now: now)
        )
        let later = await tracker.stabilize(
            candidate: browserURLCandidate(now: now.addingTimeInterval(45)),
            snapshot: snapshot(now: now.addingTimeInterval(45))
        )

        #expect(first?.id == "meeting-session:browser:com.google.Chrome:room:meet.google.com/pwm-txwq-txy:1800000000")
        #expect(later?.id == "meeting-session:browser:com.google.Chrome:room:meet.google.com/pwm-txwq-txy:1800000045")
        #expect(later?.id != first?.id)
    }

    @Test("different browser rooms in the quiet window get different media sessions")
    func differentBrowserRoomsGetDifferentSessions() async {
        let tracker = MeetingMediaSessionTracker(quietWindow: 30)

        let first = await tracker.stabilize(
            candidate: browserURLCandidate(now: now),
            snapshot: snapshot(now: now)
        )
        let second = await tracker.stabilize(
            candidate: browserURLCandidate(
                id: "googleMeet:meet.google.com/abc-defg-hij",
                url: "meet.google.com/abc-defg-hij",
                now: now.addingTimeInterval(10)
            ),
            snapshot: snapshot(now: now.addingTimeInterval(10))
        )
        let genericAfterSecondRoom = await tracker.stabilize(
            candidate: browserAudioCandidate(now: now.addingTimeInterval(11)),
            snapshot: snapshot(now: now.addingTimeInterval(11))
        )

        #expect(first?.id == "meeting-session:browser:com.google.Chrome:room:meet.google.com/pwm-txwq-txy:1800000000")
        #expect(second?.id == "meeting-session:browser:com.google.Chrome:room:meet.google.com/abc-defg-hij:1800000010")
        #expect(second?.id != first?.id)
        #expect(genericAfterSecondRoom?.id == second?.id)
        #expect(genericAfterSecondRoom?.url == "meet.google.com/abc-defg-hij")
    }

    @Test("non-media browser URL candidate keeps original identity")
    func nonMediaBrowserCandidateKeepsOriginalIdentity() async {
        let tracker = MeetingMediaSessionTracker(quietWindow: 30)
        let candidate = MeetingCandidate(
            id: "googleMeet:meet.google.com/pwm-txwq-txy",
            platform: .googleMeet,
            appName: "Chrome",
            url: "meet.google.com/pwm-txwq-txy",
            evidence: [.browserURL, .foregroundApp],
            startedAt: now,
            meetingTitle: nil,
            sourceBundleID: "com.google.Chrome",
            sourcePID: 9876
        )

        let result = await tracker.stabilize(
            candidate: candidate,
            snapshot: snapshot(now: now)
        )

        #expect(result?.id == candidate.id)
        #expect(result?.suppressionID == candidate.id)
    }

    @Test("leaving a call and joining again within the quiet window is a new call", arguments: [
        (1.0, true), (4.0, false),
    ])
    func rejoiningStartsNewSession(gap: TimeInterval, sameCall: Bool) async {
        let tracker = MeetingMediaSessionTracker(quietWindow: 30)
        func media(_ active: Bool, at time: Date) -> MeetingSignalSnapshot {
            MeetingSignalSnapshot(micActive: active, cameraActive: false, calendarEvent: nil, runningApps: [],
                                  browserMeetings: [], foregroundBundleID: "com.google.Chrome", now: time)
        }
        let first = await tracker.stabilize(candidate: browserURLCandidate(now: now), snapshot: media(true, at: now))
        let left = now.addingTimeInterval(10)
        _ = await tracker.stabilize(candidate: nil, snapshot: media(false, at: left))
        let back = left.addingTimeInterval(gap)
        let second = await tracker.stabilize(candidate: browserURLCandidate(now: back), snapshot: media(true, at: back))

        #expect((second?.suppressionID == first?.suppressionID) == sameCall)
    }
}

@Suite("Automatic call recording")
struct CallAutoRecordStateTests {
    private func candidate(_ platform: MeetingCandidate.Platform = .googleMeet, bundleID: String = "at.studio.AsideBrowser",
                           evidence: Set<MeetingCandidate.Evidence> = [.browserURL, .audioInputProcess],
                           call: String = "call-1") -> MeetingCandidate {
        MeetingCandidate(id: call, platform: platform, appName: "App", url: nil, evidence: evidence,
                         startedAt: Date(), meetingTitle: nil, sourceBundleID: bundleID, suppressionID: call)
    }

    @Test("only recognized calls in apps that report a connection can start on their own")
    func eligibility() {
        let state = CallAutoRecordState()
        #expect(state.target(for: candidate()) == .browser(bundleID: "at.studio.AsideBrowser"))
        #expect(state.target(for: candidate(.zoom, bundleID: "us.zoom.xos")) == .zoom)
        // A website using the microphone, an open meeting page without a call, an app without a connection signal.
        #expect(state.target(for: candidate(.unknown)) == nil)
        #expect(state.target(for: candidate(evidence: [.browserURL])) == nil)
        #expect(state.target(for: candidate(.zoom, bundleID: "us.zoom.ZoomPhone")) == nil)
    }

    @Test("an unknown browser page waits for its address before asking; a new call waits again")
    func promptDelay() {
        var state = CallAutoRecordState()
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let asks: [(MeetingCandidate, TimeInterval, Bool)] = [
            (candidate(.unknown), 0, false), (candidate(.unknown), 5, false), (candidate(.unknown), 6, true),
            (candidate(.unknown, call: "call-2"), 7, false), (candidate(evidence: [.browserURL]), 60, false),
            (candidate(.unknown, bundleID: "com.example.Recorder"), 60, true),
        ]
        for (call, seconds, expected) in asks {
            let asked = state.needsPrompt(for: call, now: start.addingTimeInterval(seconds))
            #expect(asked == expected)
        }
    }

    @Test("apps without a call signal start by their sound; none of these needs a prompt")
    func soundTargets() {
        let state = CallAutoRecordState()
        #expect(state.target(for: candidate(.slack, bundleID: "com.tinyspeck.slackmacgap")) == .audio(bundleIDs: ["com.tinyspeck.slackmacgap"]))
        #expect(state.target(for: candidate(.whatsApp, bundleID: "net.whatsapp.WhatsApp")) == .audio(bundleIDs: ["net.whatsapp.WhatsApp"]))
        #expect(state.target(for: candidate(.facetime, bundleID: "com.apple.FaceTime")) == .audio(bundleIDs: MeetingCandidateResolver.systemCallBundleIDs))
        #expect(CallAutoRecordState.startsOnItsOwn(candidate(evidence: [.browserURL])) != nil)
        #expect(CallAutoRecordState.startsOnItsOwn(candidate(.unknown)) == nil)
    }

    @Test("a stopped or dismissed call stays off; the next call starts again")
    func oncePerCall() {
        var state = CallAutoRecordState()
        state.markHandled(candidate())
        #expect(state.target(for: candidate()) == nil)
        #expect(state.target(for: candidate(call: "call-2")) != nil)
    }
}
