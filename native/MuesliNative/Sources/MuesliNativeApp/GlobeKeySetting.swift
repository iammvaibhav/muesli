import AppKit

/// macOS runs its own action for the Fn/Globe key. Muesli observes keys without
/// swallowing them, so an Fn shortcut needs that action switched off.
enum GlobeKeySetting {
    /// False only for "Do Nothing". An unset value means the macOS default action.
    static func hasSystemAction() -> Bool {
        let domain = "com.apple.HIToolbox" as CFString
        CFPreferencesAppSynchronize(domain)
        return CFPreferencesCopyAppValue("AppleFnUsageType" as CFString, domain) as? Int != 0
    }

    static func openSystemSettings() {
        guard let url = URL(string: "x-apple.systempreferences:com.apple.Keyboard-Settings.extension") else { return }
        NSWorkspace.shared.open(url)
    }
}
