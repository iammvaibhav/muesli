import AppKit
import SwiftUI

/// Runs the last dictation through every model of the transcription server, one after the
/// other, and shows the texts next to each other. The dictation itself stays as it is.
@MainActor
@Observable
final class ServerModelComparison {
    struct Row: Identifiable, Equatable {
        enum Result: Equatable { case waiting, running, text(String, seconds: Double), failed(String) }
        let model: TranscriptionServerModel
        var result = Result.waiting
        var id: String { model.rawValue }
    }

    private(set) var rows: [Row]

    init(models: [TranscriptionServerModel]) { rows = models.map { Row(model: $0) } }

    /// No local model steps in here: a model that fails has to show it.
    func run(transcribe: (TranscriptionServerModel) async throws -> String) async {
        for index in rows.indices {
            guard !Task.isCancelled else { return }
            rows[index].result = .running
            let start = ContinuousClock.now
            do {
                let text = try await transcribe(rows[index].model)
                let time = start.duration(to: .now).components
                rows[index].result = .text(text, seconds: Double(time.seconds) + Double(time.attoseconds) / 1e18)
            } catch {
                guard !Task.isCancelled else { return }
                rows[index].result = .failed(error.localizedDescription)
            }
        }
    }
}

@MainActor
final class ServerModelComparisonWindow: NSObject, NSWindowDelegate {
    private var window: NSWindow?
    private var task: Task<Void, Never>?

    func show(audio: Data, server: TranscriptionServer) {
        task?.cancel()
        let comparison = ServerModelComparison(models: TranscriptionServerCatalog.shared.models)
        let window = self.window ?? NSWindow(contentRect: NSRect(x: 0, y: 0, width: 640, height: 560),
            styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        window.title = "Compare server models"
        window.isReleasedWhenClosed = false
        window.delegate = self
        window.contentView = NSHostingView(rootView: ServerModelComparisonView(comparison: comparison))
        if self.window == nil { window.center() }
        self.window = window
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
        task = Task {
            let client = TranscriptionServerClient()
            await comparison.run { try await client.transcribe(audio: audio, model: $0, server: server) }
        }
    }

    func windowWillClose(_ notification: Notification) {
        task?.cancel()
        window?.contentView = nil
    }
}

struct ServerModelComparisonView: View {
    let comparison: ServerModelComparison

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                Text("Your last dictation, transcribed by each model. The first model can take a few seconds longer while the server loads it.")
                    .font(MuesliTheme.font(.callout)).foregroundStyle(MuesliTheme.textSecondary)
                    .padding(.bottom, 12)
                ForEach(comparison.rows) { row in
                    VStack(alignment: .leading, spacing: 4) {
                        HStack {
                            Text(row.model.option.label).font(MuesliTheme.font(.headline)).foregroundStyle(MuesliTheme.textPrimary)
                            Spacer()
                            if case .text(_, let seconds) = row.result {
                                Text(String(format: "%.1f s", seconds)).font(MuesliTheme.font(size: 11)).foregroundStyle(MuesliTheme.textSecondary)
                            }
                        }
                        result(row.result)
                    }
                    .padding(.vertical, 10)
                    Divider().background(MuesliTheme.surfaceBorder)
                }
            }
            .padding(20)
        }
        .frame(minWidth: 420, minHeight: 320)
        .background(MuesliTheme.backgroundBase)
    }

    @ViewBuilder
    private func result(_ result: ServerModelComparison.Row.Result) -> some View {
        switch result {
        case .waiting: Text("Waiting").font(MuesliTheme.font(.callout)).foregroundStyle(MuesliTheme.textSecondary)
        case .running: ProgressView().controlSize(.small)
        case .text(let text, _):
            Text(text.isEmpty ? "No speech recognized." : text)
                .font(MuesliTheme.font(size: 15)).foregroundStyle(MuesliTheme.textPrimary).textSelection(.enabled)
        case .failed(let message): SettingsNote(message, tone: .error)
        }
    }
}
