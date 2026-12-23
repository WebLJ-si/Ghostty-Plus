import AppKit
import SwiftUI
import UniformTypeIdentifiers

/// "Shortcuts" panel: saved command templates. Click one to run it, or fill its inputs first.
struct SidebarShortcutsView: View {
    @ObservedObject var model: SidebarModel
    @ObservedObject private var store = ShortcutStore.shared
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var expandedID: Shortcut.ID?
    @State private var showingNew = false
    @State private var editing: Shortcut?
    @State private var pendingDelete: Shortcut?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("Shortcuts")
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(.secondary)
                Spacer()
                Button { showingNew = true } label: { Image(systemName: "plus") }
                    .buttonStyle(.borderless)
                    .help("New Shortcut")
                    .accessibilityLabel("New Shortcut")
                    .popover(isPresented: $showingNew) {
                        ShortcutEditorView(existing: nil) { name, template in
                            store.add(name: name, template: template)
                            showingNew = false
                            model.focusTerminal()
                        } onClose: {
                            showingNew = false
                            model.focusTerminal()
                        }
                    }
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
            .popover(item: $editing) { shortcut in
                ShortcutEditorView(existing: shortcut) { name, template in
                    var updated = shortcut
                    updated.name = name
                    updated.template = template
                    store.update(updated)
                    editing = nil
                    model.focusTerminal()
                } onClose: {
                    editing = nil
                    model.focusTerminal()
                }
            }

            if store.shortcuts.isEmpty {
                Text("No shortcuts. Click + to add one.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 12)
                    .padding(.vertical, 4)
                Spacer(minLength: 0)
            } else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 2) {
                        ForEach(Array(store.shortcuts.enumerated()), id: \.element.id) { index, shortcut in
                            ShortcutRow(
                                shortcut: shortcut,
                                isFirst: index == 0,
                                isLast: index == store.shortcuts.count - 1,
                                expandedID: $expandedID,
                                reduceMotion: reduceMotion,
                                model: model,
                                onEdit: { editing = shortcut },
                                onDelete: { pendingDelete = shortcut }
                            )
                        }
                    }
                    .padding(.horizontal, 6)
                    .padding(.bottom, 8)
                }
            }
        }
        .alert("Delete Shortcut?", isPresented: Binding(
            get: { pendingDelete != nil },
            set: { if !$0 { pendingDelete = nil } }
        ), presenting: pendingDelete) { shortcut in
            Button("Delete", role: .destructive) { store.remove(id: shortcut.id) }
            Button("Cancel", role: .cancel) {}
        } message: { shortcut in
            Text("\"\(shortcut.name)\" will be removed. This cannot be undone.")
        }
    }
}

/// One shortcut row. Rows with inputs expand an inline form beneath themselves.
private struct ShortcutRow: View {
    let shortcut: Shortcut
    let isFirst: Bool
    let isLast: Bool
    @Binding var expandedID: Shortcut.ID?
    let reduceMotion: Bool
    let model: SidebarModel
    let onEdit: () -> Void
    let onDelete: () -> Void

    @State private var hovering = false
    /// Why the template was refused the last time it was clicked, shown under the row.
    @State private var refusal: String?

    private var expanded: Bool { expandedID == shortcut.id }
    private var hasInputs: Bool { !ShortcutTemplate.inputs(in: shortcut.template).isEmpty }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            Button(action: activate) {
                HStack(spacing: 6) {
                    Image(systemName: "bolt")
                        .foregroundStyle(.secondary)
                        .frame(width: 16)
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 1) {
                        Text(shortcut.name)
                            .lineLimit(1)
                            .truncationMode(.tail)
                        Text(shortcut.template)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.tail)
                    }
                    Spacer(minLength: 0)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(SidebarRowStyle(selected: expanded, hovering: hovering))
            }
            .buttonStyle(.plain)
            .onHover { hovering = $0 }
            .help(shortcut.template)
            .accessibilityLabel(shortcut.name)
            .accessibilityValue(shortcut.template)
            .accessibilityHint(hasInputs ? "Opens the input form" : "Runs the command in the focused terminal")
            .contextMenu {
                Button("Edit", action: onEdit)
                Button("Duplicate") { ShortcutStore.shared.duplicate(id: shortcut.id) }
                Button("Move Up") { ShortcutStore.shared.move(id: shortcut.id, by: -1) }
                    .disabled(isFirst)
                Button("Move Down") { ShortcutStore.shared.move(id: shortcut.id, by: 1) }
                    .disabled(isLast)
                Divider()
                Button("Delete", role: .destructive, action: onDelete)
            }

            if let refusal {
                Text(refusal)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .padding(.horizontal, 8)
                    .padding(.top, 2)
            }

            if expanded {
                ShortcutForm(shortcut: shortcut, model: model) {
                    setExpanded(nil)
                    model.focusTerminal()
                }
                .transition(reduceMotion ? .opacity : .opacity.combined(with: .move(edge: .top)))
            }
        }
    }

    private func activate() {
        // A template can be refused after it was saved (for example by a newer rule). Say why, do not fail silently.
        if let reason = ShortcutTemplate.unsafeReason(in: shortcut.template) {
            refusal = reason
            return
        }
        refusal = nil
        if hasInputs {
            setExpanded(expanded ? nil : shortcut.id)
        } else if let command = ShortcutTemplate.command(shortcut.template, values: [:]) {
            model.run(command: command)
        }
    }

    private func setExpanded(_ id: Shortcut.ID?) {
        withAnimation(reduceMotion ? nil : SidebarMotion.panel) {
            expandedID = id
        }
    }
}

/// Inline form under a row: one field per input, a live preview of the final command, Run and Cancel.
private struct ShortcutForm: View {
    let shortcut: Shortcut
    let model: SidebarModel
    let onClose: () -> Void

    @State private var values: [String: String]
    @FocusState private var focusedInput: String?

    init(shortcut: Shortcut, model: SidebarModel, onClose: @escaping () -> Void) {
        self.shortcut = shortcut
        self.model = model
        self.onClose = onClose
        _values = State(initialValue: ShortcutStore.shared.initialValues(for: shortcut))
    }

    private var inputs: [ShortcutInput] { ShortcutTemplate.inputs(in: shortcut.template) }
    private var command: String? { ShortcutTemplate.command(shortcut.template, values: values) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(inputs) { input in
                inputField(input)
            }

            VStack(alignment: .leading, spacing: 2) {
                Text("Preview")
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                Text(ShortcutTemplate.render(shortcut.template, values: values))
                    .font(.caption.monospaced())
                    .textSelection(.enabled)
                    .lineLimit(3)
                    .truncationMode(.middle)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .accessibilityLabel("Command preview")
            }

            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("Run", action: run)
                    .keyboardShortcut(.defaultAction)
                    .disabled(command == nil)
            }
        }
        .padding(10)
        .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.04)))
        .padding(.horizontal, 6)
        .padding(.bottom, 4)
        // The first input takes the keyboard so the user can type at once.
        .onAppear {
            if let first = inputs.first?.name {
                DispatchQueue.main.async { focusedInput = first }
            }
        }
    }

    @ViewBuilder
    private func inputField(_ input: ShortcutInput) -> some View {
        VStack(alignment: .leading, spacing: 3) {
            Text(input.name)
                .font(.caption)
                .foregroundStyle(.secondary)
            switch input.kind {
            case .text:
                TextField(input.name, text: binding(input.name))
                    .textFieldStyle(.roundedBorder)
                    .focused($focusedInput, equals: input.name)
                    .accessibilityLabel(input.name)
            case .file, .folder:
                HStack(spacing: 4) {
                    TextField(input.kind == .file ? "Path to a file" : "Path to a folder",
                              text: binding(input.name))
                        .textFieldStyle(.roundedBorder)
                        .focused($focusedInput, equals: input.name)
                        .accessibilityLabel(input.name)
                        .onDrop(of: [UTType.fileURL], isTargeted: nil) { providers, _ in
                            accept(providers, kind: input.kind, into: input.name)
                        }
                    Button("Choose…") { choose(kind: input.kind, into: input.name) }
                        .accessibilityLabel("Choose \(input.name)")
                }
            }
        }
    }

    private func binding(_ name: String) -> Binding<String> {
        Binding(get: { values[name] ?? "" }, set: { values[name] = $0 })
    }

    private func choose(kind: ShortcutInputKind, into name: String) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = kind == .file
        panel.canChooseDirectories = kind == .folder
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        values[name] = url.path
    }

    /// Accepts a Finder item of the right kind (a file for file inputs, a folder for folder inputs).
    private func accept(_ providers: [NSItemProvider], kind: ShortcutInputKind, into name: String) -> Bool {
        guard let provider = providers.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }) else {
            return false
        }
        _ = provider.loadObject(ofClass: URL.self) { url, _ in
            guard let url, url.isFileURL, isDirectory(url) == (kind == .folder) else { return }
            DispatchQueue.main.async {
                values[name] = url.path
            }
        }
        return true
    }

    private func run() {
        guard let command else { return }
        ShortcutStore.shared.remember(values, for: shortcut.id)
        model.run(command: command)
        onClose()
    }

    private func isDirectory(_ url: URL) -> Bool {
        (try? url.resourceValues(forKeys: [.isDirectoryKey]))?.isDirectory ?? false
    }
}

/// Name, command, placeholder buttons and the detected inputs, shown in a popover.
/// Return saves, Esc cancels.
private struct ShortcutEditorView: View {
    let existing: Shortcut?
    let onSave: (String, String) -> Void
    let onClose: () -> Void

    @State private var name: String
    @State private var template: String
    @FocusState private var nameFocused: Bool

    init(existing: Shortcut?, onSave: @escaping (String, String) -> Void, onClose: @escaping () -> Void) {
        self.existing = existing
        self.onSave = onSave
        self.onClose = onClose
        _name = State(initialValue: existing?.name ?? "")
        _template = State(initialValue: existing?.template ?? "")
    }

    private var isValid: Bool {
        ShortcutStore.isValidTemplate(template) && ShortcutTemplate.unsafeReason(in: template) == nil
    }
    private var inputs: [ShortcutInput] { ShortcutTemplate.inputs(in: template) }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(existing == nil ? "New Shortcut" : "Edit Shortcut")
                .font(.headline)

            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .accessibilityLabel("Name")
                .onSubmit(save)

            TextField("Command", text: $template, axis: .vertical)
                .lineLimit(1...3)
                .font(.system(.body, design: .monospaced))
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel("Command")
                .onSubmit(save)

            HStack(spacing: 6) {
                insertButton("Text", "{{input}}")
                insertButton("File", "{{input:file}}")
                insertButton("Folder", "{{input:folder}}")
                insertButton("Default", "{{input=value}}")
            }

            Text("{{name}} is a text input, {{name:file}} a file, {{name:folder}} a folder, and {{name=value}} a text input with a default. The same name is one input. Values are quoted for you, so do not write a placeholder inside quotes. Anything else stays literal.")
                .font(.caption)
                .foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)

            if !inputs.isEmpty {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Inputs")
                        .font(.caption.weight(.semibold))
                    ForEach(inputs) { input in
                        Text(input.summary)
                            .font(.caption)
                            .foregroundStyle(.secondary)
                    }
                }
            }

            if let problem = ShortcutTemplate.unsafeReason(in: template) {
                Text(problem)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
            } else if !template.isEmpty && !ShortcutStore.isValidTemplate(template) {
                Text("Use a single line without control characters.")
                    .font(.caption)
                    .foregroundStyle(.red)
            }

            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(!isValid)
            }
        }
        .padding(14)
        .frame(width: 280)
        .onAppear { DispatchQueue.main.async { nameFocused = true } }
    }

    private func save() {
        guard isValid else { return }
        onSave(name.trimmingCharacters(in: .whitespacesAndNewlines), template)
    }

    private func insertButton(_ title: String, _ placeholder: String) -> some View {
        Button(title) {
            if !template.isEmpty && !template.hasSuffix(" ") { template += " " }
            template += placeholder
        }
        .controlSize(.small)
        .help("Insert \(placeholder)")
        .accessibilityLabel("Insert \(title) input")
    }
}
