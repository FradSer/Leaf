# A SwiftPM AppKit test host can exit with status 0 before Swift Testing finishes.
set -euo pipefail
events=$(mktemp "${RUNNER_TEMP:-$TMPDIR}/leaf-tests.XXXXXXXX")
trap 'rm -f -- "$events"' EXIT

xcrun swift test -c "$1" --only-use-versions-from-resolved-file --no-parallel --jobs 3 \
    --event-stream-output-path "$events"

jq -ers '
    [.[] | select(.kind == "test" and .payload.kind == "function") | .payload.id] as $tests |
    [.[] | select(.payload.kind == "testEnded") | .payload.testID] as $finished |
    if .[-1].payload.kind != "runEnded" or ($tests | length) == 0 or ($tests - $finished | length) > 0
    then error("Swift Testing did not finish every discovered test")
    else "\($tests | length) tests completed" end
' "$events"
