import SwiftUI
import SwiftData

/// Lista de chats al estilo Gemini: solo títulos, agrupados por fecha, con búsqueda.
/// Mantener pulsado un chat (o deslizar) permite renombrarlo, regenerar su título o eliminarlo.
struct HistoryView: View {
    @EnvironmentObject private var chat: ChatViewModel
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Conversation.updatedAt, order: .reverse) private var conversations: [Conversation]

    @State private var renaming: Conversation?
    @State private var newTitle = ""
    @State private var query = ""

    private enum Bucket: Int, CaseIterable {
        case today, yesterday, week, older

        var label: String {
            switch self {
            case .today: return "Hoy"
            case .yesterday: return "Ayer"
            case .week: return "Últimos 7 días"
            case .older: return "Anteriores"
            }
        }
    }

    private static func bucket(for date: Date) -> Bucket {
        let calendar = Calendar.current
        if calendar.isDateInToday(date) { return .today }
        if calendar.isDateInYesterday(date) { return .yesterday }
        let days = calendar.dateComponents(
            [.day],
            from: calendar.startOfDay(for: date),
            to: calendar.startOfDay(for: Date())
        ).day ?? 99
        return days < 7 ? .week : .older
    }

    private var filtered: [Conversation] {
        let text = query.trimmed
        guard !text.isEmpty else { return conversations }
        return conversations.filter { $0.title.localizedCaseInsensitiveContains(text) }
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidBackground(calm: true).ignoresSafeArea()
                list
            }
            .navigationTitle("Chats")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .searchable(text: $query, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "Buscar chats")
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button {
                        dismiss()
                    } label: {
                        Image(systemName: "xmark")
                    }
                    .accessibilityLabel("Cerrar")
                }
            }
            .alert(
                "Renombrar chat",
                isPresented: Binding(
                    get: { renaming != nil },
                    set: { if !$0 { renaming = nil } }
                )
            ) {
                TextField("Título", text: $newTitle)
                Button("Guardar") {
                    if let target = renaming { chat.rename(target, to: newTitle) }
                    renaming = nil
                }
                Button("Cancelar", role: .cancel) { renaming = nil }
            }
        }
    }

    // MARK: Lista

    private var list: some View {
        List {
            Section {
                Button {
                    chat.newConversation()
                    dismiss()
                } label: {
                    HStack(spacing: 16) {
                        Image(systemName: "square.and.pencil")
                            .font(.system(size: 20))
                            .frame(width: 28)
                        Text("Nuevo chat")
                            .font(.body)
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(.vertical, 6)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                .listRowBackground(Color.clear)
                .listRowSeparator(.hidden)
                .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
            }

            if conversations.isEmpty {
                Section {
                    Text("Aún no hay conversaciones. Tus chats se guardarán aquí automáticamente.")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            } else if filtered.isEmpty {
                Section {
                    Text("Sin resultados")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .listRowBackground(Color.clear)
                        .listRowSeparator(.hidden)
                }
            }

            ForEach(Bucket.allCases, id: \.self) { bucket in
                let items = filtered.filter { Self.bucket(for: $0.updatedAt) == bucket }
                if !items.isEmpty {
                    Section {
                        ForEach(items) { conversation in
                            row(conversation)
                        }
                    } header: {
                        Text(bucket.label)
                            .font(.subheadline)
                            .textCase(nil)
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ conversation: Conversation) -> some View {
        let isCurrent = conversation.id == chat.currentID
        return Button {
            chat.open(conversation)
            dismiss()
        } label: {
            Text(conversation.title)
                .font(.body)
                .lineLimit(1)
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.vertical, 6)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .listRowBackground(rowBackground(isCurrent))
        .listRowSeparator(.hidden)
        .listRowInsets(EdgeInsets(top: 4, leading: 16, bottom: 4, trailing: 16))
        .swipeActions(edge: .trailing, allowsFullSwipe: true) {
            Button(role: .destructive) {
                chat.delete(conversation)
            } label: {
                Label("Eliminar", systemImage: "trash")
            }
            Button {
                startRename(conversation)
            } label: {
                Label("Renombrar", systemImage: "pencil")
            }
            .tint(.indigo)
        }
        .contextMenu {
            Button {
                startRename(conversation)
            } label: {
                Label("Renombrar", systemImage: "pencil")
            }
            Button {
                chat.regenerateTitle(conversation, using: settings)
            } label: {
                Label("Generar título con IA", systemImage: "sparkles")
            }
            Button(role: .destructive) {
                chat.delete(conversation)
            } label: {
                Label("Eliminar", systemImage: "trash")
            }
        }
    }

    /// El chat abierto se resalta con una píldora suave, como en Gemini.
    @ViewBuilder
    private func rowBackground(_ isCurrent: Bool) -> some View {
        if isCurrent {
            RoundedRectangle(cornerRadius: 18, style: .continuous)
                .fill(Color.primary.opacity(0.10))
                .padding(.horizontal, 6)
        } else {
            Color.clear
        }
    }

    private func startRename(_ conversation: Conversation) {
        newTitle = conversation.title
        renaming = conversation
    }
}
