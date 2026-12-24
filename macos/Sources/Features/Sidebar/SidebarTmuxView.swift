import AppKit
import SwiftUI

/// "Tmux" panel: every tmux session, with attach, create and kill.
/// tmux calls block, so every read and kill runs on a utility task (see `refresh` and `kill`).
struct SidebarTmuxView: View {
    @ObservedObject var model: SidebarModel
    @ObservedObject private var store = SidebarStore.shared

    /// nil until the first read finishes.
    @State private var listing: TmuxListing?
    /// True while a read is in flight, so reads never overlap.
    @State private var reading = false
    /// Only the key window polls. Every tab has its own sidebar, and the others stay still.
    @State private var windowIsKey = true

    @State private var creating = false
    @State private var newName = ""
    @FocusState private var nameFocused: Bool
    @State private var pendingKill: TmuxSession?
    @State private var message: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActive

    private static let notInstalled = "tmux is not installed."
    private static let badName = "Use letters, numbers, spaces, - and _ in the name."

    var body: some View {
        VStack(spacing: 0) {
            SidebarPanelHeader("Tmux") {
                HStack(spacing: 8) {
                    Button(action: startCreating) { Image(systemName: "plus") }
                        .buttonStyle(.borderless)
                        .help("New Session")
                        .accessibilityLabel("New tmux session")
                    Button { refresh() } label: { Image(systemName: "arrow.clockwise") }
                        .buttonStyle(.borderless)
                        .help("Refresh tmux sessions")
                        .accessibilityLabel("Refresh tmux sessions")
                }
            }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    content
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: controlActive) { active in
            windowIsKey = active == .key
            if windowIsKey { refresh() }
        }
        // Reads on appear, then every 2 seconds while the window is key. Picking another panel
        // removes this view, which cancels the loop, so a hidden panel does no work.
        .task {
            while !Task.isCancelled {
                if windowIsKey { refresh() }
                try? await Task.sleep(for: .seconds(2))
            }
        }
        .alert("Kill Session?", isPresented: presence($pendingKill), presenting: pendingKill) { session in
            Button("Kill Session", role: .destructive) { kill(session) }
            Button("Cancel", role: .cancel) {}
        } message: { session in
            Text(killMessage(session))
        }
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if creating {
            newSessionForm
        }
        if let message {
            Text(message)
                .font(.caption)
                .foregroundStyle(.red)
                .fixedSize(horizontal: false, vertical: true)
                .textSelection(.enabled)
        }
        if let listing {
            if !listing.installed {
                emptyState(
                    symbol: "rectangle.split.3x1",
                    title: "tmux is not installed",
                    detail: "Install tmux to see and manage its sessions here."
                )
            } else if listing.sessions.isEmpty {
                emptyState(
                    symbol: "rectangle.split.3x1",
                    title: "No sessions",
                    detail: "Press + to start one."
                )
            } else {
                let sessions = SidebarReorder.ordered(listing.sessions, by: store.tmuxOrder)
                VStack(alignment: .leading, spacing: 2) {
                    ForEach(sessions) { session in
                        row(session)
                            .modifier(SidebarReorderRow(type: .sidebarSession, key: session.name) {
                                move($0, before: session.name, in: sessions)
                            })
                    }
                    SidebarReorderEnd(type: .sidebarSession) { move($0, before: nil, in: sessions) }
                }
                .animation(reduceMotion ? nil : SidebarMotion.select, value: sessions)
            }
        } else {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
        }
    }

    private func row(_ session: TmuxSession) -> some View {
        SessionRow(session: session) { attach(session) }
            .contextMenu {
                Button("Open in New Tab") { attach(session) }
                Button("Copy Attach Command") { copyAttach(session) }
                Divider()
                Button("Kill Session…", role: .destructive) { pendingKill = session }
            }
    }

    private var newSessionForm: some View {
        VStack(alignment: .leading, spacing: 6) {
            TextField("Session name", text: $newName)
                .textFieldStyle(.roundedBorder)
                .font(.caption)
                .focused($nameFocused)
                .onSubmit(create)
                .onExitCommand(perform: cancelCreate)
                .accessibilityLabel("New session name")
                .onAppear { DispatchQueue.main.async { nameFocused = true } }
            HStack(spacing: 6) {
                Button("Create", action: create)
                Button("In Folder…", action: pickFolder)
                    .help("Pick the folder in the Folders panel")
                Button("Cancel", action: cancelCreate)
                    .keyboardShortcut(.cancelAction)
            }
            .controlSize(.small)
        }
        .padding(.horizontal, 6)
        .transition(.opacity)
    }

    private func emptyState(symbol: String, title: String, detail: String) -> some View {
        VStack(spacing: 6) {
            Image(systemName: symbol)
                .font(.title2)
                .foregroundStyle(.tertiary)
                .accessibilityHidden(true)
            Text(title)
                .font(.callout.weight(.semibold))
            Text(detail)
                .font(.caption)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
        }
        .frame(maxWidth: .infinity)
        .padding(.top, 24)
        .padding(.horizontal, 8)
        .accessibilityElement(children: .combine)
    }

    // MARK: - Actions

    private func startCreating() {
        message = nil
        withAnimation(reduceMotion ? nil : SidebarMotion.fade) { creating = true }
    }

    /// Starts the session in a new tab, which attaches to it. Return with an empty name leaves tmux to name it.
    private func create() {
        message = nil
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard Tmux.executable != nil else {
            message = Self.notInstalled
            return
        }
        guard name.isEmpty || Tmux.isValidNewName(name) else {
            message = Self.badName
            return
        }
        guard model.newTmuxSession(name: name) else {
            message = "Could not open a tab for the new session."
            return
        }
        newName = ""
        withAnimation(reduceMotion ? nil : SidebarMotion.fade) { creating = false }
        // The session appears a moment after its shell starts, so read again shortly after.
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(800))
            refresh()
        }
    }

    /// Moves to the Folders panel; clicking a folder there starts the session in it.
    private func pickFolder() {
        let name = newName.trimmingCharacters(in: .whitespaces)
        guard name.isEmpty || Tmux.isValidNewName(name) else {
            message = Self.badName
            return
        }
        message = nil
        model.tmuxPick = name
        withAnimation(reduceMotion ? SidebarMotion.fade : SidebarMotion.select) {
            SidebarStore.shared.panel = .folders
        }
    }

    private func cancelCreate() {
        withAnimation(reduceMotion ? nil : SidebarMotion.fade) { creating = false }
        newName = ""
        model.focusTerminal()
    }

    private func move(_ name: String, before target: String?, in sessions: [TmuxSession]) {
        guard let names = SidebarReorder.moving(sessions.map(\.name), name, before: target) else { return }
        store.tmuxOrder = names
    }

    private func attach(_ session: TmuxSession) {
        message = nil
        guard let line = Tmux.attachCommand(id: session.id) else {
            message = Self.notInstalled
            return
        }
        if !model.newTab(running: line) {
            message = "Could not open a tab for \(session.name)."
        }
    }

    private func copyAttach(_ session: TmuxSession) {
        message = nil
        guard let line = Tmux.attachCommand(id: session.id) else {
            message = Self.notInstalled
            return
        }
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(line, forType: .string)
    }

    private func kill(_ session: TmuxSession) {
        message = nil
        let id = session.id
        Task { @MainActor in
            let ok = await Task.detached(priority: .utility) { Tmux.kill(id: id) }.value
            if !ok { message = "Could not kill “\(session.name)”. tmux refused." }
            refresh()
        }
    }

    /// Reads the sessions off the main thread. A read that is already running absorbs the request.
    private func refresh() {
        guard !reading else { return }
        reading = true
        Task { @MainActor in
            let next = await Task.detached(priority: .utility) { TmuxListing.read() }.value
            if listing != next { listing = next }
            reading = false
        }
    }

    // MARK: - Helpers

    private func killMessage(_ s: TmuxSession) -> String {
        let windows = s.windows == 1 ? "1 window" : "\(s.windows) windows"
        let running = s.commands.isEmpty
            ? "No commands are running in it."
            : "Running: \(s.commands.joined(separator: ", "))."
        return "“\(s.name)” has \(windows). \(running) Killing it closes every window and cannot be undone."
    }

    private func presence<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }
}

/// What the panel shows: whether tmux exists, and its sessions. Read off the main thread.
private struct TmuxListing: Equatable, Sendable {
    let installed: Bool
    let sessions: [TmuxSession]

    static func read() -> TmuxListing {
        TmuxListing(installed: Tmux.executable != nil, sessions: Tmux.sessions())
    }
}

/// One session: name with an attached dot, window count and commands, folder, and the age of its last activity.
/// The age is redrawn every minute by its own timeline, so the list does not reload to keep it current.
private struct SessionRow: View {
    let session: TmuxSession
    let attach: () -> Void

    @State private var hovering = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        HStack(alignment: .center, spacing: 6) {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 5) {
                    Text(session.label)
                        .font(.callout.weight(.semibold))
                        .lineLimit(1)
                        .truncationMode(.middle)
                    if session.attached {
                        Circle()
                            .fill(Color(nsColor: .systemGreen))
                            .frame(width: 6, height: 6)
                            .accessibilityHidden(true)
                    }
                    Spacer(minLength: 4)
                    TimelineView(.everyMinute) { context in
                        Text(age(session.activity, now: context.date))
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                Text(detail)
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                if let folder = session.path.map({ ($0 as NSString).abbreviatingWithTildeInPath }) {
                    Text(folder)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                        .truncationMode(.middle)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .contentShape(Rectangle())
            .onTapGesture(perform: attach)
            .accessibilityElement(children: .ignore)
            .accessibilityLabel(label)
            .accessibilityHint("Opens a new tab attached to this session")
            .accessibilityAddTraits(.isButton)
            .accessibilityAction(.default, attach)

            Button(action: attach) {
                Image(systemName: "arrow.up.forward.square")
            }
            .buttonStyle(.borderless)
            .help("Open in New Tab")
            .accessibilityLabel("Open \(session.name) in a new tab")
        }
        .modifier(SidebarRowStyle(selected: false, hovering: hovering))
        .animation(reduceMotion ? nil : SidebarMotion.hover, value: hovering)
        .onHover { hovering = $0 }
        .help("Open \(session.name) in a new tab")
    }

    private var detail: String {
        let windows = session.windows == 1 ? "1 window" : "\(session.windows) windows"
        let running = session.commands.isEmpty ? "idle" : session.commands.joined(separator: ", ")
        return session.name + " · " + windows + " · " + running
    }

    private var label: String {
        var parts = [session.label]
        if session.attached { parts.append("attached") }
        parts.append(detail)
        parts.append("last active " + age(session.activity, now: Date()))
        if let path = session.path { parts.append(path) }
        return parts.joined(separator: ", ")
    }

    /// Short age of the last activity: "now", "2m", "3h", "4d".
    private func age(_ date: Date, now: Date) -> String {
        let seconds = Int(now.timeIntervalSince(date))
        if seconds < 60 { return "now" }
        if seconds < 3600 { return "\(seconds / 60)m" }
        if seconds < 86400 { return "\(seconds / 3600)h" }
        return "\(seconds / 86400)d"
    }
}
