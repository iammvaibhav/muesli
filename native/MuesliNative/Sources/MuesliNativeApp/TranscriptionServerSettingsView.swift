import SwiftUI

/// Address and key of the transcription server. They are saved together to Keychain.
struct TranscriptionServerSettingsView: View {
    let controller: MuesliController
    let controlWidth: CGFloat

    @State private var url = ""
    @State private var apiKey = ""
    @State private var saved: TranscriptionServer?
    @State private var error: String?

    private var draft: TranscriptionServer { .init(url: url, apiKey: apiKey) }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            SettingsRow(label: "Server address", controlWidth: controlWidth) {
                SettingsModelTextField(text: url, placeholder: "https://transcribe.example.com", onBeginEditing: nil) { url = $0 }
            }
            Divider().background(MuesliTheme.surfaceBorder)
            SettingsRow(label: "API key", controlWidth: controlWidth) {
                PastableSecureField(text: apiKey, placeholder: "Key") { apiKey = $0 }
                    .frame(height: 22)
            }
            Divider().background(MuesliTheme.surfaceBorder)
            SettingsRow(label: "Server models",
                        description: "Your speech is sent to this server when you choose one of its models. If it cannot be reached, an installed model is used.",
                        controlWidth: nil) {
                Button("Save") {
                    error = controller.saveTranscriptionServer(draft)
                    if error == nil { saved = draft }
                }
                .disabled(!draft.isUsable || draft == saved)
            }
            if let error {
                SettingsNote(error, tone: .error)
            } else if saved?.isUsable == true, draft == saved {
                SettingsNote("The models of this server appear in the model menus with “(server)”.")
            }
        }
        .onAppear {
            saved = TranscriptionServerStore.shared.server
            url = saved?.url ?? ""
            apiKey = saved?.apiKey ?? ""
        }
    }
}
