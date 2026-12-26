import SwiftUI
import AIElementsSwift

/// Searchable list of the models of the user's own AI service.
struct CustomLLMModelList: View {
    let appState: AppState
    let controller: MuesliController
    let selectedID: String
    let onSelect: (String) -> Void

    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            TextField("Search models", text: $query)
                .textFieldStyle(.roundedBorder)
                .font(MuesliTheme.font(.callout))
                .padding(.horizontal, 12).padding(.bottom, 8)
            switch appState.customLLMCatalogState {
            case .failed(let message):
                SettingsNote(message, tone: .error).padding(.horizontal, 12)
                Button("Try again") { controller.loadCustomLLMModels(force: true) }
                    .buttonStyle(.borderless).font(MuesliTheme.font(.caption)).padding(12)
            case .idle, .loading:
                ProgressView().controlSize(.small).frame(maxWidth: .infinity).padding(20)
            case .loaded:
                let models = query.isEmpty
                    ? appState.customLLMModels.filter { $0.id == selectedID } + appState.customLLMModels.filter { $0.id != selectedID }
                    : appState.customLLMModels.filter { $0.matches(query) }
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 0) {
                        ForEach(models) { row($0) }
                        if models.isEmpty {
                            Text("No model matches.").font(MuesliTheme.font(.callout)).foregroundStyle(MuesliTheme.textSecondary).padding(12)
                        }
                    }
                }.frame(height: 260)
            }
        }
        .task { controller.loadCustomLLMModels() }
    }

    private func row(_ model: CustomLLMModel) -> some View {
        Button { onSelect(model.id) } label: {
            HStack(alignment: .firstTextBaseline) {
                VStack(alignment: .leading, spacing: 1) {
                    Text(model.name).font(MuesliTheme.font(.callout)).lineLimit(1)
                    Text(model.id).font(MuesliTheme.font(size: 11)).foregroundStyle(MuesliTheme.textSecondary).lineLimit(1).truncationMode(.middle)
                    if let note = model.note {
                        Text(note).font(MuesliTheme.font(size: 11)).foregroundStyle(MuesliTheme.warningText)
                    }
                }
                Spacer(minLength: 8)
                if model.id == selectedID { AIIcon(.check, size: 12).accessibilityHidden(true) }
            }
            .padding(.horizontal, 12).padding(.vertical, 5)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(model.id == selectedID ? .isSelected : [])
    }
}
