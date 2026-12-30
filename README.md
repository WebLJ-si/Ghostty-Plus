# Ghostty+

**[Ghostty](https://github.com/ghostty-org/ghostty) for macOS with a sidebar.** Keep your tabs,
folders, tmux sessions, saved commands and git history next to the terminal.

**[Download for Apple Silicon](https://github.com/WebLJ-si/Ghostty-Plus/releases/latest)** ·
[Build from source](#build-from-source) · [Report a problem](https://github.com/WebLJ-si/Ghostty-Plus/issues)

![The Ghostty+ sidebar: tabs, recent folders, shortcuts and the git panel](images/screenshots/sidebar.png)

> Ghostty+ is an unofficial fork. The Ghostty project does not make or endorse it, so please
> report Ghostty+ problems here and not upstream.

## What you get

| Panel | What it does |
| --- | --- |
| **Tabs** | Vertical tabs in place of the tab bar, with icons for Claude Code, Codex and Antigravity and a menu for common splits. Pin commands and folders, give them colours and drag them into order. |
| **Folders** | Your recent folders with a filter. Open one in a new tab, copy its path or show it in Finder. |
| **Tmux** | Your tmux sessions. Attach to one in a new tab, start one or end one. Needs `tmux` installed. |
| **Shortcuts** | Saved commands with fill-in fields, previewed before they run. |
| **Git** | Changes, a tree of all branches and your worktrees for the current folder. |

Show or hide the sidebar with <kbd>⌘</kbd><kbd>⇧</kbd><kbd>L</kbd> and drag its edge to resize it.
Everything else is Ghostty: its [configuration and documentation](https://ghostty.org/docs) apply,
and it reads your existing Ghostty config.

### Shortcut fields

Write a command once and fill in the changing parts when you run it:

```sh
git checkout -b {{branch}}
ffmpeg -i {{video:file}} -vf scale={{width=1280}}:-2 out.mp4
cd {{project:folder}} && npm run dev
```

`{{name}}` asks for text, `{{name:file}}` and `{{name:folder}}` open a chooser, and
`{{name=value}}` starts with a default.

## Install

Needs macOS 13 or newer on Apple Silicon.

1. Download `Ghostty-Plus-macos-arm64.zip` from the
   [latest release](https://github.com/WebLJ-si/Ghostty-Plus/releases/latest) and unzip it.
2. Move **Ghostty+** to your Applications folder and open it. macOS will block it, because the
   app is not notarized by Apple.
3. Open **System Settings → Privacy & Security**, scroll down and click **Open Anyway**.

Only do this if you trust this repository. You can check the download against the SHA-256 in the
release notes, or build it yourself.

Ghostty+ installs next to the official Ghostty and does not replace it. It does not update itself:
"Check for Updates…" opens the releases page. To uninstall, move the app to the Trash.

## Build from source

You need Xcode with the Metal toolchain, [Zig](https://ziglang.org/download/) 0.17 and gettext
(`brew install gettext`).

```sh
git clone https://github.com/WebLJ-si/Ghostty-Plus.git
cd Ghostty-Plus
./scripts/install-mac.sh
```

The script builds the app and installs it to `/Applications/Ghostty+.app`. After a `git pull`, run
it again (add `REBUILD_CORE=1` if the Zig sources changed). Run it from Terminal.app, not over SSH
or inside tmux, and click **Always Allow** when `codesign` asks to use the local certificate the
script creates. Use `CODESIGN_IDENTITY=-` to skip the certificate.

### Stay on the newest Ghostty

For maintainers of a fork who may push to it. `./scripts/auto-update.sh enable` adds a daily job
(12:00, or when the Mac next wakes) that merges upstream Ghostty into your fork in its own clone
under `~/Library/Application Support/Ghostty+/update`, builds, installs and then pushes. It never
quits the running app. It notifies you when it updated or when something needs you, such as a merge
conflict or a newer Zig. The log is `update.log` in that folder. Turn it off with
`./scripts/auto-update.sh disable`.

## Folder permission prompts

A terminal runs your commands, so macOS asks before they reach Desktop, Documents or Downloads.
It remembers your answer until the app's signature changes, which happens with each new download.
A build of your own with the local certificate keeps the answers across updates.

To stop the prompts altogether, add Ghostty+ under **System Settings → Privacy & Security → Full
Disk Access**. That gives the terminal, and everything you run in it, access to all your files.

## Contributing

Bug reports and pull requests are welcome: see [CONTRIBUTING.md](CONTRIBUTING.md). The sidebar
lives in `macos/Sources/Features/Sidebar`, and [HACKING.md](HACKING.md) is Ghostty's developer guide.

## License

[MIT](LICENSE). Ghostty is © Mitchell Hashimoto and Ghostty contributors; the Ghostty+ changes are
© SvitOrSmt.
