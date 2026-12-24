# Ghostty+

A macOS fork of [Ghostty](https://github.com/ghostty-org/ghostty) with a sidebar for tabs,
folders, tmux sessions, saved commands and git.

> **Unofficial fork.** Ghostty+ is not made or endorsed by the Ghostty project. Please report
> Ghostty+ problems [here](https://github.com/WebLJ-si/Ghostty-Plus/issues), not upstream.

![The Ghostty+ sidebar: tabs, recent folders, shortcuts and the git panel](images/screenshots/sidebar.png)

## What the fork adds

- **Tabs in the sidebar** instead of the native tab bar, with icons for Claude Code, Codex and
  Antigravity, and a menu for common splits.
- **Pins** for commands and folders, coloured and reorderable by drag and drop.
- **Recent folders** with a filter, one-click "open in new tab" and a Finder browser.
- **tmux panel** to see and open sessions.
- **Shortcuts**: saved commands with inputs such as `{{name}}`, `{{name:file}}` or `{{name=value}}`,
  previewed before they run.
- **Git panel**: changes, a tree of every branch, and worktrees.
- A resizable sidebar.

Everything else is Ghostty. Its [documentation](https://ghostty.org/docs) and configuration apply.

## Install

There is no prebuilt download yet, so you build it yourself. You need:

- macOS 13 or newer
- Xcode with the Metal toolchain
- [Zig](https://ziglang.org/download/) 0.17

```sh
git clone https://github.com/WebLJ-si/Ghostty-Plus.git
cd Ghostty-Plus
./scripts/install-mac.sh
```

The script builds the app and installs it to `/Applications/Ghostty+.app`. Run it again after
`git pull` to update; set `REBUILD_CORE=1` if the Zig sources changed.

### Folder permission prompts

macOS remembers your answers per code signature. By default the script creates a self-signed
certificate called "Ghostty+ Local Signing" in your login keychain, so the answers survive updates.
Click **Always Allow** when macOS asks whether `codesign` may use it. Run the script from
Terminal.app, not over SSH or inside tmux.

- To skip the certificate, run `CODESIGN_IDENTITY=- ./scripts/install-mac.sh`. macOS will ask for
  folder access again after each update.
- To use your own certificate, set `CODESIGN_IDENTITY` to its name.
- To stop the folder prompts altogether, you can add Ghostty+ under System Settings → Privacy &
  Security → Full Disk Access. This gives the terminal, and everything you run in it, access to
  all your files.

Automatic updates are off. "Check for Updates…" opens this repository's releases.

## Development

See [HACKING.md](HACKING.md) for the upstream developer guide and [CONTRIBUTING.md](CONTRIBUTING.md)
for how to send changes.

## License

MIT, see [LICENSE](LICENSE). Ghostty is © Mitchell Hashimoto and Ghostty contributors.
