import Foundation
import os
import Testing
@testable import MuesliNativeApp

@Suite("Media pause during dictation")
struct MediaPlaybackControllerTests {
    private final class FakePlayer: MediaPlayer {
        var playing: Bool
        var calls: [String] = []
        init(playing: Bool) { self.playing = playing }
        func pauseIfPlaying() -> PausedMedia? {
            calls.append("pause")
            guard playing else { return nil }
            playing = false
            return PausedMedia(id: "com.example.player", pid: 7, pausedAt: 100)
        }
        func resume(_ media: PausedMedia) {
            calls.append("resume")
            playing = true
        }
    }

    @Test("media that plays is paused and goes on afterwards, once")
    func pausesAndResumes() {
        let player = FakePlayer(playing: true), controller = MediaPlaybackController(player: player)
        controller.beginDictationMediaPause(enabled: true)
        controller.waitForIdle()
        #expect(!player.playing)
        controller.restoreDictationMediaPause()
        controller.restoreDictationMediaPause()
        controller.waitForIdle()
        #expect(player.calls == ["pause", "resume"])
    }

    @Test("when nothing plays, nothing is started")
    func silence() {
        let player = FakePlayer(playing: false), controller = MediaPlaybackController(player: player)
        controller.beginDictationMediaPause(enabled: true)
        controller.restoreDictationMediaPause()
        controller.waitForIdle()
        #expect(player.calls == ["pause"])
        #expect(!player.playing)
    }

    @Test("switched off, or without a start, the player is not even asked")
    func disabled() {
        let player = FakePlayer(playing: true), controller = MediaPlaybackController(player: player)
        controller.beginDictationMediaPause(enabled: false)
        controller.restoreDictationMediaPause()
        controller.waitForIdle()
        #expect(player.calls.isEmpty)
    }

    @Test("two dictations in quick succession leave the media playing at the end")
    func quickSuccession() {
        let player = FakePlayer(playing: true), controller = MediaPlaybackController(player: player)
        for _ in 0..<3 {
            controller.beginDictationMediaPause(enabled: true)
            controller.restoreDictationMediaPause()
        }
        // The second start comes without an end of the first.
        controller.beginDictationMediaPause(enabled: true)
        controller.beginDictationMediaPause(enabled: true)
        controller.restoreDictationMediaPause()
        controller.waitForIdle()
        #expect(player.playing)
    }

    @Test("a slow system does not hold up the dictation")
    func neverBlocks() {
        let gate = DispatchSemaphore(value: 0), started = DispatchSemaphore(value: 0)
        let system = SystemMediaPlayer(run: { _ in started.signal(); gate.wait(); return nil }, microphoneUsers: { [] }, log: { _ in })
        let controller = MediaPlaybackController(player: system)
        controller.beginDictationMediaPause(enabled: true)
        controller.restoreDictationMediaPause()
        #expect(started.wait(timeout: .now() + 5) == .success)
        gate.signal()
        controller.waitForIdle()
    }

    @Test("the system hears which apps are in a call, and which media to continue")
    func requests() {
        let requests = OSAllocatedUnfairLock(initialState: [[String]]())
        let answer = #"{"result":"paused","media":{"id":"com.google.Chrome","pid":42,"pausedAt":1000.5}}"#
        let system = SystemMediaPlayer(run: { request in requests.withLock { $0.append(request) }; return answer },
                                       microphoneUsers: { ["com.apple.WebKit.GPU"] }, log: { _ in })
        let media = system.pauseIfPlaying()
        #expect(media == PausedMedia(id: "com.google.Chrome", pid: 42, pausedAt: 1000.5))
        system.resume(PausedMedia(id: "com.google.Chrome", pid: 42, pausedAt: 1000.5))
        let sent = requests.withLock { $0 }
        #expect(sent[0].first == "pause")
        for app in ["com.apple.WebKit.GPU", "net.whatsapp.WhatsApp", "us.zoom.xos", "com.tinyspeck.slackmacgap", "com.apple.FaceTime"] {
            #expect(sent[0].contains(app))
        }
        #expect(sent[1] == ["resume", "com.google.Chrome", "42", "1000.5"])
    }

    @Test("without a usable answer nothing counts as paused", arguments: [nil, "", "error", #"{"result":"nothing plays"}"#])
    func noAnswer(output: String?) {
        let system = SystemMediaPlayer(run: { _ in output }, microphoneUsers: { [] }, log: { _ in })
        #expect(system.pauseIfPlaying() == nil)
    }
}
