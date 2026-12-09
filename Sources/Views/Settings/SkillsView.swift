import SwiftUI
import UniformTypeIdentifiers

/// Pantalla para ver, activar, crear, editar e importar Skills compatibles con Claude (`SKILL.md`).
struct SkillsView: View {
    @ObservedObject private var store = SkillStore.shared
    @EnvironmentObject private var settings: SettingsStore
    @Environment(\.dismiss) private var dismiss

    @State private var editingSkill: Skill?
    @State private var showNewSheet = false
    @State private var showImporter = false
    @State private var importNotice: String?

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidBackground(calm: true).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 14) {
                        GlassCard(title: "Cómo funcionan los Skills", icon: "wand.and.stars") {
                            Text("Son archivos `SKILL.md` compatibles con Claude y Antigravity. Lauv carga sus instrucciones solo cuando las necesita, y también puede aprender y guardar skills nuevos cuando se lo pidas.")
                                .font(.caption)
                                .foregroundStyle(.secondary)

                            HStack(spacing: 10) {
                                Button {
                                    showNewSheet = true
                                } label: {
                                    Label("Crear skill", systemImage: "plus")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .glass(in: Capsule(), material: .regularMaterial, tint: settings.provider == .groq ? nil : settings.provider.accentColor)
                                }
                                .buttonStyle(.plain)

                                Button {
                                    showImporter = true
                                } label: {
                                    Label("Importar .md", systemImage: "square.and.arrow.down")
                                        .font(.subheadline.weight(.semibold))
                                        .frame(maxWidth: .infinity)
                                        .padding(.vertical, 10)
                                        .glass(in: Capsule(), material: .regularMaterial)
                                }
                                .buttonStyle(.plain)
                            }
                        }

                        if store.skills.isEmpty {
                            GlassCard(title: "Sin skills instalados", icon: "tray") {
                                Text("Importa cualquier `SKILL.md` de Claude o pídele a Lauv en el chat: «guarda este flujo como un skill».")
                                    .font(.caption)
                                    .foregroundStyle(.secondary)
                            }
                        } else {
                            ForEach($store.skills) { $skill in
                                skillCard(skill: $skill)
                            }
                        }
                    }
                    .padding(.horizontal, 16)
                    .padding(.vertical, 12)
                }
            }
            .navigationTitle("Skills")
            .navigationBarTitleDisplayMode(.inline)
            .toolbarBackground(.hidden, for: .navigationBar)
            .toolbar {
                ToolbarItem(placement: .confirmationAction) {
                    Button("Listo") { dismiss() }
                        .fontWeight(.semibold)
                }
            }
            .sheet(item: $editingSkill) { skill in
                SkillEditorSheet(skill: skill) { updated in
                    _ = store.upsert(
                        name: updated.name,
                        description: updated.description,
                        instructions: updated.instructions
                    )
                }
            }
            .sheet(isPresented: $showNewSheet) {
                SkillEditorSheet(skill: nil) { created in
                    _ = store.upsert(
                        name: created.name,
                        description: created.description,
                        instructions: created.instructions
                    )
                }
            }
            .fileImporter(
                isPresented: $showImporter,
                allowedContentTypes: [.plainText, .text, .zip].compactMap { $0 } + ([UTType(filenameExtension: "md")].compactMap { $0 }),
                allowsMultipleSelection: true
            ) { result in
                handleImport(result)
            }
            .alert(
                "Skills",
                isPresented: Binding(
                    get: { importNotice != nil },
                    set: { if !$0 { importNotice = nil } }
                )
            ) {
                Button("Aceptar", role: .cancel) {}
            } message: {
                Text(importNotice ?? "")
            }
        }
    }

    private func skillCard(skill: Binding<Skill>) -> some View {
        GlassCard(title: skill.wrappedValue.name, icon: "doc.text.fill") {
            Toggle(isOn: skill.isEnabled) {
                Text(skill.wrappedValue.description)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
            HStack(spacing: 14) {
                Button {
                    editingSkill = skill.wrappedValue
                } label: {
                    Label("Editar", systemImage: "pencil")
                        .font(.caption.weight(.semibold))
                }
                Spacer()
                Button(role: .destructive) {
                    store.delete(id: skill.wrappedValue.id)
                } label: {
                    Label("Eliminar", systemImage: "trash")
                        .font(.caption.weight(.semibold))
                }
            }
            .padding(.top, 2)
        }
    }

    private func handleImport(_ result: Result<[URL], Error>) {
        switch result {
        case .failure(let error):
            importNotice = error.localizedDescription
        case .success(let urls):
            var imported = 0
            for url in urls {
                let accessing = url.startAccessingSecurityScopedResource()
                defer { if accessing { url.stopAccessingSecurityScopedResource() } }
                guard let data = try? Data(contentsOf: url) else { continue }

                if url.pathExtension.lowercased() == "zip" {
                    if let entries = try? ZipReader.extract(from: data) {
                        for entry in entries where entry.path.lowercased().hasSuffix(".md") {
                            if let text = String(data: entry.data, encoding: .utf8) {
                                let name = ((entry.path as NSString).lastPathComponent as NSString).deletingPathExtension
                                _ = store.importMarkdown(text, fileName: name == "SKILL" ? nil : name)
                                imported += 1
                            }
                        }
                    }
                } else if let text = String(data: data, encoding: .utf8) {
                    let base = (url.lastPathComponent as NSString).deletingPathExtension
                    _ = store.importMarkdown(text, fileName: base == "SKILL" ? nil : base)
                    imported += 1
                }
            }
            importNotice = imported > 0
                ? "Se importaron \(imported) skill\(imported == 1 ? "" : "s")."
                : "No se encontraron archivos SKILL.md válidos."
        }
    }
}

private struct SkillEditorSheet: View {
    let skill: Skill?
    let onSave: (Skill) -> Void

    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var description: String
    @State private var instructions: String

    init(skill: Skill?, onSave: @escaping (Skill) -> Void) {
        self.skill = skill
        self.onSave = onSave
        _name = State(initialValue: skill?.name ?? "")
        _description = State(initialValue: skill?.description ?? "")
        _instructions = State(initialValue: skill?.instructions ?? "")
    }

    var body: some View {
        NavigationStack {
            ZStack {
                LiquidBackground(calm: true).ignoresSafeArea()
                ScrollView {
                    VStack(spacing: 14) {
                        GlassCard(title: "Nombre del skill", icon: "tag") {
                            TextField("ej. corrector-codigo", text: $name)
                                .textInputAutocapitalization(.never)
                                .autocorrectionDisabled()
                                .glassField()
                        }
                        GlassCard(title: "Cuándo usarlo (descripción)", icon: "text.alignleft") {
                            TextField("ej. Revisa código Swift buscando bugs", text: $description)
                                .glassField()
                        }
                        GlassCard(title: "Instrucciones (Markdown)", icon: "doc.plaintext") {
                            TextEditor(text: $instructions)
                                .scrollContentBackground(.hidden)
                                .frame(minHeight: 220)
                                .glassField()
                        }
                    }
                    .padding(16)
                }
            }
            .navigationTitle(skill == nil ? "Nuevo skill" : "Editar skill")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancelar") { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Guardar") {
                        let out = Skill(
                            name: Skill.sanitizeName(name.isEmpty ? "skill" : name),
                            description: description.trimmed.isEmpty ? "Instrucciones personalizadas" : description.trimmed,
                            instructions: instructions.trimmed
                        )
                        onSave(out)
                        dismiss()
                    }
                    .disabled(instructions.trimmed.isEmpty)
                    .fontWeight(.semibold)
                }
            }
        }
    }
}
