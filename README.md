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
| **Media** | Images, videos and PDFs that programs in the terminal show you. |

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

### Showing images and videos

Any program on your Mac can put a file in the **Media** panel, including Claude Code's shell tool
and commands inside tmux:

```sh
ghostty-show screenshot.png demo.mp4
```

You can also <kbd>⌘</kbd>-click an image, video or PDF path in the terminal. Click an item for Quick
Look (full screen, playback, share). Its menu saves it to Downloads without overwriting anything,
shares it (AirDrop included), shows it in Finder or removes it from the list, and you can drag it out.
The list points at your files, so a deleted file cannot be opened. SVG is not accepted.

When run directly in a terminal (also inside tmux), `ghostty-show` draws the picture right there;
for videos and PDFs it draws a preview frame. Output captured by a tool such as Claude Code cannot
be drawn, so there it only appears in the Media panel.

`scripts/install-mac.sh` installs `ghostty-show` to `~/.local/bin`. With the downloaded app, copy
[`scripts/ghostty-show`](scripts/ghostty-show) there yourself. To have Claude Code use it, add a line
like "show me images and videos with `ghostty-show FILE`" to your `CLAUDE.md`.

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

### Update to the newest Ghostty

For maintainers of a fork who may push to it. From a clean `main` checkout, `./scripts/update.sh`
merges upstream Ghostty, builds, installs and pushes. On a conflict or a failed build it says why
and puts the checkout back. Run it from Terminal.app, like the install script.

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
