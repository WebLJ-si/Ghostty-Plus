#!/bin/bash
# Merges the newest upstream Ghostty into this checkout, builds, installs and pushes to the fork.
# Run it by hand from a clean main branch. On failure the checkout is put back as it was.
set -euo pipefail
cd "$(dirname "$0")/.."
upstream_url="${UPSTREAM_URL:-https://github.com/ghostty-org/ghostty.git}"

fail() { echo "update: $1" >&2; exit 1; }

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

# Everything the fork deleted under .github stays deleted, and new upstream files there stay out,
# except under .github/scripts.
merge_upstream() {
  local f conflicts
  git merge --no-ff --no-commit upstream/main || git rev-parse -q --verify MERGE_HEAD >/dev/null ||
    fail "merging upstream failed."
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
  [ -z "$conflicts" ] || fail "merge conflict, merge upstream/main by hand. Conflicting files:
$conflicts"
  git commit -q --no-edit
}

[ "$(git symbolic-ref -q --short HEAD)" = main ] || fail "switch to the main branch first."
[ -z "$(git status --porcelain)" ] || fail "commit or stash your changes first."

git remote get-url upstream >/dev/null 2>&1 || git remote add upstream "$upstream_url"
# No tags: upstream moves its "tip" tag, which makes a tag fetch fail.
git fetch -q --no-tags origin main
git fetch -q --no-tags upstream main
git merge -q --ff-only origin/main || fail "main and origin/main have diverged."
if git merge-base --is-ancestor upstream/main HEAD; then
  echo "Already on the newest upstream Ghostty."
  exit 0
fi

start=$(git rev-parse HEAD)
merged=
installed=
# Undo the merge unless the app got installed, so the next run starts over.
undo() {
  [ -z "$installed" ] || return 0
  if git rev-parse -q --verify MERGE_HEAD >/dev/null; then
    git merge --abort
  elif [ -n "$merged" ] && [ "$(git rev-parse HEAD)" = "$merged" ]; then
    git reset -q --keep "$start"
  fi
}
trap undo EXIT

merge_upstream
merged=$(git rev-parse HEAD)

need=$(sed -n 's/.*\.minimum_zig_version *= *"\([^"]*\)".*/\1/p' build.zig.zon)
zig=$(find_zig "$need") || fail "upstream needs Zig $need. Install it in ~/.local/zig/ (ziglang.org/download)."
ZIG="$zig" REBUILD_CORE=1 ./scripts/install-mac.sh || fail "build or install failed."
installed=1
git push -q origin main || fail "installed, but the push failed. Run: git push origin main"
echo "Updated. Quit and reopen Ghostty+ when convenient."
