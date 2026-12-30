#!/bin/bash
# Self-check for auto-update.sh against throwaway local repositories. Builds and installs nothing.
set -euo pipefail
script="$(cd "$(dirname "$0")" && pwd)/auto-update.sh"
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
export GIT_CONFIG_GLOBAL="$t/gitconfig" GIT_CONFIG_NOSYSTEM=1
git config --global user.name t
git config --global user.email t@example.com
git config --global init.defaultBranch main

mkdir "$t/bin"
printf '#!/bin/sh\necho "$@" >>"%s/notes"\n' "$t" >"$t/bin/osascript"
printf '#!/bin/sh\necho 0.17.1\n' >"$t/bin/zig"
printf '#!/bin/sh\n' >"$t/bin/msgfmt"
chmod +x "$t"/bin/*
export PATH="$t/bin:$PATH" ZIG="$t/bin/zig" UPDATE_DIR="$t/update"

commit() { git -C "$1" add -A && git -C "$1" commit -qm "$2"; }
put() { mkdir -p "$(dirname "$1")" && echo "$2" >"$1"; }
die() { echo "FAIL: $1" >&2; cat "$t/out" >&2; exit 1; }
update() { bash "$script" run >"$t/out" 2>&1; }

u="$t/upstream" f="$t/fork"
git init -q "$u"
put "$u/build.zig.zon" '.minimum_zig_version = "0.17.0",'
put "$u/src/a" 1
put "$u/.github/VOUCHED.td" 1
put "$u/.github/workflows/ci.yml" 1
put "$u/.github/scripts/keep.sh" 1
put "$u/.github/scripts/gone.sh" 1
commit "$u" init
git clone -q "$u" "$f"
git -C "$f" rm -qr .github/VOUCHED.td .github/workflows .github/scripts/gone.sh
put "$f/scripts/install-mac.sh" "echo \"rebuild=\$REBUILD_CORE\" >>\"$t/builds\"; [ ! -e \"$t/break\" ]"
chmod +x "$f/scripts/install-mac.sh"
commit "$f" fork
git clone -q --bare "$f" "$t/origin.git"
git clone -q "$t/origin.git" "$t/update/repo"
git -C "$t/update/repo" remote add upstream "$u"
origin() { git --git-dir="$t/origin.git" "$@"; }

# modify/delete conflicts and new files under .github
for x in VOUCHED.td workflows/ci.yml workflows/new.yml scripts/gone.sh scripts/new.sh scripts/keep.sh; do
  put "$u/.github/$x" 2
done
put "$u/macos/m" 1
commit "$u" change
touch "$t/break"
before=$(origin rev-parse main)
update && die "failed build reported success"
[ "$(origin rev-parse main)" = "$before" ] || die "pushed after a failed build"
rm "$t/break"
update || die "merge"
got=$(origin ls-tree -r --name-only main .github | tr '\n' ' ')
[ "$got" = ".github/scripts/keep.sh .github/scripts/new.sh " ] || die ".github is: $got"
[ "$(tail -n1 "$t/builds")" = rebuild=1 ] || die "first install must rebuild the core"

n=$(wc -l <"$t/builds")
update || die "idle run"
[ ! -s "$t/out" ] && [ "$(wc -l <"$t/builds")" = "$n" ] || die "idle run was not quiet"

put "$u/macos/m" 2
commit "$u" macos
update || die "macos-only"
[ "$(tail -n1 "$t/builds")" = rebuild= ] || die "macos-only change rebuilt the core"

put "$u/build.zig.zon" '.minimum_zig_version = "0.18.0",'
commit "$u" zig
HOME="$t" update && die "old zig accepted"
grep -q "Zig 0.18.0 is needed" "$t/notes" || die "no zig notification"

git -C "$f" pull -q "$t/origin.git" main
put "$f/src/a" fork
commit "$f" fork-edit
git -C "$f" push -q "$t/origin.git" main
put "$u/src/a" upstream
commit "$u" clash
before=$(origin rev-parse main)
update && die "conflict reported success"
grep -q "Merge conflict with upstream in src/a" "$t/notes" || die "no conflict notification"
[ "$(origin rev-parse main)" = "$before" ] || die "pushed a conflict"
[ ! -e "$t/update/lock" ] || die "lock left behind"
echo OK
