#!/bin/bash
# Self-check for update.sh against throwaway local repositories. Builds and installs nothing.
set -euo pipefail
script="$(cd "$(dirname "$0")" && pwd)/update.sh"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name t
git config --global user.email t@example.com
git config --global init.defaultBranch main

printf '#!/bin/sh\necho 0.17.1\n' >"$t/zig"
chmod +x "$t/zig"
export ZIG="$t/zig"

commit() { git -C "$1" add -A && git -C "$1" commit -qm "$2"; }
put() { mkdir -p "$(dirname "$1")" && echo "$2" >"$1"; }
die() { echo "FAIL: $1" >&2; cat "$t/out" >&2; exit 1; }
update() { bash "$f/scripts/update.sh" >"$t/out" 2>&1; }

u="$t/upstream" f="$t/fork"
git init -q "$u"
put "$u/build.zig.zon" '.minimum_zig_version = "0.17.0",'
put "$u/src/a" 1
for x in VOUCHED.td workflows/ci.yml scripts/keep.sh scripts/gone.sh; do put "$u/.github/$x" 1; done
commit "$u" init
git clone -q "$u" "$f"
git -C "$f" rm -qr .github/VOUCHED.td .github/workflows .github/scripts/gone.sh
mkdir -p "$f/scripts"
cp "$script" "$f/scripts/update.sh"
put "$f/scripts/install-mac.sh" "[ ! -e \"$t/break\" ]"
chmod +x "$f/scripts/install-mac.sh"
commit "$f" fork
git clone -q --bare "$f" "$t/origin.git"
git -C "$f" remote set-url origin "$t/origin.git"
git -C "$f" remote add upstream "$u"
origin() { git --git-dir="$t/origin.git" "$@"; }
head_() { git -C "$f" rev-parse HEAD; }

# modify/delete conflicts and new files under .github
for x in VOUCHED.td workflows/ci.yml workflows/new.yml scripts/gone.sh scripts/new.sh scripts/keep.sh; do
  put "$u/.github/$x" 2
done
commit "$u" change
before=$(head_)
touch "$t/break"
update && die "failed build reported success"
[ "$(head_)" = "$before" ] && [ "$(origin rev-parse main)" = "$before" ] || die "failed build not undone"
rm "$t/break"

touch "$f/dirty"
update && die "dirty tree accepted"
rm "$f/dirty"

update || die "update"
got=$(origin ls-tree -r --name-only main .github | tr '\n' ' ')
[ "$got" = ".github/scripts/keep.sh .github/scripts/new.sh " ] || die ".github is: $got"
update && grep -q "Already on the newest" "$t/out" || die "second run"

put "$f/src/a" fork
commit "$f" fork-edit
git -C "$f" push -q origin main
put "$u/src/a" upstream
commit "$u" clash
before=$(head_)
update && die "conflict reported success"
grep -q "src/a" "$t/out" || die "conflict not named"
[ "$(head_)" = "$before" ] && [ -z "$(git -C "$f" status --porcelain)" ] || die "conflict not aborted"

git -C "$f" reset -q --hard HEAD~1 && git -C "$f" push -qf origin main # drop the clashing fork edit
put "$u/build.zig.zon" '.minimum_zig_version = "0.18.0",'
commit "$u" zig
before=$(head_)
HOME="$t" update && die "old zig accepted"
grep -q "needs Zig 0.18.0" "$t/out" && [ "$(head_)" = "$before" ] || die "old zig"
echo OK
