import AppKit
import SwiftUI
import UniformTypeIdentifiers

extension PinColor {
    /// Adaptive color for a pin's tint. Dark mode uses the system colors; light mode uses
    /// darker variants where the system color is too pale to read on white (3:1 or better).
    var tint: Color { Color(nsColor: nsTint) }

    var nsTint: NSColor {
        func adaptive(_ dark: NSColor, _ light: NSColor) -> NSColor {
            NSColor(name: nil) { appearance in
                appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            }
        }
        switch self {
        case .red: return .systemRed
        case .orange: return adaptive(.systemOrange, NSColor(red: 0.80, green: 0.38, blue: 0, alpha: 1))
        case .yellow: return adaptive(.systemYellow, NSColor(red: 0.62, green: 0.44, blue: 0, alpha: 1))
        case .green: return adaptive(.systemGreen, NSColor(red: 0.14, green: 0.50, blue: 0.22, alpha: 1))
        case .teal: return adaptive(.systemTeal, NSColor(red: 0.10, green: 0.48, blue: 0.56, alpha: 1))
        case .blue: return .systemBlue
        case .pink: return .systemPink
        case .gray: return adaptive(.systemGray, NSColor(red: 0.42, green: 0.42, blue: 0.45, alpha: 1))
        }
    }

    /// A solid, non-template swatch for menus, which would otherwise draw the symbol in the text color.
    var swatch: NSImage {
        NSImage(size: NSSize(width: 12, height: 12), flipped: false) { rect in
            self.nsTint.setFill()
            NSBezierPath(ovalIn: rect).fill()
            return true
        }
    }
}

extension SidebarStore {
    /// Moves a pin dragged within the list before `target`, or to the end when `target` is nil.
    /// Providers load off the main thread, so the move runs on the next main-queue turn.
    func acceptPinDrop(_ providers: [NSItemProvider], before target: Pin? = nil) -> Bool {
        guard let provider = providers.first(where: { $0.canLoadObject(ofClass: String.self) }) else { return false }
        _ = provider.loadObject(ofClass: String.self) { text, _ in
            DispatchQueue.main.async {
                guard let text, let id = self.pinID(fromDrop: [text]) else { return }
                if let target {
                    self.move(id: id, before: target.id)
                } else {
                    self.move(id: id, to: self.pins.count)
                }
            }
        }
        return true
    }

    /// Pins the Finder folders among `providers`. Files are ignored. Returns true if any were offered.
    func acceptFolderDrop(_ providers: [NSItemProvider]) -> Bool {
        let folders = providers.filter { $0.hasItemConformingToTypeIdentifier(UTType.fileURL.identifier) }
        for provider in folders {
            _ = provider.loadObject(ofClass: URL.self) { url, _ in
                guard let url else { return }
                DispatchQueue.main.async { _ = self.pinDroppedFolders([url]) }
            }
        }
        return !folders.isEmpty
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
    @State private var editing = false

    var body: some View {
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
        // A plain HStack, not a Button: a Button swallows the mouse-down, so .draggable never starts.
        .onTapGesture(perform: activate)
        .onHover { hovering = $0 }
        .help(pin.value)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(pin.name)
        .accessibilityHint(pin.kind == .command ? "Runs the command" : "Opens the folder")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, activate)
        .draggable(pin.id.uuidString)
        // A dragged pin moves before this row. A Finder folder dropped on the row pins it.
        .onDrop(of: [UTType.fileURL, UTType.plainText], isTargeted: $insertionTargeted) { providers in
            store.acceptFolderDrop(providers) || store.acceptPinDrop(providers, before: pin)
        }
        .contextMenu {
            Button("Edit…") { editing = true }
            Menu("Color") {
                ForEach(PinColor.allCases, id: \.self) { color in
                    Button {
                        var recolored = pin
                        recolored.color = color
                        store.updatePin(recolored)
                    } label: {
                        Label { Text(color.title) } icon: { Image(nsImage: color.swatch).renderingMode(.original) }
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
        .popover(isPresented: $editing) {
            PinEditorView(existing: pin, kind: pin.kind, defaultColor: pin.color) { updated in
                store.updatePin(updated)
                editing = false
                model.focusTerminal()
            } onClose: {
                editing = false
                model.focusTerminal()
            }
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
