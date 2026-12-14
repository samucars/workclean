#!/bin/sh
# Builds a throwaway tree for trying the app's cleaning without touching real
# work: a git repository with clean, dirty, unpushed and locked worktrees, a
# vanished worktree, node_modules folders and a project without git.
# Prints the path of a config file; run the app against it with
#
#     WORKCLEAN_CONFIG=<that file> build/WorkClean.app/Contents/MacOS/WorkCleanBar
#
# Everything lives under $TMPDIR; delete the folder when done.
set -eu

root=$(mktemp -d "${TMPDIR:-/tmp}/workclean-fixture-XXXXXX")
root=$(cd "$root" && pwd -P)
work="$root/work"
mkdir -p "$work" "$root/remotes"

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
unset GIT_DIR GIT_WORK_TREE GIT_INDEX_FILE GIT_COMMON_DIR 2>/dev/null || true
g() { git -c user.name=Fixture -c user.email=fixture@example.com -c commit.gpgsign=false "$@"; }

# node_modules with <kilobytes> of incompressible data beside a package.json.
modules() {
    mkdir -p "$1/node_modules/pkg"
    [ -f "$1/package.json" ] || printf '{"name":"fixture"}\n' > "$1/package.json"
    dd if=/dev/urandom of="$1/node_modules/pkg/index.js" bs=1024 count="$2" 2>/dev/null
}

repo="$work/loja"
g init -q --bare -b main "$root/remotes/loja.git"
g init -q -b main "$repo"
printf 'fixture\n' > "$repo/README.md"
printf 'node_modules/\n.env\n' > "$repo/.gitignore"
printf '{"name":"loja"}\n' > "$repo/package.json"
g -C "$repo" add .
g -C "$repo" commit -q -m first
g -C "$repo" remote add origin "$root/remotes/loja.git"
g -C "$repo" push -q -u origin main
modules "$repo" 900

# Clean: nothing to lose, but it holds a git-ignored .env.
g -C "$repo" worktree add -q -b wt-clean "$work/wt-clean"
printf 'SECRET=1\n' > "$work/wt-clean/.env"
modules "$work/wt-clean" 700

# Dirty: a changed file and an untracked one.
g -C "$repo" worktree add -q -b wt-dirty "$work/wt-dirty"
printf 'edited\n' >> "$work/wt-dirty/README.md"
printf 'draft\n' > "$work/wt-dirty/notes.txt"
modules "$work/wt-dirty" 500

# A commit that exists nowhere else.
g -C "$repo" worktree add -q -b wt-unpushed "$work/wt-unpushed"
printf 'work\n' > "$work/wt-unpushed/feature.txt"
g -C "$work/wt-unpushed" add feature.txt
g -C "$work/wt-unpushed" commit -q -m "only here"

# Locked: never removed.
g -C "$repo" worktree add -q -b wt-locked "$work/wt-locked"
g -C "$repo" worktree lock "$work/wt-locked"
modules "$work/wt-locked" 300

# Its folder was deleted by hand; git still lists it.
g -C "$repo" worktree add -q -b wt-gone "$work/wt-gone"
rm -rf "$work/wt-gone"

# A Node project that is not a repository.
modules "$work/painel" 1200

cat > "$root/config.json" <<JSON
{
  "roots": ["$work"],
  "caches": false,
  "staleDays": 0,
  "minBytes": 0,
  "scanIntervalHours": 0
}
JSON
echo "$root/config.json"
