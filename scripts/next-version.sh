#!/bin/sh
# Prints the version the commits since the last release call for, or nothing
# when none of them changes the app. Reads Conventional Commit subjects
# (https://www.conventionalcommits.org):
#
#   feat!: …, fix(x)!: … or a "BREAKING CHANGE:" line   → major  1.4.2 → 2.0.0
#   feat: …                                              → minor  1.4.2 → 1.5.0
#   fix: …, perf: …                                      → patch  1.4.2 → 1.4.3
#   docs, ci, build, chore, refactor, test, style…       → no release
#
# The last release is the newest tag vX.Y.Z reachable from HEAD.
set -eu
cd "$(dirname "$0")/.."

last=$(git describe --tags --abbrev=0 --match 'v[0-9]*.[0-9]*.[0-9]*' 2>/dev/null || true)
if [ -n "$last" ]; then
    range="$last..HEAD"
    current=${last#v}
else
    range=HEAD
    current=0.0.0
fi

subjects=$(git log --format=%s "$range")
bodies=$(git log --format=%b "$range")
[ -n "$subjects" ] || exit 0

if printf '%s\n' "$subjects" | grep -Eq '^[a-z]+(\([^)]*\))?!:' \
    || printf '%s\n' "$bodies" | grep -Eq '^BREAKING[ -]CHANGE:'; then
    bump=major
elif printf '%s\n' "$subjects" | grep -Eq '^feat(\([^)]*\))?:'; then
    bump=minor
elif printf '%s\n' "$subjects" | grep -Eq '^(fix|perf)(\([^)]*\))?:'; then
    bump=patch
else
    exit 0
fi

major=${current%%.*}
rest=${current#*.}
minor=${rest%%.*}
patch=${rest#*.}
case $bump in
    major) echo "$((major + 1)).0.0" ;;
    minor) echo "$major.$((minor + 1)).0" ;;
    patch) echo "$major.$minor.$((patch + 1))" ;;
esac
