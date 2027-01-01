# Pictures between terminal lines (`inline-media`)

When a visible line names an existing image, video or PDF, Ghostty+ opens a gap below
that line and draws a preview there (at most 12 rows, at most half the screen).
Paths named within 3 lines of each other share one **gallery row** (6 rows high).
Click a picture for the **viewer** inside the window: pinch, Cmd-scroll, `+`/`-`/`0` or
double-click to zoom, drag to pan, arrows or the thumbnail strip to step through every
picture on screen, Esc or ✕ to return. Programs need no changes.

This is a **display-only** transform. The grid, PTY size, cursor addressing and
scrollback are untouched; only what gets drawn (and where the mouse lands) changes.

Config `inline-media`: `true` (default), `primary` (not where a program owns the screen:
tmux, full-screen programs) or `false`. Off, or on any platform that
registers no loader, the display map is empty and rendering is as upstream.

## How it works

1. In `updateFrame`, under the render lock, `inline_media/main.zig` reads the visible
   rows, joins soft wraps and picks out candidate paths (`layout.Candidates`). Relative
   paths are resolved against the OSC 7 pwd.
2. Unknown paths are handed to the app (`InlineMedia.swift`), which checks them with
   `MediaStore.validated` and makes a thumbnail on a background queue. Terminal output
   is untrusted: files are only thumbnailed or shown in the viewer (`MediaViewer.swift`), never opened.
3. `layout.build` produces the display map: each drawn row is either a terminal row or
   a slice of a picture. `rebuildCells` draws through it.
4. The same map converts positions: cursor, preedit, Kitty placements, IME point,
   selection popup, and (in `Surface.zig`) mouse, links and mouse reporting.

Where the gap's room comes from on the **plain screen**: empty rows below the text and
cursor first, then rows pushed off the top, never more than scrolling up can bring back.
If there is not enough, the oldest picture is scaled down or left out. At the top of the
scrollback, rows are cut from the bottom instead.

## tmux and full-screen programs

A program owns the screen when it uses the alternate screen **or has mouse reporting on**.
The second test matters: with `set -ag terminal-overrides ",xterm*:smcup@:rmcup@"` tmux
never enters the alternate screen. There no rows move (a gap would run across every
pane). The picture is **laid over** the pane that names it (`layout.overlay`):

- A pane ends at vertical lines at least a third of the screen tall, and at horizontal
  rules (pane borders, Claude Code's input box) and the cursor row.
- With 4 or more empty rows under the latest path, pictures go there: one large, several
  as a gallery row. Nothing is covered.
- Otherwise they become a strip of small ones (4 rows, at most half the pane) in the
  pane section's top right corner. It covers some text but does not move with it.
- A path on the bottom line (status bar) gets no picture.

With tmux `mouse off` *and* the alternate screen disabled, tmux looks like a plain shell
and the plain-screen rules apply, including the gap across panes.

**Relative paths in tmux** resolve against the directory tmux was started in (the last
OSC 7 the terminal saw), not the pane's own. Print absolute paths if you `cd` inside tmux.

A file still on screen is rechecked at most every 2 seconds, when the screen redraws,
and reloaded if its modification date changed.

## Limits

- On by default in vim, less and other full-screen programs too (`primary` turns that off).
- A path wrapped over two lines by a program, or inside a narrow pane, is not found.
- Unquoted paths with spaces are found only if they start with `/` or `~/`.
- Scrolling is line based: a picture leaving the bottom edge disappears as a block.
- A Kitty image that spans a gap is moved by its top row, not split.
- A file that appears after its name was printed shows up at the next redraw after 2 s.
- At most 32 pictures on screen (a row or strip shows those that fit, newest first; the viewer has all); a file named twice is drawn at its latest mention.
- Transparent pictures are flattened onto white.

## Upstream files touched

Every edit is marked `ghostty+ inline-media` (`grep -rn "ghostty+ inline-media" src include macos`).

| File | Why |
| --- | --- |
| `src/renderer/generic.zig` | config flag; build the map; draw rows, cursor, preedit through it; draw pictures |
| `src/renderer/State.zig` | holds the map shared with the surface |
| `src/renderer.zig` | export the module, include its tests |
| `src/Surface.zig` | mouse, mouse reporting, IME, selection position, click on picture (`posToViewport` now takes `*const`) |
| `src/config/Config.zig` | `inline-media` option |
| `src/apprt/embedded.zig`, `include/ghostty.h` | two C functions for the app |
| `macos/Sources/App/AppDelegate.swift` | register the loader |

New files: `src/renderer/inline_media/`, `macos/Sources/Features/Sidebar/InlineMedia.swift`,
`macos/Tests/Sidebar/InlineMediaTests.swift`.

## Conflicts after `scripts/update.sh`

Keep upstream's version of the conflicting hunk, then add the marked lines back. In
`generic.zig` the one non-additive edit is the row loop in `rebuildCells`: it iterates
drawn rows `y` and takes cells, dirty flag, selection and highlights from terminal row
`src = sourceRow(y)`. If upstream changes that loop or `rebuildRow`'s arguments, keep
that split: `y` is where it is drawn, `src` is where it comes from (links use `src`).
If upstream adds a new screen-to-grid or grid-to-screen conversion, route it through
`View.sourceRow` / `View.displayRow`.

## Testing

    zig build test -Dtest-filter="inline media"
    # Zig tests do not compile the whole renderer; also build the app:
    zig build -Demit-macos-app=false -Doptimize=ReleaseFast -Dxcframework-target=native
    xcodebuild -project macos/Ghostty.xcodeproj -scheme Ghostty test -only-testing:GhosttyTests/InlineMediaTests

By hand, in a plain shell: `echo /path/to/picture.png`; then scroll up and down, click
the picture, select text above and below it. In tmux, also click panes and drag a border
with a picture on screen. Tests in a throwaway server: `tmux -L inlinetest`.
