# Shared by the signing and already-signed paths. The caller owns the temporary directory.
requirement='anchor apple generic and identifier "leaf.frad.me" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'

verify_signed_app() {
    local app=$1
    codesign --verify --deep --strict -R="$requirement" "$app"
    [[ "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" == leaf.frad.me ]]
    [[ "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" == "$LEAF_VERSION" ]]
    lipo "$app/Contents/MacOS/Leaf" -verify_arch arm64
    codesign -d --extract-certificates="$work/cert" "$app" 2>"$work/signature.txt"
    [[ "$(shasum -a 256 "$work/cert0" | cut -d' ' -f1)" = "${(L)DEVELOPER_ID_SHA256}" ]] || { echo "Signing certificate mismatch" >&2; exit 1; }
    codesign -d --verbose=4 "$app" 2>"$work/signature.txt"
    grep -q 'flags=.*runtime' "$work/signature.txt"
    grep -q '^Timestamp=' "$work/signature.txt"
}

package_accepted_app() (
    local app=$1
    xcrun stapler staple "$app"

    mkdir distribution
    zip="Leaf-$LEAF_VERSION-arm64.zip"
    ditto -c -k --keepParent "$app" "distribution/$zip"
    ditto -x -k "distribution/$zip" "$work/verify"
    final="$work/verify/Leaf.app"
    codesign --verify --deep --strict -R="$requirement" "$final"
    xcrun stapler validate "$final"
    syspolicy_check distribution "$final"
    if (( $# > 1 )); then cp "$2" distribution/; fi
    cd distribution
    shasum -a 256 *.zip > SHA256SUMS
    shasum -a 256 -c SHA256SUMS
    echo "Leaf $LEAF_VERSION · leaf.frad.me · Developer ID verified, Apple notarization accepted and ticket validated." >> "${GITHUB_STEP_SUMMARY:-/dev/stdout}"
)
