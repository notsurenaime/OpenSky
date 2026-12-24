#!/bin/zsh
# Runs the offline test suite. Nothing here touches real devices, the microphone or the network.
cd "${0:A:h}/.."
export OPENSKY_HOME="$(mktemp -d)"
log="$OPENSKY_HOME/test.log"
swift test "$@" > "$log" 2>&1; code=$?
grep -E 'error:|✘|recorded an issue|Test run' "$log" | grep -vE 'SwiftDriver|SwiftCompile' | cut -c1-300
rm -rf "$OPENSKY_HOME"
exit $code
