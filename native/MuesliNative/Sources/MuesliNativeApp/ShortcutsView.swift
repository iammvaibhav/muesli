import SwiftUI
import AppKit
import MuesliCore

struct ShortcutsView: View {
    @Bindable var appState: AppState
    let controller: MuesliController
    @State private var permissionMonitoringClientID = UUID()
    @State var recorder = HotkeyShortcutRecorder()
    @State private var dictationShortcutMessage: String?
    @State private var computerUseShortcutMessage: String?
    @State private var quilShortcutMessage: String?
    @State private var meetingRecordingShortcutMessage: String?
    @State private var feedbackCaptureShortcutMessage: String?
    @State private var pendingShortcut: PendingShortcut?
    @State private var dictationSlot = DictationSlot.main
    @State private var globeKeyHasSystemAction = false

    /// The dictation shortcut a capture belongs to.
    private enum DictationSlot: Equatable {
        case main, new, additional(UUID)
    }

    private struct PendingShortcut: Equatable {
        let id = UUID()
        let target: ShortcutAssignment
        let config: HotkeyConfig
        static func == (lhs: Self, rhs: Self) -> Bool { lhs.id == rhs.id }
    }

    var body: some View {
        // Build once for this surface; Observation refreshes dynamic choices.
        let _ = appState.config
        return settingsContent.environment(\.muesliSettingDefinitions,
            controller.settingsDefinitions(availability: appState.settingsModelAvailability))
    }

    private var settingsContent: some View {
        ScrollViewReader { proxy in
            ScrollView {
                VStack(alignment: .leading, spacing: MuesliTheme.spacing24) {
                    Text("Shortcuts")
                        .font(MuesliTheme.title1())
                        .foregroundStyle(MuesliTheme.textPrimary)

                    Text("Choose your preferred shortcuts for dictation and computer use commands.")
                        .font(MuesliTheme.body())
                        .foregroundStyle(MuesliTheme.textSecondary)

                    dictationShortcutSection

                    computerUseShortcutSection

                    quilShortcutSection.id(ShortcutAssignment.quil)

                    feedbackCaptureShortcutSection.id(ShortcutAssignment.feedbackCapture)

                    meetingRecordingShortcutSection

                    doubleTapSection

                    resetButton
                }
                .padding(.horizontal, MuesliTheme.spacing32)
                .padding(.top, MuesliTheme.pageTop)
                .padding(.bottom, MuesliTheme.spacing32)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
            .onAppear {
                scrollToFeatureTourTarget(using: proxy)
                if let target = appState.requestedShortcutAssignment {
                    appState.requestedShortcutAssignment = nil
                    proxy.scrollTo(target, anchor: .center)
                    if hotkey(for: target) == .unassigned { startRecording(target, enableAfterCapture: true) }
                }
            }
            .onChange(of: appState.activeFeatureTourTarget) { _, _ in
                scrollToFeatureTourTarget(using: proxy)
            }
        }
        .onAppear {
            globeKeyHasSystemAction = GlobeKeySetting.hasSystemAction()
            controller.beginInteractionPermissionMonitoring(clientID: permissionMonitoringClientID)
            reconcilePushToTalkState()
            reconcileIndependentShortcutState()
        }
        .onChange(of: appState.interactionPermissionSnapshot) { _, snapshot in
            guard let snapshot else { return }
            reconcilePushToTalkState(permissions: snapshot.onboardingSnapshot)
            reconcileIndependentShortcutState()
        }
        .onChange(of: appState.config.enablePushToTalk) { _, enabled in
            if !enabled, recordingTarget == .dictation { stopRecording() }
        }
        .onChange(of: appState.config.enableComputerUseHotkey) { _, enabled in
            reconcileIndependentShortcutState()
            if !enabled, recordingTarget == .computerUse { stopRecording() }
        }
        .onChange(of: appState.config.enableQuilMode) { _, enabled in
            reconcileIndependentShortcutState()
            if !enabled, recordingTarget == .quil { stopRecording() }
        }
        .onChange(of: appState.config.enableFeedbackCapture) { _, enabled in
            if !enabled, recordingTarget == .feedbackCapture { stopRecording() }
        }
        .onChange(of: appState.config.enableMeetingRecordingHotkey) { _, enabled in
            reconcileIndependentShortcutState()
            if !enabled, recordingTarget == .meetingRecording { stopRecording() }
        }
        .onDisappear {
            controller.endInteractionPermissionMonitoring(clientID: permissionMonitoringClientID)
            stopRecording()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in stopRecording() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            globeKeyHasSystemAction = GlobeKeySetting.hasSystemAction()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSWindow.didResignKeyNotification)) { notification in
            recorder.windowDidResignKey(notification.object as? NSWindow)
        }
    }

    private func scrollToFeatureTourTarget(using proxy: ScrollViewProxy) {
        guard let target = appState.activeFeatureTourTarget,
              target == .computerUseShortcut || target == .dictationRecordingMode else { return }
        DispatchQueue.main.async {
            withAnimation(.easeInOut(duration: 0.2)) {
                proxy.scrollTo(target.rawValue, anchor: .center)
            }
        }
    }

    private var recordingTarget: ShortcutTarget? { recorder.target }

    private var isDictationCombinationToggle: Bool {
        appState.config.isDictationCombinationToggle
    }

    private func dictationSettingRow<Control: View>(_ label: String, @ViewBuilder control: () -> Control) -> some View {
        HStack(spacing: MuesliTheme.spacing12) {
            Text(label)
                .font(MuesliTheme.caption())
                .foregroundStyle(MuesliTheme.textSecondary)
            Spacer(minLength: MuesliTheme.spacing16)
            control().frame(width: 240, alignment: .trailing)
        }
        .disabled(!isPushToTalkEnabled || recordingTarget != nil || pendingShortcut != nil)
        .opacity(isPushToTalkEnabled ? 1 : 0.55)
    }

    private var dictationCombinationActivationControl: some View {
        dictationSettingRow("Recording mode") {
            MuesliSettingControl(controller: controller, id: "dictation_activation")
            .help("Press to toggle: press once to start, again to stop. A single modifier counts only when tapped by itself.")
        }
        .id(FeatureTourTarget.dictationRecordingMode.rawValue)
        .featureTourTarget(.dictationRecordingMode)
    }

    /// Model, language and script of the main shortcut: the app's own dictation settings.
    @ViewBuilder
    private var mainModelControls: some View {
        dictationSettingRow("Model") {
            if appState.dictationProvider.isHosted {
                Text(appState.dictationProvider.label)
                    .font(MuesliTheme.body())
                    .foregroundStyle(MuesliTheme.textPrimary)
            } else {
                MuesliSettingControl(controller: controller, id: "dictation_model",
                    allowedChoiceIDs: Set(BackendOption.discoverableOptions
                        .filter { appState.settingsModelAvailability.contains($0) || $0 == appState.selectedBackend }
                        .map(\.settingID)))
            }
        }
        if !appState.dictationProvider.isHosted {
            ForEach(DictationModelOption.all, id: \.id) { option in
                let choices = option.choices(appState.selectedBackend)
                if !choices.isEmpty {
                    dictationSettingRow(option.label) {
                        MuesliSettingControl(controller: controller, id: option.id,
                                             allowedChoiceIDs: Set(choices.map(\.id)))
                    }
                }
            }
        }
    }

    private func additionalDictationShortcut(_ shortcut: DictationShortcut) -> some View {
        VStack(alignment: .leading, spacing: MuesliTheme.spacing16) {
            HStack(spacing: MuesliTheme.spacing12) {
                hotkeyBadge(shortcut.hotkey)
                compactChangeButton(for: .dictation, slot: .additional(shortcut.id))
                Spacer(minLength: MuesliTheme.spacing16)
                Button { controller.removeDictationShortcut(shortcut.id) } label: {
                    Text("Remove")
                        .font(MuesliTheme.body())
                        .foregroundStyle(MuesliTheme.textSecondary)
                        .padding(.horizontal, MuesliTheme.spacing8)
                        .frame(minHeight: 30)
                }
                .buttonStyle(.muesli(.quiet))
                .padding(.trailing, -MuesliTheme.spacing8)
                .disabled(recordingTarget != nil || pendingShortcut != nil)
                .accessibilityLabel("Remove dictation shortcut \(shortcut.hotkey.label)")
            }
            ForEach(controller.definitions(for: shortcut), id: \.id) { definition in
                dictationSettingRow(definition.label) {
                    MuesliSettingControl(controller: controller, id: definition.id, scopedDefinition: definition)
                }
            }
        }
    }

    private var globeKeyNote: some View {
        HStack(alignment: .firstTextBaseline, spacing: MuesliTheme.spacing12) {
            SettingsNote("macOS also acts when you press fn. In Keyboard settings, set “Press 🌐 key to” to “Do Nothing”.", tone: .warning)
            Button { GlobeKeySetting.openSystemSettings() } label: {
                Text("Open Keyboard settings")
                    .font(MuesliTheme.body())
                    .foregroundStyle(MuesliTheme.accentText)
                    .padding(.horizontal, MuesliTheme.spacing8)
                    .frame(minHeight: 30)
            }
            .buttonStyle(.muesli(.quiet))
        }
    }

    private var isPushToTalkEnabled: Bool {
        appState.config.enablePushToTalk
    }

    private func shortcutSwitch(_ shortcut: OptionalShortcut) -> some View {
        MuesliSettingControl(controller: controller, id: shortcut.toggleID, onShortcutCapture: { target, _ in
            startRecording(target, enableAfterCapture: true)
        })
    }

    private var pushToTalkPermissionMessage: String {
        PushToTalkEnablementPolicy.PermissionProfile.resolved(
            for: appState.config.resolvedOnboardingUseCase
        ).missingPermissionsMessage
    }

    private typealias ShortcutTarget = ShortcutAssignment

    private var dictationShortcutSection: some View {
        VStack(alignment: .leading, spacing: MuesliTheme.spacing16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: MuesliTheme.spacing4) {
                    Text("Dictation")
                        .font(MuesliTheme.headline())
                        .foregroundStyle(MuesliTheme.textPrimary)
                    Text("Each shortcut has its own recording mode and model")
                        .font(MuesliTheme.caption())
                        .foregroundStyle(MuesliTheme.textSecondary)
                }
                Spacer()
                MuesliSettingControl(controller: controller, id: "push_to_talk")
                    .toggleStyle(.switch)
                    .tint(MuesliTheme.toggleAccent)
                    .labelsHidden()
            }

            Divider()
                .background(MuesliTheme.surfaceBorder)

            pushToTalkControls

            dictationCombinationActivationControl

            mainModelControls

            ForEach(appState.config.additionalDictationShortcuts) { shortcut in
                Divider().background(MuesliTheme.surfaceBorder)
                additionalDictationShortcut(shortcut)
            }

            Divider().background(MuesliTheme.surfaceBorder)

            compactChangeButton(for: .dictation, slot: .new)

            if !isPushToTalkEnabled {
                pushToTalkDisabledMessage
            }

            if globeKeyHasSystemAction, appState.config.dictationHotkeys.contains(where: { $0.keyCode == 63 }) {
                globeKeyNote
            }

            captureGuidance(for: .dictation)
            if let dictationShortcutMessage {
                shortcutMessage(dictationShortcutMessage)
            }
        }
        .padding(MuesliTheme.spacing16)
        .background(MuesliTheme.backgroundRaised)
        .clipShape(RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium))
        .overlay(
            RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium)
                .strokeBorder(MuesliTheme.surfaceBorder, lineWidth: 1)
        )
    }

    private var computerUseShortcutSection: some View {
        VStack(alignment: .leading, spacing: MuesliTheme.spacing16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: MuesliTheme.spacing4) {
                    Text("Computer Use Command")
                        .font(MuesliTheme.headline())
                        .foregroundStyle(MuesliTheme.textPrimary)
                    Text("Hold to record a command, release to plan and run it")
                        .font(MuesliTheme.caption())
                        .foregroundStyle(MuesliTheme.textSecondary)
                }
                Spacer()
                shortcutSwitch(.computerUse)
                .toggleStyle(.switch)
                .tint(MuesliTheme.toggleAccent)
                .labelsHidden()
            }
            .id(FeatureTourTarget.computerUseShortcut.rawValue)
            .featureTourTarget(.computerUseShortcut)

            Divider()
                .background(MuesliTheme.surfaceBorder)

            shortcutControls(
                target: .computerUse,
                threshold: appState.config.computerUseHotkeyTriggerThresholdMS,
                isEnabled: appState.config.enableComputerUseHotkey
            ) { value in
                controller.updateConfig { $0.computerUseHotkeyTriggerThresholdMS = value }
            }

            captureGuidance(for: .computerUse)
            if appState.config.enableComputerUseHotkey,
               ShortcutHotkeyPolicy.hotkeysConflict(appState.config.computerUseHotkey, appState.config.dictationHotkey) {
                shortcutMessage(ShortcutHotkeyPolicy.conflictMessage(with: "Dictation", hotkey: appState.config.dictationHotkey))
            } else if let computerUseShortcutMessage {
                shortcutMessage(computerUseShortcutMessage)
            }
        }
        .padding(MuesliTheme.spacing16)
        .background(MuesliTheme.backgroundRaised)
        .clipShape(RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium))
        .overlay(
            RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium)
                .strokeBorder(MuesliTheme.surfaceBorder, lineWidth: 1)
        )
    }

    private var feedbackCaptureShortcutSection: some View {
        VStack(alignment: .leading, spacing: MuesliTheme.spacing16) {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    HStack(spacing: MuesliTheme.spacing8) {
                        VidshotIcon().frame(width: 18, height: 18).foregroundStyle(MuesliTheme.accentText)
                        Text("Vidshot").font(MuesliTheme.headline())
                    }
                    Text("Select a window or region to record. Press again to finish.")
                        .font(MuesliTheme.caption()).foregroundStyle(MuesliTheme.textSecondary)
                }
                Spacer()
                shortcutSwitch(.vidshot)
                    .toggleStyle(.switch).tint(MuesliTheme.accent).labelsHidden()
            }
            Divider().background(MuesliTheme.surfaceBorder)
            HStack(spacing: MuesliTheme.spacing12) {
                hotkeyBadge(appState.config.feedbackCaptureHotkey)
                compactChangeButton(for: .feedbackCapture)
                Spacer()
            }
            captureGuidance(for: .feedbackCapture)
            if let feedbackCaptureShortcutMessage { shortcutMessage(feedbackCaptureShortcutMessage) }
        }
        .padding(MuesliTheme.spacing16).background(MuesliTheme.backgroundRaised)
        .clipShape(RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium))
        .overlay(RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium).strokeBorder(MuesliTheme.surfaceBorder, lineWidth: 1))
    }

    private var meetingRecordingShortcutSection: some View {
        VStack(alignment: .leading, spacing: MuesliTheme.spacing16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: MuesliTheme.spacing4) {
                    Text("Meeting Recording")
                        .font(MuesliTheme.headline())
                        .foregroundStyle(MuesliTheme.textPrimary)
                    Text("Toggle meeting recording on/off")
                        .font(MuesliTheme.caption())
                        .foregroundStyle(MuesliTheme.textSecondary)
                }
                Spacer()
                shortcutSwitch(.meeting)
                .toggleStyle(.switch)
                .tint(MuesliTheme.toggleAccent)
                .labelsHidden()
            }

            Divider()
                .background(MuesliTheme.surfaceBorder)

            shortcutControls(
                target: .meetingRecording,
                threshold: appState.config.meetingRecordingHotkeyTriggerThresholdMS,
                isEnabled: appState.config.enableMeetingRecordingHotkey
            ) { value in
                controller.updateConfig { $0.meetingRecordingHotkeyTriggerThresholdMS = value }
            }

            captureGuidance(for: .meetingRecording)
            if let meetingRecordingShortcutMessage {
                shortcutMessage(meetingRecordingShortcutMessage)
            } else if appState.config.enableMeetingRecordingHotkey,
                      let warning = ShortcutHotkeyPolicy.commonGlobalShortcutWarning(for: appState.config.meetingRecordingHotkey) {
                shortcutMessage(warning)
            }
        }
        .padding(MuesliTheme.spacing16)
        .background(MuesliTheme.backgroundRaised)
        .clipShape(RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium))
        .overlay(
            RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium)
                .strokeBorder(MuesliTheme.surfaceBorder, lineWidth: 1)
        )
    }

    private var quilShortcutSection: some View {
        VStack(alignment: .leading, spacing: MuesliTheme.spacing16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: MuesliTheme.spacing4) {
                    HStack(spacing: MuesliTheme.spacing8) {
                        Image(nsImage: QuillIcon.image())
                            .renderingMode(.template)
                            .resizable()
                            .scaledToFit()
                            .frame(width: 16, height: 16)
                            .foregroundStyle(MuesliTheme.accent)
                        Text("Quill")
                            .font(MuesliTheme.headline())
                            .foregroundStyle(MuesliTheme.textPrimary)
                    }
                    Text("Highlight text, hold to speak an editing instruction, then release to replace")
                        .font(MuesliTheme.caption())
                        .foregroundStyle(MuesliTheme.textSecondary)
                }
                Spacer()
                shortcutSwitch(.quil)
                .toggleStyle(.switch)
                .tint(MuesliTheme.toggleAccent)
                .labelsHidden()
            }

            Divider().background(MuesliTheme.surfaceBorder)

            shortcutControls(
                target: .quil,
                threshold: appState.config.quilHotkeyTriggerThresholdMS,
                isEnabled: appState.config.enableQuilMode
            ) { value in
                controller.updateConfig { $0.quilHotkeyTriggerThresholdMS = value }
            }

            captureGuidance(for: .quil)
            if let quilShortcutMessage { shortcutMessage(quilShortcutMessage) }
        }
        .padding(MuesliTheme.spacing16)
        .background(MuesliTheme.backgroundRaised)
        .clipShape(RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium))
        .overlay(
            RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium)
                .strokeBorder(MuesliTheme.surfaceBorder, lineWidth: 1)
        )
    }

    private func hotkeyBadge(_ hotkey: HotkeyConfig) -> some View {
        Text(hotkey.displayLabel)
            .font(MuesliTheme.font(size: 12, weight: .medium, design: .rounded))
            .foregroundStyle(MuesliTheme.textPrimary)
            .padding(.horizontal, MuesliTheme.spacing12)
            .padding(.vertical, MuesliTheme.spacing4)
            .background(MuesliTheme.surfacePrimary)
            .clipShape(RoundedRectangle(cornerRadius: MuesliTheme.cornerSmall))
            .overlay(
                RoundedRectangle(cornerRadius: MuesliTheme.cornerSmall)
                    .strokeBorder(MuesliTheme.surfaceBorder, lineWidth: 1)
            )
            .help(hotkey.label)
    }

    private func shortcutControls(
        target: ShortcutTarget,
        threshold: Int,
        isEnabled: Bool = true,
        onThresholdChange: @escaping (Int) -> Void
    ) -> some View {
        HStack(spacing: MuesliTheme.spacing12) {
            hotkeyBadge(displayedHotkey(for: target))
            // Keep assignment available while disabled so a saved conflict can
            // be repaired before enabling the feature.
            compactChangeButton(for: target)
            Spacer(minLength: MuesliTheme.spacing16)
            if isEnabled {
                thresholdInput(
                    value: threshold,
                    onChange: onThresholdChange
                )
            }
        }
    }

    private var pushToTalkControls: some View {
        HStack(spacing: MuesliTheme.spacing12) {
            hotkeyBadge(displayedHotkey(for: .dictation))
            compactChangeButton(for: .dictation)
            Spacer(minLength: MuesliTheme.spacing16)
            // One delay applies to every hold-to-talk dictation shortcut.
            if isPushToTalkEnabled, !isDictationCombinationToggle
                || appState.config.additionalDictationShortcuts.contains(where: { $0.activation == .pushToTalk }) {
                thresholdInput(
                    value: appState.config.hotkeyTriggerThresholdMS
                ) { value in
                    controller.updateConfig { $0.hotkeyTriggerThresholdMS = value }
                }
            }
        }
    }

    private func hotkey(for target: ShortcutTarget) -> HotkeyConfig {
        appState.config[keyPath: target.keyPath]
    }

    private func thresholdInput(
        value: Int,
        label: String = "Activation delay",
        onChange: @escaping (Int) -> Void
    ) -> some View {
        HStack(spacing: MuesliTheme.spacing8) {
            Text(label)
                .font(MuesliTheme.caption())
                .foregroundStyle(MuesliTheme.textSecondary)

            ActivationDelayField(value: value, resetRevision: $appState.shortcutResetRevision, onCommit: onChange)
            .textFieldStyle(.plain)
            .font(.system(size: 13, weight: .semibold, design: .monospaced))
            .foregroundStyle(MuesliTheme.textPrimary)
            .multilineTextAlignment(.trailing)
            .frame(width: 64)
            .padding(.horizontal, MuesliTheme.spacing8)
            .padding(.vertical, MuesliTheme.spacing4)
            .background(MuesliTheme.surfacePrimary)
            .clipShape(RoundedRectangle(cornerRadius: MuesliTheme.cornerSmall))
            .overlay(
                RoundedRectangle(cornerRadius: MuesliTheme.cornerSmall)
                    .strokeBorder(MuesliTheme.surfaceBorder, lineWidth: 1)
            )

            Text("ms")
                .font(MuesliTheme.caption())
                .foregroundStyle(MuesliTheme.textSecondary)
        }
        .help("How long to hold the shortcut before it activates (\(HotkeyTriggerTiming.minThresholdMilliseconds)–\(HotkeyTriggerTiming.maxThresholdMilliseconds) ms).")
    }

    private var pushToTalkDisabledMessage: some View {
        HStack(spacing: MuesliTheme.spacing8) {
            Image(systemName: "info.circle")
                .foregroundStyle(MuesliTheme.accent)
            Text(pushToTalkDisabledMessageText)
                .font(MuesliTheme.caption())
                .foregroundStyle(MuesliTheme.textSecondary)
        }
    }

    private var pushToTalkDisabledMessageText: String {
        appState.config.resolvedOnboardingUseCase.includesPushToTalk
            ? "Push to Talk is turned off."
            : "Dictation wasn’t enabled during setup."
    }

    private func captureGuidance(for target: ShortcutTarget) -> some View {
        let capturing = recordingTarget == target
        let rejected = capturing && recorder.rejectedChord
        let format = target.formatHint
        return Text(rejected ? "Shortcut not accepted. \(format)"
                    : capturing ? "\(format) Esc to cancel." : format)
            .font(MuesliTheme.caption())
            .foregroundStyle(rejected ? MuesliTheme.warningText : MuesliTheme.textSecondary)
            .fixedSize(horizontal: false, vertical: true)
    }

    private func shortcutMessage(_ message: String) -> some View {
        Text(message)
            .font(MuesliTheme.caption())
            .foregroundStyle(MuesliTheme.warningText)
    }

    private func compactChangeButton(for target: ShortcutTarget, slot: DictationSlot = .main) -> some View {
        let verb = slot == .new ? "Add shortcut" : hotkey(for: target) == .unassigned ? "Assign" : "Change"
        let ownsCapture = target != .dictation || dictationSlot == slot
        let isRecording = ownsCapture && recordingTarget == target
        let isSaving = ownsCapture && pendingShortcut?.target == target
        return Button {
            if isRecording {
                stopRecording()
            } else {
                startRecording(target, slot: slot)
            }
        } label: {
            HStack(spacing: MuesliTheme.spacing8) {
                if isSaving {
                    ProgressView().controlSize(.small)
                }
                Text(isSaving ? "Saving…" : isRecording ? "Cancel" : "\(verb)…")
                    .font(MuesliTheme.body())
                    .foregroundStyle(MuesliTheme.accentText)
            }
            .padding(.horizontal, MuesliTheme.spacing8)
            .frame(minHeight: 30)
        }
        .buttonStyle(.muesli(.quiet))
        .accessibilityLabel(isRecording ? "Cancel recording" : slot == .new ? "Add dictation shortcut" : "\(verb) \(target.label)")
        // The text keeps its column; the invisible padding extends the target into the gap.
        .padding(.leading, -MuesliTheme.spacing8)
        // A new capture cannot start until the previous assignment is saved, so commits
        // cannot complete out of order.
        .disabled(pendingShortcut != nil)
    }



    private func reconcilePushToTalkState(
        permissions: OnboardingPermissionSnapshot? = nil
    ) {
        if let result = controller.reconcilePendingPushToTalkEnableIfReady(permissions: permissions) {
            switch result {
            case .alreadyEnabled, .enabled, .disabled:
                dictationShortcutMessage = nil
            case .shortcutConflict(let message):
                dictationShortcutMessage = message
            case .needsPermissions:
                dictationShortcutMessage = pushToTalkPermissionMessage
            }
            return
        }

        guard isPushToTalkEnabled, let permissions else { return }
        let profile = PushToTalkEnablementPolicy.PermissionProfile.resolved(
            for: appState.config.resolvedOnboardingUseCase
        )
        if profile.hasRequiredPermissions(permissions) {
            if dictationShortcutMessage == profile.missingPermissionsMessage {
                dictationShortcutMessage = nil
            }
        } else if dictationShortcutMessage == nil
                    || dictationShortcutMessage == profile.missingPermissionsMessage {
            dictationShortcutMessage = profile.missingPermissionsMessage
        }
    }

    private func reconcileIndependentShortcutState() {
        let meetingMessage = controller.independentShortcutPermissionMessageIfNeeded(
            isEnabled: appState.config.enableMeetingRecordingHotkey)
        if let meetingMessage { meetingRecordingShortcutMessage = meetingMessage }
        else if meetingRecordingShortcutMessage == ShortcutFeatureEnablementPolicy.missingPermissionsMessage {
            meetingRecordingShortcutMessage = nil
        }
        let permissionMessage = ShortcutFeatureEnablementPolicy.missingPermissionsMessage
        let computerUsePermissionMessage = controller.independentShortcutPermissionMessageIfNeeded(
            isEnabled: appState.config.enableComputerUseHotkey
        )
        if let computerUsePermissionMessage {
            computerUseShortcutMessage = computerUsePermissionMessage
        } else if computerUseShortcutMessage == permissionMessage {
            computerUseShortcutMessage = nil
        }

        let quilPermissionMessage = controller.independentShortcutPermissionMessageIfNeeded(
            isEnabled: appState.config.enableQuilMode
        )
        if let quilPermissionMessage {
            quilShortcutMessage = quilPermissionMessage
        } else if quilShortcutMessage == permissionMessage {
            quilShortcutMessage = nil
        }
    }

    private var doubleTapSection: some View {
        VStack(alignment: .leading, spacing: MuesliTheme.spacing16) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: MuesliTheme.spacing4) {
                    Text("Hands-Free Mode")
                        .font(MuesliTheme.headline())
                        .foregroundStyle(MuesliTheme.textPrimary)
                    Text("Double-tap dictation, Quill, or CUA to start; tap again to stop")
                        .font(MuesliTheme.caption())
                        .foregroundStyle(MuesliTheme.textSecondary)
                }
                Spacer()
                MuesliSettingControl(controller: controller, id: "double_tap_dictation")
                .toggleStyle(.switch)
                .tint(MuesliTheme.toggleAccent)
                .labelsHidden()
            }
        }
        .padding(MuesliTheme.spacing16)
        .background(MuesliTheme.backgroundRaised)
        .clipShape(RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium))
        .overlay(
            RoundedRectangle(cornerRadius: MuesliTheme.cornerMedium)
                .strokeBorder(MuesliTheme.surfaceBorder, lineWidth: 1)
        )
    }

    private var resetButton: some View {
        Button {
            controller.resetShortcutDefaults()
            dictationShortcutMessage = nil
            computerUseShortcutMessage = nil
            meetingRecordingShortcutMessage = nil
            quilShortcutMessage = nil
            feedbackCaptureShortcutMessage = nil
        } label: {
            Text("Reset to Defaults")
                .font(MuesliTheme.body())
                .foregroundStyle(MuesliTheme.textSecondary)
                .padding(.horizontal, MuesliTheme.spacing8)
                .frame(minHeight: 30)
        }
        .buttonStyle(.muesli(.quiet))
        .padding(.leading, -MuesliTheme.spacing8)
        .disabled(pendingShortcut != nil || appState.config.hasDefaultShortcuts)
    }

    private func startRecording(_ target: ShortcutTarget, slot: DictationSlot = .main, enableAfterCapture: Bool = false) {
        guard pendingShortcut == nil else { return }
        stopRecording()
        dictationSlot = slot
        clearShortcutMessage(for: target)
        let failure = recorder.start(
            target,
            dictationIsToggle: activation(of: slot) == .toggle,
            acquire: { controller.beginShortcutCapture() },
            release: { controller.endShortcutCapture() },
            commit: { commitShortcut($0, for: target, enableAfterCapture: enableAfterCapture) }
        )
        if let failure {
            setShortcutMessage(failure, for: target)
        }
    }

    /// The captured shortcut shows immediately as "Saving…" and blocks further captures and
    /// Reset until the verified setter finishes; errors stay beside the shortcut.
    private func commitShortcut(_ config: HotkeyConfig, for target: ShortcutTarget, enableAfterCapture: Bool = false) {
        if target == .dictation, dictationSlot != .main {
            let result = if case .additional(let id) = dictationSlot {
                controller.updateDictationShortcut(id, hotkey: config)
            } else {
                controller.addDictationShortcut(config)
            }
            setShortcutMessage(result.message, for: target)
            return
        }
        let commit = PendingShortcut(target: target, config: config)
        pendingShortcut = commit
        Task { @MainActor in
            defer { if pendingShortcut == commit { pendingShortcut = nil } }
            do {
                try await controller.applySetting(target.settingID, value: ShortcutAssignment.value(for: config))
                if enableAfterCapture, let shortcut = OptionalShortcut.all.first(where: { $0.target == target }) {
                    try await controller.applySetting(shortcut.toggleID, value: "on")
                }
                setShortcutMessage(ShortcutHotkeyPolicy.commonGlobalShortcutWarning(for: config), for: target)
            } catch {
                setShortcutMessage(error.localizedDescription, for: target)
            }
        }
    }

    private func activation(of slot: DictationSlot) -> HotkeyMonitor.CombinationActivation {
        guard case .additional(let id) = slot,
              let shortcut = appState.config.additionalDictationShortcuts.first(where: { $0.id == id }) else {
            return appState.config.dictationCombinationActivation
        }
        return shortcut.activation
    }

    private func displayedHotkey(for target: ShortcutTarget) -> HotkeyConfig {
        if let pendingShortcut, pendingShortcut.target == target { return pendingShortcut.config }
        return hotkey(for: target)
    }

    private func clearShortcutMessage(for target: ShortcutTarget) {
        setShortcutMessage(nil, for: target)
    }

    private func setShortcutMessage(_ message: String?, for target: ShortcutTarget) {
        switch target {
        case .dictation:
            dictationShortcutMessage = message
            if message == nil { computerUseShortcutMessage = nil; meetingRecordingShortcutMessage = nil; quilShortcutMessage = nil; feedbackCaptureShortcutMessage = nil }
        case .computerUse:
            computerUseShortcutMessage = message
            if message == nil { dictationShortcutMessage = nil; meetingRecordingShortcutMessage = nil; quilShortcutMessage = nil; feedbackCaptureShortcutMessage = nil }
        case .quil:
            quilShortcutMessage = message
            if message == nil { dictationShortcutMessage = nil; computerUseShortcutMessage = nil; meetingRecordingShortcutMessage = nil; feedbackCaptureShortcutMessage = nil }
        case .feedbackCapture:
            feedbackCaptureShortcutMessage = message
            if message == nil { dictationShortcutMessage = nil; computerUseShortcutMessage = nil; meetingRecordingShortcutMessage = nil; quilShortcutMessage = nil }
        case .meetingRecording:
            meetingRecordingShortcutMessage = message
            if message == nil { dictationShortcutMessage = nil; computerUseShortcutMessage = nil; quilShortcutMessage = nil; feedbackCaptureShortcutMessage = nil }
        }
    }

    private func stopRecording() {
        recorder.cancel()
    }
}

/// Keep an editable draft so intermediate values (including an empty field)
/// never change the saved shortcut timing.
struct ActivationDelayDraft {
    var text: String

    private(set) var resetRevision: Int

    init(value: Int, resetRevision: Int = 0) {
        text = String(value)
        self.resetRevision = resetRevision
    }

    mutating func commit(fallback: Int, resetRevision: Int = 0) -> Int {
        // A reset may remove this field before its onChange callback runs.
        // Never let a late blur/disappearance commit undo that reset.
        guard self.resetRevision == resetRevision else {
            self = Self(value: fallback, resetRevision: resetRevision)
            return fallback
        }
        let value = HotkeyTriggerTiming.clampedMilliseconds(
            Int(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? fallback
        )
        text = String(value)
        return value
    }
}

private struct ActivationDelayField: View {
    let value: Int
    let onCommit: (Int) -> Void
    @Binding var resetRevision: Int
    @State private var draft: ActivationDelayDraft
    @FocusState private var focused: Bool

    init(value: Int, resetRevision: Binding<Int>, onCommit: @escaping (Int) -> Void) {
        self.value = value
        self.onCommit = onCommit
        _resetRevision = resetRevision
        _draft = State(initialValue: ActivationDelayDraft(value: value, resetRevision: resetRevision.wrappedValue))
    }

    var body: some View {
        TextField("", text: $draft.text)
            .focused($focused)
            .accessibilityLabel("Activation delay in milliseconds")
            .onSubmit(commit)
            .onChange(of: focused) { _, focused in
                if !focused { commit() }
            }
            .onChange(of: value) { old, value in
                if !focused || draft.text == String(old) {
                    draft = ActivationDelayDraft(value: value, resetRevision: resetRevision)
                }
            }
            .onChange(of: resetRevision) { _, revision in
                draft = ActivationDelayDraft(value: value, resetRevision: revision)
            }
            .onDisappear { commit() }
    }

    private func commit() {
        let committed = draft.commit(fallback: value, resetRevision: resetRevision)
        if committed != value { onCommit(committed) }
    }
}
