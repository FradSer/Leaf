# A SwiftPM AppKit test host can exit with status 0 before Swift Testing finishes.
set -euo pipefail
events=$(mktemp "${RUNNER_TEMP:-$TMPDIR}/leaf-tests.XXXXXXXX")
trap 'rm -f -- "$events"' EXIT

# Extract the actual keys, including typed interpolations, during the Debug build.
flags=()
if [[ $1 == debug ]]; then
    strings="$PWD/.build/LeafStrings"
    mkdir -p "$strings"
    flags=(-Xswiftc -emit-localized-strings -Xswiftc -emit-localized-strings-path -Xswiftc "$strings")
fi
xcrun swift test -c "$1" --only-use-versions-from-resolved-file --no-parallel --jobs 3 \
    --event-stream-output-path "$events" "${flags[@]}"

jq -ers '
    [.[] | select(.kind == "test" and .payload.kind == "function") | .payload.id] as $tests |
    [.[] | select(.payload.kind == "testEnded") | .payload.testID] as $finished |
    if .[-1].payload.kind != "runEnded" or ($tests | length) == 0 or ($tests - $finished | length) > 0
    then error("Swift Testing did not finish every discovered test")
    else "\($tests | length) tests completed" end
' "$events"

if [[ $1 == debug ]]; then
    /usr/bin/python3 - "$strings" <<'PY'
import json, re, subprocess, sys
from pathlib import Path

keys = set()
for source in Path("Sources").glob("*.swift"):
    data = json.loads((Path(sys.argv[1]) / (source.stem + ".stringsdata")).read_text())
    keys.update(item["key"] for item in data["tables"].get("Localizable", []))
table = "Resources/zh-Hans.lproj/Localizable.strings"
translations = json.loads(subprocess.check_output(["plutil", "-convert", "json", "-o", "-", table]))
if keys != translations.keys():
    sys.exit(f"Missing or obsolete translations: {sorted(keys ^ translations.keys())}")
for key, text in translations.items():
    if not text.strip() or re.findall(r"%[a-zA-Z@]+", key) != re.findall(r"%[a-zA-Z@]+", text):
        sys.exit(f"Empty translation or mismatched placeholders for {key}")
print(f"{len(keys)} localized strings verified")
PY
fi
