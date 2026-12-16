import AppKit
import AVFoundation
import Combine
import Foundation

struct EnvironmentStatus: Equatable {
    var runtimeReady = false
    var selectedASRModelReady = false
    /// enginebay is installed, so typeshit can start the local engine itself.
    var strataLauncherInstalled = false
    var strataRunning = false
    var isCheckingStrata = true
}

@MainActor
final class AppState: ObservableObject {
    static let shared = AppState()

    enum Phase: Equatable {
        case idle
        case recording(startedAt: Date)
        case transcribing
        case polishing
        case inserting
        case success
        case copied
        case failure(String)

        var menuBarSymbol: String {
            switch self {
            case .recording: "waveform.circle.fill"
            case .transcribing, .polishing, .inserting: "ellipsis.circle"
            case .success: "checkmark.circle.fill"
            case .copied: "doc.on.clipboard"
            case .failure: "exclamationmark.circle.fill"
            case .idle: "waveform.circle"
            }
        }

        var title: String {
            switch self {
            case .idle: "Ready"
            case .recording: "Listening…"
            case .transcribing: "Transcribing…"
            case .polishing: "Polishing text…"
            case .inserting: "Pasting…"
            case .success: "Pasted"
            case .copied: "Copied — ⌘V to paste"
            case .failure(let message): message
            }
        }

        var isBusy: Bool {
            switch self {
            case .transcribing, .polishing, .inserting: true
            default: false
            }
        }
    }

    @Published private(set) var phase: Phase = .idle {
        didSet { NSLog("typeshit phase: %@", phase.title) }
    }
    @Published private(set) var runtimeState: RuntimeState = RuntimeLocator.currentState()
    @Published private(set) var lastTranscript = ""
    @Published private(set) var accessibilityGranted = false {
        didSet {
            guard accessibilityGranted, !oldValue else { return }
            // A modifier-only shortcut is watched with an event monitor and a
            // mouse button with an event tap. Both work only with Accessibility
            // access, so set them up again once it arrives.
            if !isHotKeySuspended, settings.dictationShortcut.isModifierOnly {
                registerHotKey(settings.dictationShortcut)
            }
            registerMouseButton(settings.dictationMouseButton)
        }
    }
    @Published private(set) var audioLevel: Float = 0
    @Published private(set) var lastFailureDetail = ""
    @Published private(set) var installerOutput = ""
    @Published private(set) var isInstallingRuntime = false
    @Published private(set) var preparingASRModel: ASRModel?
    @Published private(set) var asrModelDownloadProgress: RuntimeInstallProgress?
    @Published private(set) var asrModelDownloadError = ""
    @Published private(set) var strataModels: [StrataModel] = []
    @Published private(set) var isStartingStrata = false
    @Published private(set) var strataStartError = ""
    @Published private(set) var environmentStatus = EnvironmentStatus()
    @Published private(set) var shortcutError = ""
    @Published private(set) var mouseButtonError = ""

    let settings: AppSettings
    let history = DictationHistoryStore()

    /// The model that polishes transcripts; nil while Strata is not running.
    var strataModel: StrataModel? {
        guard !strataModels.isEmpty else { return nil }
        let chosen = settings.polishingModel.trimmingCharacters(in: .whitespacesAndNewlines)
        if !chosen.isEmpty { return StrataModel(id: chosen) }
        return StrataModel.preferred(in: strataModels)
    }

    private var endpointObserver: AnyCancellable?
    private let recorder = AudioRecorder()
    private let hotKey = GlobalHotKey()
    private let mouseButton = MouseButtonTrigger()
    private let asr: QwenBridge
    private let polisher: TextPolisher
    private let strata: StrataClient
    private let strataLauncher: StrataLauncher
    private let paster = AccessibilityPaster()
    private let mediaPauser = MediaPauser()
    private var targetApplication: String?
    private var didStart = false
    private var didAttemptAutomaticRuntimeInstall = false
    private var automaticASRModelAttempts: Set<ASRModel> = []
    private var phaseResetTask: Task<Void, Never>?
    private var shortcutObserver: AnyCancellable?
    private var mouseButtonObserver: AnyCancellable?
    private var isHotKeySuspended = false
    private var isStartingRecording = false
    /// When the shortcut or mouse button went down in hold mode; nil while
    /// neither is held.
    private var holdStartedAt: Date?
    /// A hold that ended while the microphone was still starting.
    private var pendingHoldRelease: HoldRelease?

    private enum HoldRelease {
        case transcribe
        case cancel
    }

    /// Releases shorter than this are treated as accidental taps.
    private static let minimumHoldDuration: TimeInterval = 0.3

    init(
        settings: AppSettings? = nil,
        strata: StrataClient = StrataClient(),
        strataLauncher: StrataLauncher = .live
    ) {
        self.settings = settings ?? AppSettings()
        asr = QwenBridge()
        self.strata = strata
        self.strataLauncher = strataLauncher
        polisher = TextPolisher(generator: strata)
    }

    func start() {
        guard !didStart else { return }
        didStart = true
        registerHotKey(settings.dictationShortcut)
        // `$dictationShortcut` publishes before the property changes, so use
        // the value it delivers rather than reading the setting back.
        shortcutObserver = settings.$dictationShortcut
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] shortcut in self?.registerHotKey(shortcut) }
        applyPolishingEndpoint()
        endpointObserver = Publishers.CombineLatest3(
            settings.$polishingBaseURL, settings.$polishingAPIKey, settings.$polishingModel
        )
        .dropFirst()
        .debounce(for: .seconds(0.6), scheduler: DispatchQueue.main)
        .sink { [weak self] _ in
            self?.applyPolishingEndpoint()
            Task { await self?.checkStrata() }
        }
        registerMouseButton(settings.dictationMouseButton)
        mouseButtonObserver = settings.$dictationMouseButton
            .dropFirst()
            .removeDuplicates()
            .sink { [weak self] button in self?.registerMouseButton(button) }
        refreshEnvironment(autoInstallManagedComponents: true)
    }

    private func applyPolishingEndpoint() {
        strata.configure(baseURL: settings.resolvedPolishingBaseURL, apiKey: settings.polishingAPIKey)
    }

    /// Releases the global shortcut so the shortcut recorder can capture any
    /// key combination, including the current one.
    func suspendHotKey() {
        isHotKeySuspended = true
        hotKey.unregister()
    }

    func resumeHotKey() {
        isHotKeySuspended = false
        registerHotKey(settings.dictationShortcut)
    }

    private func registerHotKey(_ shortcut: DictationShortcut) {
        do {
            try hotKey.register(
                shortcut,
                onPress: { [weak self] in Task { @MainActor in self?.hotKeyPressed() } },
                onRelease: { [weak self] in Task { @MainActor in self?.hotKeyReleased() } },
                onCancel: { [weak self] in Task { @MainActor in self?.hotKeyCancelled() } }
            )
            shortcutError = ""
        } catch {
            shortcutError = "\(shortcut.displayString) is unavailable: \(error.localizedDescription)"
            LocalDiagnostics.append(shortcutError)
        }
    }

    /// Without Accessibility access macOS refuses the event tap, and the
    /// button starts working once access arrives.
    private func registerMouseButton(_ button: DictationMouseButton) {
        mouseButtonError = ""
        guard let buttonNumber = button.buttonNumber else {
            mouseButton.unregister()
            return
        }
        let registered = mouseButton.register(
            buttonNumber: buttonNumber,
            onPress: { [weak self] in Task { @MainActor in self?.mouseButtonPressed() } },
            onRelease: { [weak self] in Task { @MainActor in self?.endHold() } }
        )
        if !registered, accessibilityGranted {
            mouseButtonError = "macOS refused to let typeshit watch the \(button.title.lowercased()). Turn typeshit off and on again in Accessibility settings."
            LocalDiagnostics.append(mouseButtonError)
        }
    }

    private func hotKeyPressed() {
        switch settings.dictationMode {
        case .toggle:
            // A lone modifier acts on release, once it is clear that it was not
            // the start of a key combination.
            if !settings.dictationShortcut.isModifierOnly { toggleDictation() }
        case .hold:
            beginHold()
        }
    }

    private func hotKeyReleased() {
        if settings.dictationMode == .toggle, settings.dictationShortcut.isModifierOnly {
            toggleDictation()
            return
        }
        endHold()
    }

    private func mouseButtonPressed() {
        switch settings.dictationMode {
        case .toggle: toggleDictation()
        case .hold: beginHold()
        }
    }

    private func beginHold() {
        // Ignore key repeat, and a second trigger, while one is held.
        guard holdStartedAt == nil else { return }
        switch phase {
        case .idle, .success, .copied, .failure:
            holdStartedAt = .now
            pendingHoldRelease = nil
            beginRecording()
        case .recording, .transcribing, .polishing, .inserting:
            break
        }
    }

    /// Does nothing unless a hold is in progress, as in toggle mode.
    private func endHold() {
        guard let startedAt = holdStartedAt else { return }
        holdStartedAt = nil
        let release: HoldRelease = Date.now.timeIntervalSince(startedAt) < Self.minimumHoldDuration
            ? .cancel
            : .transcribe
        if isStartingRecording {
            pendingHoldRelease = release
        } else {
            finishHold(release)
        }
    }

    /// The modifier-only shortcut was part of a key combination, so a
    /// recording it started while held is discarded.
    private func hotKeyCancelled() {
        guard holdStartedAt != nil else { return }
        holdStartedAt = nil
        if isStartingRecording {
            pendingHoldRelease = .cancel
        } else {
            finishHold(.cancel)
        }
    }

    private func finishHold(_ release: HoldRelease) {
        guard case .recording = phase else { return }
        switch release {
        case .transcribe: stopAndTranscribe()
        case .cancel: cancelRecording()
        }
    }

    func shutdown() {
        phaseResetTask?.cancel()
        hotKey.unregister()
        mouseButton.unregister()
        recorder.cancel()
        mediaPauser.resume()
        asr.shutdown()
    }

    func toggleDictation() {
        switch phase {
        case .recording:
            stopAndTranscribe()
        case .idle, .success, .copied, .failure:
            beginRecording()
        case .transcribing, .polishing, .inserting:
            break
        }
    }

    func cancelRecording() {
        recorder.cancel()
        mediaPauser.resume()
        audioLevel = 0
        phase = .idle
    }

    func requestAccessibilityPermission() {
        paster.openPermissionSettings()
        accessibilityGranted = paster.isTrusted
    }

    func refreshPermissions() {
        accessibilityGranted = paster.isTrusted
    }

    func refreshEnvironment() {
        refreshEnvironment(autoInstallManagedComponents: false)
    }

    private func refreshEnvironment(autoInstallManagedComponents: Bool) {
        let newRuntimeState = RuntimeLocator.currentState()
        runtimeState = newRuntimeState
        refreshPermissions()
        environmentStatus.runtimeReady = newRuntimeState.isReady
        environmentStatus.selectedASRModelReady = RuntimeLocator.isModelInstalled(settings.asrModel.modelID)
        environmentStatus.strataLauncherInstalled = strataLauncher.isInstalled()

        if autoInstallManagedComponents,
           !didAttemptAutomaticRuntimeInstall,
           !environmentStatus.runtimeReady {
            didAttemptAutomaticRuntimeInstall = true
            installRuntime(automatic: true)
        }
        if environmentStatus.runtimeReady {
            ensureSelectedASRModelAvailable()
        }

        // Strata is not started here: it holds about 20 GB, so it starts only
        // when the user dictates or asks for it in Settings.
        Task { await checkStrata() }
    }

    private func checkStrata() async {
        do {
            strataModels = try await strata.availableModels()
        } catch {
            strataModels = []
        }
        environmentStatus.strataRunning = !strataModels.isEmpty
        environmentStatus.isCheckingStrata = false
    }

    func installRuntime() {
        installRuntime(automatic: false)
    }

    func ensureSelectedASRModelAvailable(retry: Bool = false) {
        environmentStatus.selectedASRModelReady = RuntimeLocator.isModelInstalled(settings.asrModel.modelID)
        if retry { asrModelDownloadError = "" }
        guard !environmentStatus.runtimeReady || !environmentStatus.selectedASRModelReady else { return }
        guard retry || !automaticASRModelAttempts.contains(settings.asrModel) else { return }
        installRuntime(automatic: true)
    }

    private func installRuntime(automatic: Bool) {
        guard !isInstallingRuntime else { return }
        let model = settings.asrModel
        automaticASRModelAttempts.insert(model)
        isInstallingRuntime = true
        preparingASRModel = model
        asrModelDownloadProgress = nil
        asrModelDownloadError = ""
        installerOutput = automatic
            ? "Preparing the selected speech recognition model…"
            : "Preparing the speech recognition runtime…"
        Task {
            do {
                let output = try await RuntimeInstaller.install(modelID: model.modelID) { progress in
                    self.asrModelDownloadProgress = progress
                }
                installerOutput = output
            } catch {
                installerOutput = error.localizedDescription
                if settings.asrModel == model {
                    asrModelDownloadError = error.localizedDescription
                }
            }
            isInstallingRuntime = false
            preparingASRModel = nil
            asrModelDownloadProgress = nil
            refreshEnvironment()
            if settings.asrModel != model {
                ensureSelectedASRModelAvailable()
            }
        }
    }

    /// Starts the local engine through enginebay. Dictations paste the raw transcript
    /// until it answers; then a warm-up request reads the weights polishing
    /// needs, so the next dictation does not wait for them.
    func startStrata() {
        guard !isStartingStrata, environmentStatus.strataLauncherInstalled else { return }
        isStartingStrata = true
        strataStartError = ""
        LocalDiagnostics.append("Starting the local engine")
        Task {
            do {
                try await strataLauncher.start()
                // The helper also returns at once when another start is
                // already under way, so wait for the API itself.
                let deadline = Date.now.addingTimeInterval(300)
                await checkStrata()
                while !environmentStatus.strataRunning, Date.now < deadline {
                    try await Task.sleep(for: .seconds(2))
                    await checkStrata()
                }
                if !environmentStatus.strataRunning {
                    strataStartError = "The local engine did not answer within 5 minutes"
                }
            } catch {
                strataStartError = error.localizedDescription
                await checkStrata()
            }
            isStartingStrata = false
            if strataStartError.isEmpty {
                LocalDiagnostics.append("The local engine is running")
                prepareStrata(targetApplication: nil)
            } else {
                LocalDiagnostics.append("Local engine start failed: \(strataStartError)")
            }
        }
    }

    func copyLastTranscript() {
        guard !lastTranscript.isEmpty else { return }
        _ = paster.copyToClipboard(lastTranscript)
    }

    private func beginRecording() {
        guard !phase.isBusy, !isStartingRecording else { return }
        runtimeState = RuntimeLocator.currentState()
        guard runtimeState.isReady else {
            phase = .failure("Set up speech recognition in General first")
            return
        }
        guard RuntimeLocator.isModelInstalled(settings.asrModel.modelID) else {
            phase = .failure("Download the selected speech model in General first")
            return
        }

        isStartingRecording = true
        Task { [weak self] in
            guard let self else { return }
            defer {
                isStartingRecording = false
                if let release = pendingHoldRelease {
                    pendingHoldRelease = nil
                    finishHold(release)
                }
            }
            guard await AudioRecorder.requestMicrophonePermission() else {
                phase = .failure("Microphone permission is required")
                return
            }

            do {
                let frontmostApplication = NSWorkspace.shared.frontmostApplication
                targetApplication = frontmostApplication?.localizedName
                paster.prepareForInsertion(into: frontmostApplication)
                prepareStrata(targetApplication: targetApplication)
                lastFailureDetail = ""
                LocalDiagnostics.append("Recording started; target=\(targetApplication ?? "unknown")")
                try recorder.start { [weak self] level in
                    DispatchQueue.main.async {
                        self?.audioLevel = level
                    }
                }
                phase = .recording(startedAt: .now)
                if settings.pausesMediaWhileRecording {
                    mediaPauser.pauseIfPlaying()
                }
            } catch {
                fail(stage: "Recording", error: error)
            }
        }
    }

    private func stopAndTranscribe() {
        mediaPauser.resume()
        let audioURL: URL
        do {
            audioURL = try recorder.stop()
            audioLevel = 0
        } catch {
            fail(stage: "Recording", error: error)
            return
        }

        phase = .transcribing
        let currentSettings = settings.snapshot
        let appName = targetApplication

        Task {
            defer { try? FileManager.default.removeItem(at: audioURL) }

            do {
                let result = try await asr.transcribe(
                    audioURL: audioURL,
                    model: currentSettings.asrModel.modelID,
                    language: currentSettings.language.runtimeValue,
                    vocabulary: currentSettings.vocabulary
                )
                let rawText = result.text.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !rawText.isEmpty else { throw DictationError.emptyTranscript }
                LocalDiagnostics.append("ASR completed; language=\(result.language); characters=\(rawText.count)")

                var finalText = rawText
                var wasPolished = false
                var note: String?

                phase = .polishing
                if let polishingModel = strataModel {
                    let polishingStartedAt = Date.now
                    do {
                        finalText = try await polisher.polish(
                            rawText,
                            model: polishingModel.id,
                            instructions: currentSettings.polishingPrompt,
                            targetApplication: appName,
                            vocabulary: currentSettings.vocabulary
                        )
                        wasPolished = true
                        let seconds = Date.now.timeIntervalSince(polishingStartedAt)
                        LocalDiagnostics.append("Polishing completed in \(String(format: "%.1f", seconds)) s; model=\(polishingModel.id)")
                    } catch {
                        note = "Polishing with the local engine failed; inserted raw transcript."
                        LocalDiagnostics.append("Polishing failed: \(error.localizedDescription)")
                        // Strata may have been stopped; recheck so the next
                        // dictation starts it again.
                        refreshEnvironment()
                    }
                } else {
                    note = isStartingStrata
                        ? "The local engine is still starting; inserted raw transcript."
                        : "The local engine is not running; inserted raw transcript."
                }

                // Keep the recognized text before attempting the macOS paste.
                // Accessibility can fail independently of ASR, and must never
                // make a successful local transcription disappear.
                lastTranscript = finalText
                phase = .inserting
                do {
                    try await paster.insert(finalText)
                    recordDictation(
                        rawText: rawText,
                        finalText: finalText,
                        language: result.language,
                        application: appName,
                        wasPolished: wasPolished,
                        note: note
                    )
                    accessibilityGranted = paster.isTrusted
                    phase = .success
                    resetPhaseSoon()
                } catch {
                    let copied = paster.copyToClipboard(finalText)
                    accessibilityGranted = paster.isTrusted
                    let pasteNote = copied
                        ? "Transcript copied for manual paste. \(error.localizedDescription)"
                        : "Automatic paste and clipboard copy both failed."
                    recordDictation(
                        rawText: rawText,
                        finalText: finalText,
                        language: result.language,
                        application: appName,
                        wasPolished: wasPolished,
                        note: [note, pasteNote].compactMap { $0 }.joined(separator: " ")
                    )
                    if copied {
                        lastFailureDetail = ""
                        LocalDiagnostics.append("Transcript copied for manual paste; reason=\(error.localizedDescription)")
                        phase = .copied
                        resetPhaseSoon(after: .seconds(3))
                    } else {
                        fail(stage: "Automatic paste", error: error)
                    }
                }
            } catch DictationError.emptyTranscript {
                // Silence is not a fault to investigate, so the HUD message is
                // enough and General shows nothing.
                lastFailureDetail = ""
                LocalDiagnostics.append("No speech detected")
                phase = .failure(DictationError.emptyTranscript.localizedDescription)
                resetPhaseSoon(after: .seconds(3))
            } catch {
                fail(stage: "Speech recognition", error: error)
            }
        }
    }

    /// Gets Strata ready while the user speaks: starts it when it is not
    /// running, and otherwise sends the polishing prompt for this destination
    /// app ahead of the transcript.
    private func prepareStrata(targetApplication: String?) {
        let currentSettings = settings.snapshot
        Task {
            await checkStrata()
            guard let model = strataModel else {
                startStrata()
                return
            }
            do {
                try await polisher.prepare(
                    model: model.id,
                    instructions: currentSettings.polishingPrompt,
                    targetApplication: targetApplication,
                    vocabulary: currentSettings.vocabulary
                )
            } catch {
                LocalDiagnostics.append("Local engine warm-up failed: \(error.localizedDescription)")
            }
        }
    }

    private func fail(stage: String, error: Error) {
        fail(stage: stage, message: error.localizedDescription)
    }

    private func fail(stage: String, message: String) {
        lastFailureDetail = "\(stage): \(message)"
        LocalDiagnostics.append(lastFailureDetail)
        NSLog("typeshit failure: %@", lastFailureDetail)
        phase = .failure(message)
    }

    private func recordDictation(
        rawText: String,
        finalText: String,
        language: String,
        application: String?,
        wasPolished: Bool,
        note: String?
    ) {
        history.add(
            rawText: rawText,
            finalText: finalText,
            language: language,
            application: application,
            wasPolished: wasPolished,
            note: note
        )
    }

    private func resetPhaseSoon(after delay: Duration = .seconds(1.2)) {
        phaseResetTask?.cancel()
        let completedPhase = phase
        phaseResetTask = Task { [weak self] in
            do {
                try await Task.sleep(for: delay)
            } catch {
                return
            }
            guard let self, phase == completedPhase else { return }
            phase = .idle
            phaseResetTask = nil
        }
    }
}

enum DictationError: LocalizedError {
    case emptyTranscript

    var errorDescription: String? {
        switch self {
        case .emptyTranscript: "No speech was detected."
        }
    }
}

private enum LocalDiagnostics {
    static let fileURL = RuntimeLocator.applicationSupportDirectory
        .appendingPathComponent("diagnostics.log")

    static func ensureFileExists() {
        guard !FileManager.default.fileExists(atPath: fileURL.path) else { return }
        do {
            try FileManager.default.createDirectory(
                at: fileURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            try Data().write(to: fileURL, options: .atomic)
        } catch {
            NSLog("Unable to create diagnostics log: %@", error.localizedDescription)
        }
    }

    static func append(_ message: String) {
        #if DEBUG
        // Unit tests drive AppState with stubs; keep their events out of the
        // log the installed app shares.
        if NSClassFromString("XCTestCase") != nil { return }
        #endif
        ensureFileExists()
        let timestamp = ISO8601DateFormatter().string(from: .now)
        guard let data = "[\(timestamp)] \(message)\n".data(using: .utf8) else { return }
        do {
            let handle = try FileHandle(forWritingTo: fileURL)
            try handle.seekToEnd()
            try handle.write(contentsOf: data)
            try handle.close()
        } catch {
            NSLog("Unable to write diagnostics log: %@", error.localizedDescription)
        }
    }
}
