import SwiftUI
import SwiftData

/// Historial de conversaciones: abrir, renombrar y eliminar.
struct HistoryView: View {
    @EnvironmentObject private var chat: ChatViewModel
    @Environment(\.dismiss) private var dismiss
    @Query(sort: \Conversation.updatedAt, order: .reverse) private var conversations: [Conversation]

    @State private var renaming: Conversation?
    @State private var newTitle = ""

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidBackground(calm: true).ignoresSafeArea()
                if conversations.isEmpty {
                    emptyState
                } else {
                    list
                }
            }
            .navigationTitle("Historial")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button {
                        chat.newConversation()
                        dismiss()
                    } label: {
                        Label("Nuevo chat", systemImage: "square.and.pencil")
                    }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                        .fontWeight(.semibold)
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

    private var emptyState: some View {
        VStack(spacing: 10) {
            Image(systemName: "bubble.left.and.bubble.right")
                .font(.system(size: 34))
                .foregroundStyle(.secondary)
            Text("Aún no hay conversaciones")
                .font(.headline)
            Text("Tus chats se guardarán aquí automáticamente.")
                .font(.subheadline)
                .foregroundStyle(.secondary)
        }
    }

    private var list: some View {
        List {
            ForEach(conversations) { conversation in
                row(conversation)
                    .listRowBackground(Color.clear)
                    .listRowSeparator(.hidden)
                    .listRowInsets(EdgeInsets(top: 5, leading: 14, bottom: 5, trailing: 14))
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
                        Button(role: .destructive) {
                            chat.delete(conversation)
                        } label: {
                            Label("Eliminar", systemImage: "trash")
                        }
                    }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
    }

    private func row(_ conversation: Conversation) -> some View {
        Button {
            chat.open(conversation)
            dismiss()
        } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(conversation.title)
                        .font(.headline)
                        .lineLimit(1)
                    Spacer()
                    if conversation.id == chat.currentID {
                        Image(systemName: "circle.fill")
                            .font(.system(size: 7))
                            .foregroundStyle(.blue)
                    }
                }
                if !conversation.preview.isEmpty {
                    Text(conversation.preview)
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                }
                Text(conversation.updatedAt, format: .relative(presentation: .named))
                    .font(.caption2)
                    .foregroundStyle(.tertiary)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(14)
            .glass(in: RoundedRectangle(cornerRadius: 20, style: .continuous), material: .ultraThinMaterial)
        }
        .buttonStyle(.plain)
    }

    private func startRename(_ conversation: Conversation) {
        newTitle = conversation.title
        renaming = conversation
    }
}
