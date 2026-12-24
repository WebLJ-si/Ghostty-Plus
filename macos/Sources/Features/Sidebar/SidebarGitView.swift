import AppKit
import SwiftUI

/// "Git" panel: branch, changes, worktrees and branches of the focused folder's repository.
/// Reads git only while it is on screen (see the `.task` below), and never runs it on the main thread.
struct SidebarGitView: View {
    @ObservedObject var model: SidebarModel

    @State private var snapshot: GitRepo.Snapshot?
    @State private var history: [GitGraphRow] = []
    @State private var loaded = false
    /// Bumped by the refresh button; restarts the reload loop immediately.
    @State private var refreshCount = 0
    @State private var open: Set<String> = ["changes", "history", "worktrees", "branches"]

    @State private var creating = false
    @State private var newName = ""
    @FocusState private var branchFocused: Bool
    @State private var createdPath: String?
    @State private var pendingRemove: RemovePlan?
    @State private var message: String?
    /// What a worktree add, remove or removal check is doing right now. Shown with a spinner.
    @State private var busy: String?

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.controlActiveState) private var controlActive
    /// Only the key window polls. Every tab has its own sidebar, and the others stay still.
    @State private var windowIsKey = true

    /// Reloads on appear, on a pwd change and on the refresh button, reading every worktree.
    /// The 5 second timer reads only the current worktree, and only while the window is key.
    /// The loop is cancelled when the panel goes away, so a hidden panel does no work.
    private struct Trigger: Hashable {
        let pwd: String?
        let count: Int
    }

    var body: some View {
        VStack(spacing: 0) {
            header
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    content
                }
                .padding(8)
                .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .onChange(of: controlActive) { active in windowIsKey = active == .key }
        .task(id: Trigger(pwd: model.pwd, count: refreshCount)) {
            // An error belongs to the folder and action it came from, so a new folder or refresh clears it.
            message = nil
            await reload(countAll: true)
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(5))
                guard windowIsKey, !Task.isCancelled else { continue }
                await reload(countAll: false)
            }
        }
        .alert("Remove Worktree?", isPresented: presence($pendingRemove), presenting: pendingRemove) { plan in
            Button("Remove", role: .destructive) { remove(plan.worktree) }
            Button("Cancel", role: .cancel) {}
        } message: { plan in
            Text(removeMessage(plan))
        }
        .alert("Worktree Created", isPresented: presence($createdPath), presenting: createdPath) { path in
            Button("Open in New Tab") { model.newTab(folder: path) }
            Button("Not Now", role: .cancel) {}
        } message: { path in
            Text("Open \(URL(fileURLWithPath: path).lastPathComponent) in a new tab?")
        }
    }

    // MARK: - Header

    private var header: some View {
        SidebarPanelHeader("Git") {
            Button {
                refreshCount += 1
            } label: {
                Image(systemName: "arrow.clockwise")
            }
            .buttonStyle(.borderless)
            .help("Refresh Git Status")
            .accessibilityLabel("Refresh Git status")
        }
    }

    /// The repository name and branch, shown at the top of the panel body.
    @ViewBuilder
    private func repoSummary(_ snapshot: GitRepo.Snapshot) -> some View {
        HStack(spacing: 6) {
            Image(systemName: "arrow.triangle.branch")
                .foregroundStyle(.secondary)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 1) {
                Text(snapshot.name)
                    .font(.callout.weight(.semibold))
                    .lineLimit(1)
                    .truncationMode(.middle)
                Text(branchLine(snapshot))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(1)
                    .accessibilityLabel(branchAccessibility(snapshot))
            }
        }
        .padding(.horizontal, 6)
    }

    private func branchLine(_ s: GitRepo.Snapshot) -> String {
        var parts = [s.branch ?? "detached at \(s.head)"]
        if let ahead = s.ahead, ahead > 0 { parts.append("\(ahead) ahead") }
        if let behind = s.behind, behind > 0 { parts.append("\(behind) behind") }
        return parts.joined(separator: " · ")
    }

    private func branchAccessibility(_ s: GitRepo.Snapshot) -> String {
        var parts = [s.branch.map { "Branch \($0)" } ?? "Detached at \(s.head)"]
        if let ahead = s.ahead { parts.append("\(ahead) commits ahead of upstream") }
        if let behind = s.behind { parts.append("\(behind) commits behind upstream") }
        return parts.joined(separator: ", ")
    }

    // MARK: - Content

    @ViewBuilder
    private var content: some View {
        if let snapshot {
            repoSummary(snapshot)
        }
        if let busy {
            HStack(spacing: 6) {
                ProgressView().controlSize(.small)
                Text(busy)
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, 6)
            .accessibilityElement(children: .combine)
        }
        if let snapshot {
            changesSection(snapshot)
            historySection
            worktreesSection(snapshot)
            branchesSection(snapshot)
            if let message {
                Text(message)
                    .font(.caption)
                    .foregroundStyle(.red)
                    .fixedSize(horizontal: false, vertical: true)
                    .textSelection(.enabled)
            }
        } else if !loaded {
            ProgressView()
                .controlSize(.small)
                .frame(maxWidth: .infinity)
                .padding(.top, 20)
        } else {
            emptyState(
                symbol: "arrow.triangle.branch",
                title: model.pwd == nil ? "No folder yet" : "Not a git repository",
                detail: model.pwd == nil
                    ? "Open a terminal to see its repository."
                    : "cd into a folder that has a git repository to see its status here."
            )
        }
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

    private func changesSection(_ s: GitRepo.Snapshot) -> some View {
        CollapsibleSection(title: "Changes", trailing: "\(s.total)", id: "changes", open: $open) {
            if s.total == 0 {
                Text("Working tree clean")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            } else {
                Text("Staged \(s.staged) · Modified \(s.modified) · Untracked \(s.untracked)")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .accessibilityLabel("Staged \(s.staged), modified \(s.modified), untracked \(s.untracked)")
            }
            ForEach(s.changes, id: \.path) { change in
                let rel = String(change.path.dropFirst(s.root.count + 1))
                GitRowButton(selected: false, help: "Insert path at the cursor") {
                    model.insert(path: change.path)
                } label: {
                    HStack(spacing: 6) {
                        Text(change.letter)
                            .font(.caption.monospaced().weight(.semibold))
                            .foregroundStyle(letterColor(change.letter))
                            .frame(width: 12)
                            .accessibilityHidden(true)
                        Text(rel)
                            .font(.caption)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .accessibilityLabel("\(rel), status \(change.letter)")
            }
            if s.total > s.changes.count {
                Text("+\(s.total - s.changes.count) more")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .padding(.horizontal, 6)
            }
            HStack(spacing: 6) {
                Button("Status") { model.run(command: "git status") }
                Button("Diff") { model.run(command: "git diff") }
            }
            .controlSize(.small)
        }
    }

    private var historySection: some View {
        CollapsibleSection(title: "Tree", trailing: "\(history.count)", id: "history", open: $open) {
            GitGraphList(rows: history) { model.run(command: $0) }
        }
    }

    private func worktreesSection(_ s: GitRepo.Snapshot) -> some View {
        CollapsibleSection(title: "Worktrees", trailing: "\(s.worktrees.count)", id: "worktrees", open: $open) {
            ForEach(s.worktrees) { wt in
                GitRowButton(selected: wt.isCurrent, help: "Change folder to \(wt.name)") {
                    model.changeDirectory(to: wt.path)
                } label: {
                    HStack(spacing: 6) {
                        Image(systemName: wt.isCurrent ? "checkmark.circle.fill" : "circle")
                            .foregroundStyle(wt.isCurrent ? Color.accentColor : Color.secondary)
                            .accessibilityHidden(true)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(wt.name)
                                .font(.callout)
                                .lineLimit(1)
                                .truncationMode(.middle)
                            Text(worktreeDetail(wt))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                .accessibilityLabel(worktreeAccessibility(wt))
                .contextMenu {
                    Button("Open in New Tab") { model.newTab(folder: wt.path) }
                    Button("Reveal in Finder") {
                        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath: wt.path)])
                    }
                    Button("Copy Path") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(wt.path, forType: .string)
                    }
                    if !wt.isMain && !wt.isCurrent {
                        Divider()
                        Button("Remove Worktree…", role: .destructive) { prepareRemove(wt) }
                    }
                }
            }
            if creating {
                VStack(alignment: .leading, spacing: 6) {
                    TextField("Branch name", text: $newName)
                        .textFieldStyle(.roundedBorder)
                        .font(.caption)
                        .focused($branchFocused)
                        .onSubmit { createWorktree(s) }
                        .onExitCommand(perform: cancelCreate)
                        .accessibilityLabel("New branch name")
                    HStack(spacing: 6) {
                        Button("Create") { createWorktree(s) }
                            .disabled(!GitRepo.isSafeBranchName(newName) || busy != nil)
                        Button("Cancel", action: cancelCreate)
                            .keyboardShortcut(.cancelAction)
                    }
                    .controlSize(.small)
                }
                .padding(.horizontal, 6)
                .transition(.opacity)
                .onAppear { DispatchQueue.main.async { branchFocused = true } }
            } else {
                Button {
                    withAnimation(reduceMotion ? nil : SidebarMotion.fade) { creating = true }
                } label: {
                    Label("New Worktree", systemImage: "plus")
                        .font(.caption)
                }
                .buttonStyle(.plain)
                .foregroundStyle(Color.accentColor)
                .padding(.horizontal, 6)
            }
        }
    }

    private func branchesSection(_ s: GitRepo.Snapshot) -> some View {
        CollapsibleSection(title: "Branches", trailing: "\(s.branches.count)", id: "branches", open: $open) {
            ForEach(s.branches) { branch in
                BranchRow(branch: branch) {
                    model.run(command: "git switch " + Ghostty.Shell.quote(branch.name))
                }
            }
        }
    }

    // MARK: - Helpers

    private func worktreeDetail(_ wt: GitRepo.Worktree) -> String {
        var parts = [wt.branch ?? "detached"]
        // The main worktree is marked only when its folder name says something the branch does not.
        if wt.isMain && wt.branch != wt.name { parts.append("primary") }
        parts.append(wt.changes == 1 ? "1 change" : "\(wt.changes) changes")
        return parts.joined(separator: " · ")
    }

    private func worktreeAccessibility(_ wt: GitRepo.Worktree) -> String {
        var label = "\(wt.name), \(wt.branch ?? "detached"), \(wt.changes) changes"
        if wt.isCurrent { label += ", current" }
        return label
    }

    private func letterColor(_ letter: String) -> Color {
        switch letter {
        case "?": return .secondary
        // Green and orange come from the pin palette, whose light-mode variants keep 3:1 contrast.
        case "A": return PinColor.green.tint
        case "D", "U": return .red
        default: return PinColor.orange.tint
        }
    }

    private func cancelCreate() {
        creating = false
        newName = ""
        model.focusTerminal()
    }

    private func presence<T>(_ value: Binding<T?>) -> Binding<Bool> {
        Binding(get: { value.wrappedValue != nil }, set: { if !$0 { value.wrappedValue = nil } })
    }

    /// Runs a blocking git call off the main thread, then hands the result back on it.
    private func background<T: Sendable>(_ label: String, _ work: @escaping @Sendable () throws -> T,
                                         done: @escaping @MainActor (T) -> Void) {
        busy = label
        Task { @MainActor in
            defer { busy = nil }
            switch await GitRepo.perform({ Result { try work() } }) {
            case .success(let value): done(value)
            case .failure(let error): message = error.localizedDescription
            }
        }
    }

    private func reload(countAll: Bool) async {
        guard let pwd = model.pwd else {
            snapshot = nil
            history = []
            loaded = true
            return
        }
        let previous = snapshot?.worktrees ?? []
        let result = await GitRepo.perform { GitRepo.snapshot(at: pwd, countAllWorktrees: countAll, previous: previous) }
        // Drop the result if the folder changed while git was running, or the panel went away.
        guard !Task.isCancelled, model.pwd == pwd else { return }
        if snapshot != result { snapshot = result }
        // The 5 s timer skips the log; it is read on appear, folder change and Refresh.
        if countAll {
            let root = result?.root
            let rows = await GitRepo.perform { root.map(GitGraph.read(root:)) ?? [] }
            guard !Task.isCancelled, model.pwd == pwd else { return }
            history = rows
        }
        loaded = true
    }

    private func createWorktree(_ s: GitRepo.Snapshot) {
        guard GitRepo.isSafeBranchName(newName),
              let main = s.worktrees.first(where: { $0.isMain })?.path else { return }
        let name = newName
        let root = s.root
        message = nil
        background("Creating worktree \(name)…", { try GitRepo.worktreeAdd(name: name, root: root, mainPath: main) }) { path in
            newName = ""
            creating = false
            createdPath = path
            refreshCount += 1
            model.focusTerminal()
        }
    }

    /// Lists what the removal would delete first, so the alert can name it.
    private func prepareRemove(_ wt: GitRepo.Worktree) {
        message = nil
        background("Checking \(wt.name)…", { try GitRepo.removalLeftovers(path: wt.path) }) { leftovers in
            pendingRemove = RemovePlan(worktree: wt, leftovers: leftovers)
        }
    }

    private func remove(_ wt: GitRepo.Worktree) {
        guard let root = snapshot?.root else { return }
        message = nil
        background("Removing \(wt.name)…", { try GitRepo.worktreeRemove(path: wt.path, root: root) }) { _ in
            refreshCount += 1
        }
    }

    private func removeMessage(_ plan: RemovePlan) -> String {
        var text = "\(plan.worktree.path) will be deleted. Git refuses if it has uncommitted changes."
        let count = plan.leftovers.count
        guard count > 0 else { return text }
        let shown = plan.leftovers.prefix(5).joined(separator: ", ")
        let more = count > 5 ? " and \(count - 5) more" : ""
        text += "\n\nIt also deletes \(count) ignored or untracked \(count == 1 ? "file" : "files"): \(shown)\(more)."
        return text
    }
}

/// A worktree about to be removed, with the ignored and untracked entries its removal deletes.
private struct RemovePlan: Identifiable {
    let worktree: GitRepo.Worktree
    let leftovers: [String]
    var id: String { worktree.path }
}

/// Disclosure section with a chevron header. The body is removed when collapsed.
private struct CollapsibleSection<Content: View>: View {
    let title: String
    let trailing: String
    let id: String
    @Binding var open: Set<String>
    @ViewBuilder let content: () -> Content

    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var isOpen: Bool { open.contains(id) }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button {
                withAnimation(reduceMotion ? nil : SidebarMotion.fade) {
                    if isOpen { open.remove(id) } else { open.insert(id) }
                }
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.right")
                        .font(.caption2.weight(.semibold))
                        .rotationEffect(.degrees(isOpen ? 90 : 0))
                        .animation(reduceMotion ? nil : SidebarMotion.fade, value: isOpen)
                        .accessibilityHidden(true)
                    Text(title)
                        .font(.caption.weight(.semibold))
                    Spacer(minLength: 0)
                    Text(trailing)
                        .font(.caption.monospacedDigit())
                        .foregroundStyle(.secondary)
                }
                .contentShape(Rectangle())
                .padding(.horizontal, 6)
            }
            .buttonStyle(.plain)
            .accessibilityLabel("\(title), \(trailing) items")
            .accessibilityValue(isOpen ? "expanded" : "collapsed")
            .accessibilityHint("Shows or hides this section")

            if isOpen {
                VStack(alignment: .leading, spacing: 2) {
                    content()
                }
                .transition(reduceMotion ? .identity : .opacity)
            }
        }
    }
}

/// A branch. A single click only highlights it: double-click, the context menu or VoiceOver's
/// default action switches to it. The current branch does nothing.
private struct BranchRow: View {
    let branch: GitRepo.Branch
    let onSwitch: () -> Void

    @State private var hovering = false

    private func switchIfNeeded() {
        if !branch.isCurrent { onSwitch() }
    }

    var body: some View {
        HStack(spacing: 6) {
            Image(systemName: branch.isCurrent ? "checkmark" : "arrow.triangle.branch")
                .font(.caption)
                .foregroundStyle(branch.isCurrent ? Color.accentColor : Color.secondary)
                .frame(width: 12)
                .accessibilityHidden(true)
            Text(branch.name)
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .modifier(SidebarRowStyle(selected: branch.isCurrent, hovering: hovering))
        .onHover { hovering = $0 }
        .onTapGesture(count: 2, perform: switchIfNeeded)
        .help(branch.isCurrent ? branch.name : "Double-click or right-click to switch to \(branch.name)")
        .contextMenu {
            Button("Switch to Branch", action: switchIfNeeded)
                .disabled(branch.isCurrent)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(branch.isCurrent ? "\(branch.name), current branch" : branch.name)
        .accessibilityHint(branch.isCurrent ? "" : "Switches to this branch")
        .accessibilityAddTraits(.isButton)
        .accessibilityAction(.default, switchIfNeeded)
    }
}

/// A full-width row button with the shared sidebar highlight and its own hover state.
private struct GitRowButton<Label: View>: View {
    let selected: Bool
    let help: String
    let action: () -> Void
    @ViewBuilder let label: () -> Label

    @State private var hovering = false

    var body: some View {
        Button(action: action) {
            label()
                .frame(maxWidth: .infinity, alignment: .leading)
                .modifier(SidebarRowStyle(selected: selected, hovering: hovering))
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .help(help)
    }
}
