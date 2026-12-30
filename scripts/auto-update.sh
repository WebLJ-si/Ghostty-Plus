#!/bin/bash
# Keeps the installed Ghostty+ on the newest upstream Ghostty.
#   auto-update.sh enable | disable | run
# `enable` installs a daily LaunchAgent. It works in its own clone, never in your working copy,
# because launchd may not read ~/Documents.
set -euo pipefail

dir="${UPDATE_DIR:-$HOME/Library/Application Support/Ghostty+/update}"
repo="$dir/repo"
state="$dir/state" # upstream, origin and installed commit of the last successful install
label=si.weblj.ghostty-plus.update
plist="$HOME/Library/LaunchAgents/$label.plist"
upstream_url="${UPSTREAM_URL:-https://github.com/ghostty-org/ghostty.git}"
export GIT_TERMINAL_PROMPT=0

notify() {
  echo "$(date '+%F %T') $1"
  osascript -e 'on run a' -e 'display notification (item 1 of a) with title "Ghostty+ update"' -e 'end run' "$1" || true
}
notified=
fail() { notify "$1"; notified=1; exit 1; }

# Zig accepts the same major.minor with an equal or newer patch (src/build/zig.zig).
find_zig() {
  local need=$1 z v
  for z in "${ZIG:-}" "$(command -v zig || true)" "$HOME"/.local/zig/*/zig; do
    [ -n "$z" ] && [ -x "$z" ] || continue
    v=$("$z" version 2>/dev/null) || continue
    v=${v%%-*}
    if [ "${v%.*}" = "${need%.*}" ] && [ "${v##*.}" -ge "${need##*.}" ]; then
      echo "$z"
      return
    fi
  done
  return 1
}

required_zig() { sed -n 's/.*\.minimum_zig_version *= *"\([^"]*\)".*/\1/p' build.zig.zon; }

make_clone() {
  [ -d "$repo/.git" ] && return
  rm -rf "$repo"
  git clone --no-tags "$1" "$repo"
  git -C "$repo" remote add upstream "$upstream_url"
}

# Merges upstream/main. Everything the fork deleted under .github stays deleted, and new upstream
# files there stay out, except under .github/scripts.
merge_upstream() {
  local f conflicts
  git merge --no-ff --no-commit upstream/main || git rev-parse -q --verify MERGE_HEAD >/dev/null ||
    fail "Merging upstream failed. See the log."
  git rev-parse -q --verify MERGE_HEAD >/dev/null || return 0 # already up to date
  conflicts=$(git diff --name-only --diff-filter=U)
  while IFS= read -r f; do
    [ -n "$f" ] || continue
    git cat-file -e "HEAD:$f" 2>/dev/null && continue # the fork has this file
    case $f in
      .github/scripts/*) grep -qxF -- "$f" <<<"$conflicts" || continue ;;
    esac
    git rm -qrf -- "$f"
  done < <(git ls-files -- .github | uniq)
  conflicts=$(git diff --name-only --diff-filter=U)
  if [ -n "$conflicts" ]; then
    echo "$conflicts"
    git merge --abort
    fail "Merge conflict with upstream in $(head -n1 <<<"$conflicts"). Merge it by hand."
  fi
  git commit -q --no-edit
}

run() {
  mkdir -p "$dir"
  if ! mkdir "$dir/lock" 2>/dev/null; then
    if kill -0 "$(cat "$dir/lock/pid" 2>/dev/null)" 2>/dev/null; then
      echo "Another update is running."
      return
    fi
    rm -rf "$dir/lock" # left over from a killed run
    mkdir "$dir/lock"
  fi
  echo $$ >"$dir/lock/pid"
  trap 's=$?; rm -rf "$dir/lock"; [ $s = 0 ] || [ -n "$notified" ] || notify "Update failed. See $dir/update.log"' EXIT

  [ -d "$repo/.git" ] || fail "The update clone is missing. Run: scripts/auto-update.sh enable"
  cd "$repo"
  # No tags: upstream moves its "tip" tag, which makes a tag fetch fail.
  git fetch -q --no-tags origin main || fail "Could not fetch the fork. Will retry tomorrow."
  git fetch -q --no-tags upstream main || fail "Could not fetch upstream Ghostty. Will retry tomorrow."
  local up origin last_up="" last_origin="" installed=""
  up=$(git rev-parse upstream/main)
  origin=$(git rev-parse origin/main)
  [ ! -f "$state" ] || read -r last_up last_origin installed <"$state"
  if [ "$up $origin" = "$last_up $last_origin" ]; then return; fi

  git merge --abort 2>/dev/null || true
  git checkout -qf -B main origin/main
  git clean -qfd
  merge_upstream

  local need zig rebuild=1
  need=$(required_zig)
  zig=$(find_zig "$need") || fail "Zig $need is needed to build. Install it in ~/.local/zig/ (ziglang.org/download)."
  command -v msgfmt >/dev/null || fail "msgfmt not found. Run: brew install gettext, then auto-update.sh enable"
  if [ -n "$installed" ] && git diff --quiet "$installed" HEAD -- . ':!macos' 2>/dev/null; then rebuild=; fi

  ZIG="$zig" REBUILD_CORE="$rebuild" ./scripts/install-mac.sh || fail "Build or install failed. See $dir/update.log"
  git push -q origin HEAD:main || fail "Installed, but pushing to the fork failed. Will retry tomorrow."
  installed=$(git rev-parse HEAD)
  echo "$up $installed $installed" >"$state"
  # Keep the agent's copy of this script current. mv leaves the running one intact.
  if [ -f scripts/auto-update.sh ]; then
    cp scripts/auto-update.sh "$dir/auto-update.sh.new" && mv "$dir/auto-update.sh.new" "$dir/auto-update.sh"
  fi
  notify "Ghostty+ updated. Quit and reopen it when convenient."
}

xml() { sed 's/&/\&amp;/g; s/</\&lt;/g; s/>/\&gt;/g' <<<"$1"; }

enable() {
  local src zig msgfmt need k v
  src=$(cd "$(dirname "$0")/.." && pwd)
  need=$(cd "$src" && required_zig)
  zig=$(find_zig "$need") || fail "Zig $need not found. Set ZIG=/path/to/zig."
  msgfmt=$(command -v msgfmt) || fail "msgfmt not found. Run: brew install gettext"
  mkdir -p "$dir" "$(dirname "$plist")"
  make_clone "$(git -C "$src" remote get-url origin)"
  for k in user.name user.email; do
    v=$(git -C "$src" config "$k") && git -C "$repo" config "$k" "$v"
  done
  cp "$0" "$dir/auto-update.sh"
  cat >"$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>$label</string>
  <key>ProgramArguments</key><array>
    <string>/bin/bash</string><string>$(xml "$dir/auto-update.sh")</string><string>run</string>
  </array>
  <key>EnvironmentVariables</key><dict>
    <key>PATH</key><string>$(xml "$(dirname "$zig"):$(dirname "$msgfmt"):/usr/bin:/bin:/usr/sbin:/sbin")</string>
    <key>ZIG</key><string>$(xml "$zig")</string>
  </dict>
  <key>StartCalendarInterval</key><dict><key>Hour</key><integer>12</integer><key>Minute</key><integer>0</integer></dict>
  <key>StandardOutPath</key><string>$(xml "$dir/update.log")</string>
  <key>StandardErrorPath</key><string>$(xml "$dir/update.log")</string>
</dict></plist>
PLIST
  plutil -lint -s "$plist"
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  launchctl bootstrap "gui/$(id -u)" "$plist"
  echo "Enabled: checks daily at 12:00. Log: $dir/update.log"
  echo "Run it now with: launchctl kickstart gui/$(id -u)/$label"
}

disable() {
  launchctl bootout "gui/$(id -u)/$label" 2>/dev/null || true
  rm -f "$plist"
  echo "Disabled. The clone and log stay in $dir"
}

case ${1:-} in
  enable | disable | run) "$1" ;;
  *) echo "usage: $0 enable|disable|run" >&2; exit 2 ;;
esac
