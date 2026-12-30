import Foundation

protocol MediaPlaybackManaging: AnyObject {
    func beginDictationMediaPause(enabled: Bool)
    func restoreDictationMediaPause()
}

/// Media that muesli paused, and when.
struct PausedMedia: Codable, Equatable {
    let id: String
    let pid: Int32
    let pausedAt: Double
}

protocol MediaPlayer {
    /// Pauses what is playing. Nil when nothing plays or the player is in a call.
    func pauseIfPlaying() -> PausedMedia?
    /// Continues only if this media is still where muesli left it.
    func resume(_ media: PausedMedia)
}

/// Pauses music and videos while a dictation records.
final class MediaPlaybackController: MediaPlaybackManaging {
    private let player: MediaPlayer
    /// Asking the system takes about 0.1 s, so nothing waits for this queue. Its order
    /// makes sure that a pause has finished before the same media continues.
    private let queue: DispatchQueue
    private var paused: PausedMedia?

    init(player: MediaPlayer = SystemMediaPlayer(), queue: DispatchQueue = DispatchQueue(label: "com.muesli.media-playback", qos: .userInitiated)) {
        self.player = player
        self.queue = queue
    }

    func beginDictationMediaPause(enabled: Bool) {
        guard enabled else { return }
        queue.async { [self] in
            // Without a new pause, an earlier one is still owed its end.
            if let media = player.pauseIfPlaying() { paused = media }
        }
    }

    func restoreDictationMediaPause() {
        queue.async { [self] in
            guard let media = paused else { return }
            paused = nil
            player.resume(media)
        }
    }

    func waitForIdle() { queue.sync {} }
}

/// The player shown in Control Center.
///
/// Since macOS 15.4 only Apple's own programs may read what is playing, so this runs a
/// script in `osascript`. The play/pause key is no replacement: it starts paused media.
/// The script sends "pause" and "play" instead, which never do the opposite.
struct SystemMediaPlayer: MediaPlayer {
    var run: ([String]) -> String? = Self.runScript
    var microphoneUsers: () -> [String] = { AudioProcessAttributionCollector().activeInputProcesses().map(\.bundleID) }
    var log: (String) -> Void = { DictationEventLog.shared.write($0) }

    /// Calls can show up as media too. Their apps are never touched.
    static let callApps = Array(MeetingCandidateResolver.dedicatedApps.keys) + MeetingCandidateResolver.systemCallBundleIDs + ["com.hnc.Discord"]

    private struct Answer: Decodable {
        let result: String
        let media: PausedMedia?
    }

    func pauseIfPlaying() -> PausedMedia? {
        // A browser that uses the microphone is in a call, also when it plays a video.
        let own = Bundle.main.bundleIdentifier
        let untouched = Self.callApps + microphoneUsers().filter { $0 != own }
        guard let answer = ask(["pause"] + untouched) else { return nil }
        log("media pause: \(answer.result) \(answer.media?.id ?? "")")
        return answer.media
    }

    func resume(_ media: PausedMedia) {
        guard let answer = ask(["resume", media.id, String(media.pid), String(media.pausedAt)]) else { return }
        log("media resume: \(answer.result) \(media.id)")
    }

    private func ask(_ arguments: [String]) -> Answer? {
        guard let output = run(arguments),
              let answer = try? JSONDecoder().decode(Answer.self, from: Data(output.utf8)) else {
            log("media \(arguments[0]): no answer from the system")
            return nil
        }
        return answer
    }

    private static func runScript(_ arguments: [String]) -> String? {
        let process = Process(), output = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = ["-l", "JavaScript", "-e", script] + arguments
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        guard (try? process.run()) != nil else { return nil }
        let timeout = DispatchWorkItem { process.terminate() }
        DispatchQueue.global().asyncAfter(deadline: .now() + 4, execute: timeout)
        let data = output.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        timeout.cancel()
        return process.terminationStatus == 0 ? String(decoding: data, as: UTF8.self) : nil
    }

    /// `lastPlayingDate` is the last moment anything played. If it lies after muesli's pause,
    /// the user has started something in between, and paused it again if it is silent now.
    private static let script = """
    function run(argv) {
      ObjC.import('Foundation');
      $.NSBundle.bundleWithPath('/System/Library/PrivateFrameworks/MediaRemote.framework/').load;
      ObjC.bindFunction('MRMediaRemoteSendCommand', ['bool', ['int', 'id']]);
      const request = $.NSClassFromString('MRNowPlayingRequest');
      const answer = (result, media) => JSON.stringify({ result: result, media: media });
      const client = request.localNowPlayingPlayerPath.client;
      const id = ObjC.unwrap(client.bundleIdentifier);
      if (!id) return answer('nothing there');
      const playing = () => request.localIsPlaying;
      const settle = (wanted) => { for (let i = 0; i < 50 && playing() !== wanted; i++) $.NSThread.sleepForTimeInterval(0.02); };
      if (argv[0] === 'pause') {
        if (!playing()) return answer('nothing plays');
        const names = [id, ObjC.unwrap(client.parentApplicationBundleIdentifier)].filter(Boolean);
        const same = (a, b) => a === b || a.startsWith(b + '.') || b.startsWith(a + '.');
        if (argv.slice(1).some((app) => names.some((name) => same(name, app)))) return answer('left alone, in a call');
        $.MRMediaRemoteSendCommand(1, $());
        settle(false);
        return answer(playing() ? 'did not pause' : 'paused', { id: id, pid: client.processIdentifier, pausedAt: Date.now() / 1000 });
      }
      if (playing()) return answer('left alone, plays already');
      if (id !== argv[1] || client.processIdentifier !== Number(argv[2])) return answer('left alone, another player');
      if (request.localLastPlayingDate.timeIntervalSince1970 > Number(argv[3]) + 1) return answer('left alone, used in between');
      $.MRMediaRemoteSendCommand(0, $());
      settle(true);
      return answer(playing() ? 'resumed' : 'did not resume');
    }
    """
}
