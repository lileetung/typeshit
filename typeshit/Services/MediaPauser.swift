import Foundation

/// Pauses whatever the Now Playing app is playing, such as Music, Spotify or
/// a video in a browser, while the user speaks, and resumes it afterwards.
///
/// It sends Pause and Play rather than the play/pause toggle, and plays again
/// only what it paused, so it never starts something the user had stopped.
@MainActor
final class MediaPauser {
    enum Command: UInt32 {
        case play = 0
        case pause = 1
    }

    struct Controls {
        var isPlaying: () async -> Bool
        var send: (Command) -> Bool
    }

    private enum State: Equatable {
        case idle
        case checking(Int)
        case paused
    }

    private let controls: Controls
    private var state = State.idle
    private var checkCount = 0

    init(controls: Controls = .live) {
        self.controls = controls
    }

    /// Returns the check, for tests to wait on.
    @discardableResult
    func pauseIfPlaying() -> Task<Void, Never>? {
        guard state == .idle else { return nil }
        checkCount += 1
        let check = checkCount
        state = .checking(check)
        return Task {
            let playing = await controls.isPlaying()
            // Recording may have ended while the check ran.
            guard state == .checking(check) else { return }
            state = playing && controls.send(.pause) ? .paused : .idle
        }
    }

    func resume() {
        if state == .paused {
            _ = controls.send(.play)
        }
        state = .idle
    }
}

extension MediaPauser.Controls {
    static let live = MediaPauser.Controls(
        isPlaying: { await NowPlaying.isPlaying() },
        send: { NowPlaying.send($0) }
    )
}

/// Talks to MediaRemote, the private framework behind Control Center's Now
/// Playing controls.
///
/// Since macOS 15.4, MediaRemote tells processes outside Apple that nothing is
/// playing, though it still accepts their commands. Apple's own osascript may
/// still ask, so typeshit asks through it.
private enum NowPlaying {
    private typealias SendCommand = @convention(c) (UInt32, CFDictionary?) -> Bool
    private typealias GetIsPlaying = @convention(c) (
        DispatchQueue,
        @escaping @convention(block) (Bool) -> Void
    ) -> Void

    private static let frameworkPath = "/System/Library/PrivateFrameworks/MediaRemote.framework"
    private static let framework = dlopen("\(frameworkPath)/MediaRemote", RTLD_LAZY)

    /// Prints playing or paused, or unknown on systems without
    /// MRNowPlayingRequest.
    private static let script = """
        ObjC.import('Foundation');
        $.NSBundle.bundleWithPath('\(frameworkPath)').load;
        const request = $.NSClassFromString('MRNowPlayingRequest');
        request.isNil() ? 'unknown' : (request.localIsPlaying ? 'playing' : 'paused');
        """

    static func send(_ command: MediaPauser.Command) -> Bool {
        guard let sendCommand: SendCommand = symbol("MRMediaRemoteSendCommand") else { return false }
        return sendCommand(command.rawValue, nil)
    }

    static func isPlaying() async -> Bool {
        switch await askOsascript() {
        case "playing": return true
        case "unknown": return await askInProcess()
        default: return false
        }
    }

    /// Asking typeshit's own process works only before macOS 15.4.
    private static func askInProcess() async -> Bool {
        guard let getIsPlaying: GetIsPlaying = symbol("MRMediaRemoteGetNowPlayingApplicationIsPlaying") else {
            return false
        }
        return await withCheckedContinuation { continuation in
            getIsPlaying(.main) { continuation.resume(returning: $0) }
        }
    }

    private static func askOsascript() async -> String? {
        await Task.detached(priority: .userInitiated) {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
            process.arguments = ["-l", "JavaScript", "-e", script]
            let output = Pipe()
            process.standardInput = FileHandle.nullDevice
            process.standardOutput = output
            process.standardError = FileHandle.nullDevice
            let termination = AsyncStream<Int32> { continuation in
                process.terminationHandler = { finished in
                    continuation.yield(finished.terminationStatus)
                    continuation.finish()
                }
            }
            do {
                try process.run()
            } catch {
                return nil
            }
            // It answers in about 50 ms. Give up rather than pause the music
            // partway through a recording.
            DispatchQueue.global().asyncAfter(deadline: .now() + 2) {
                if process.isRunning { process.terminate() }
            }
            var iterator = termination.makeAsyncIterator()
            guard await iterator.next() == 0 else { return nil }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            return String(decoding: data, as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
        }.value
    }

    private static func symbol<T>(_ name: String) -> T? {
        guard let framework, let pointer = dlsym(framework, name) else { return nil }
        return unsafeBitCast(pointer, to: T.self)
    }
}
