# Run in a clean checkout on the macOS runner.
set -euo pipefail
version=$(plutil -extract CFBundleShortVersionString raw Resources/Info.plist)
[[ $version =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || { echo 'Invalid Leaf version' >&2; exit 1; }
out="$PWD/build/artifacts"
work=$(mktemp -d "${RUNNER_TEMP:-$TMPDIR}/leaf-package.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

./Build-and-Capture.command --build-only
./Build-and-Capture.command --sandbox
git diff --exit-code HEAD -- Package.resolved
mkdir "$out"

package() {
    local app=$1 kind=$2
    local archive="$out/Leaf-$version-arm64-$kind.zip"
    ditto -c -k --keepParent "$app" "$archive"
    ditto -x -k "$archive" "$work/$kind"
    local unpacked="$work/$kind/Leaf.app"
    local contents="$unpacked/Contents"
    codesign --verify --deep --strict -R='identifier "leaf.frad.me"' "$unpacked"
    lipo "$contents/MacOS/Leaf" -verify_arch arm64
    test "$(plutil -extract CFBundleIdentifier raw "$contents/Info.plist")" = leaf.frad.me
    test "$(plutil -extract CFBundleIconName raw "$contents/Info.plist")" = Leaf
    test -s "$contents/Resources/Assets.car"
    test -s "$contents/Resources/Leaf.icns"
    test "$("$contents/SharedSupport/bin/leaf" --version)" = "Leaf $version"
    [[ $("$contents/MacOS/Leaf" --check -AppleLanguages '(zh-Hans)') == 'Leaf 自检通过'* ]]
    [[ $("$contents/MacOS/Leaf" --check -AppleLanguages '(en)') == 'Leaf passed all checks'* ]]
    [[ $("$contents/MacOS/Leaf" --check -AppleLanguages '(fr)') == 'Leaf passed all checks'* ]]
    if [[ $kind == sandbox-adhoc ]]; then
        codesign -d --entitlements - --xml "$unpacked" 2>/dev/null > "$work/entitlements.plist"
        /usr/bin/python3 - "$work/entitlements.plist" <<'PY'
import plistlib, sys
with open("Leaf.entitlements", "rb") as expected, open(sys.argv[1], "rb") as actual:
    if plistlib.load(expected) != plistlib.load(actual):
        sys.exit("Unexpected sandbox entitlements")
PY
    fi
}

package build/Leaf.app adhoc
package build/Sandbox/Leaf.app sandbox-adhoc

# Only versioned files belong in the source archive.
git checkout-index --all --prefix="$work/Leaf/"
ditto -c -k --keepParent "$work/Leaf" "$out/Leaf-$version-source.zip"
ditto -x -k "$out/Leaf-$version-source.zip" "$work/source"
diff -qr "$work/Leaf" "$work/source/Leaf"
test -x "$work/source/Leaf/Build-and-Capture.command"
cd "$out"
shasum -a 256 *.zip > SHA256SUMS
shasum -a 256 -c SHA256SUMS
echo "version=$version" >> "$GITHUB_OUTPUT"
echo "Leaf $version · leaf.frad.me · arm64. Both ad hoc builds are for testing only." >> "$GITHUB_STEP_SUMMARY"
