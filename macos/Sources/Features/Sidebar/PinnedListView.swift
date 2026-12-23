import AppKit
import SwiftUI

extension PinColor {
    /// Adaptive system color for a pin's tint, so it reads in light and dark mode.
    var tint: Color {
        switch self {
        case .red: Color(nsColor: .systemRed)
        case .orange: Color(nsColor: .systemOrange)
        case .yellow: Color(nsColor: .systemYellow)
        case .green: Color(nsColor: .systemGreen)
        case .teal: Color(nsColor: .systemTeal)
        case .blue: Color(nsColor: .systemBlue)
        case .pink: Color(nsColor: .systemPink)
        case .gray: Color(nsColor: .systemGray)
        }
    }
}

/// One pinned command or folder: a soft tint of its color, a kind icon and the name.
/// Click runs it. Drag onto another row to move it before that row.
struct PinRow: View {
    let pin: Pin
    @ObservedObject var store: SidebarStore
    let model: SidebarModel
    let onEdit: () -> Void

    @State private var hovering = false
    @State private var insertionTargeted = false

    var body: some View {
        Button(action: activate) {
            HStack(spacing: 6) {
                Image(systemName: pin.kind == .command ? "terminal" : "folder")
                    .foregroundStyle(pin.color.tint)
                    .frame(width: 16)
                    .accessibilityHidden(true)
                Text(pin.name)
                    .lineLimit(1)
                    .truncationMode(.tail)
                Spacer(minLength: 0)
            }
            .padding(.horizontal, 6)
            .padding(.vertical, 4)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(
                RoundedRectangle(cornerRadius: 6)
                    .fill(pin.color.tint.opacity(hovering ? 0.24 : 0.12))
            )
            .overlay(alignment: .top) {
                // Insertion mark: where the dragged pin will land.
                if insertionTargeted {
                    Capsule().fill(Color.accentColor).frame(height: 2)
                }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(pin.value)
        .accessibilityLabel(pin.name)
        .accessibilityHint(pin.kind == .command ? "Runs the command" : "Opens the folder")
        .draggable(pin.id.uuidString)
        .dropDestination(for: String.self) { items, _ in
            guard let id = store.pinID(fromDrop: items), id != pin.id else { return false }
            store.move(id: id, before: pin.id)
            return true
        } isTargeted: { insertionTargeted = $0 }
        .contextMenu {
            Button("Edit…", action: onEdit)
            Menu("Color") {
                ForEach(PinColor.allCases, id: \.self) { color in
                    Button {
                        var recolored = pin
                        recolored.color = color
                        store.updatePin(recolored)
                    } label: {
                        Label(color.title, systemImage: color == pin.color ? "checkmark" : "circle.fill")
                    }
                }
            }
            if pin.kind == .folder {
                Button("Open in New Tab") { model.newTab(folder: pin.value) }
            }
            Divider()
            Button("Move Up") { store.move(id: pin.id, by: -1) }
                .disabled(store.pins.first?.id == pin.id)
            Button("Move Down") { store.move(id: pin.id, by: 1) }
                .disabled(store.pins.last?.id == pin.id)
            Divider()
            Button("Remove", role: .destructive) { store.remove(id: pin.id) }
        }
    }

    private func activate() {
        switch pin.kind {
        case .command: model.run(command: pin.value)
        case .folder: model.changeDirectory(to: pin.value)
        }
    }
}

/// Name, value and color form shown in a popover. Return saves, Esc cancels.
struct PinEditorView: View {
    let existing: Pin?
    let kind: PinKind
    let onSave: (Pin) -> Void
    let onClose: () -> Void

    @State private var name: String
    @State private var value: String
    @State private var color: PinColor
    @FocusState private var nameFocused: Bool

    init(existing: Pin?, kind: PinKind, defaultColor: PinColor,
         onSave: @escaping (Pin) -> Void, onClose: @escaping () -> Void) {
        self.existing = existing
        self.kind = kind
        self.onSave = onSave
        self.onClose = onClose
        _name = State(initialValue: existing?.name ?? "")
        _value = State(initialValue: existing?.value ?? "")
        _color = State(initialValue: existing?.color ?? defaultColor)
    }

    private var candidate: Pin {
        Pin(id: existing?.id ?? UUID(), kind: kind, name: name, value: value, color: color)
    }

    private var valueLabel: String { kind == .command ? "Command" : "Path" }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(existing == nil ? "New Command Pin" : "Edit Pin")
                .font(.headline)

            TextField("Name", text: $name)
                .textFieldStyle(.roundedBorder)
                .focused($nameFocused)
                .accessibilityLabel("Name")
                .onSubmit(save)

            TextField(valueLabel, text: $value)
                .textFieldStyle(.roundedBorder)
                .accessibilityLabel(valueLabel)
                .onSubmit(save)

            HStack(spacing: 8) {
                ForEach(PinColor.allCases, id: \.self) { option in
                    Button { color = option } label: {
                        Circle()
                            .fill(option.tint)
                            .frame(width: 16, height: 16)
                            .overlay(Circle().strokeBorder(Color.primary, lineWidth: color == option ? 2 : 0))
                    }
                    .buttonStyle(.plain)
                    .help(option.title)
                    .accessibilityLabel(option.title)
                    .accessibilityAddTraits(color == option ? [.isSelected] : [])
                }
            }

            HStack {
                Spacer()
                Button("Cancel", action: onClose)
                    .keyboardShortcut(.cancelAction)
                Button("Save", action: save)
                    .keyboardShortcut(.defaultAction)
                    .disabled(SidebarStore.validated(candidate) == nil)
            }
        }
        .padding(14)
        .frame(width: 300)
        // Typing must go to the form, not the terminal the popover opened over.
        .onAppear { DispatchQueue.main.async { nameFocused = true } }
    }

    private func save() {
        guard let pin = SidebarStore.validated(candidate) else { return }
        onSave(pin)
    }
}
