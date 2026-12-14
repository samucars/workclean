#!/bin/sh
# Runs the tests. With only the Command Line Tools installed (no Xcode) there
# is no XCTest, and swift-testing has to be pointed at its framework by hand.
set -e
cd "$(dirname "$0")/.."
frameworks=/Library/Developer/CommandLineTools/Library/Developer/Frameworks
if xcrun --find xctest >/dev/null 2>&1 || [ ! -d "$frameworks/Testing.framework" ]; then
    exec swift test "$@"
fi
exec swift test --disable-xctest --enable-swift-testing \
    -Xswiftc -F"$frameworks" -Xlinker -F"$frameworks" -Xlinker -rpath -Xlinker "$frameworks" "$@"
