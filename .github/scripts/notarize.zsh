# Local Keychain fallback only. The public workflow never loads Apple credentials.
set -euo pipefail
umask 077
fail() { print -ru2 -- "::error::$1"; exit 1; }
[[ "$LEAF_VERSION" =~ '^[0-9]+\.[0-9]+\.[0-9]+$' ]] || fail 'Invalid Leaf version'
[[ "$LEAF_DIGEST" =~ '^[a-f0-9]{64}$' ]] || fail 'Invalid manifest digest'
(
    cd incoming
    print -r -- "$LEAF_DIGEST  SHA256SUMS" | shasum -a 256 -c -
    shasum -a 256 -c SHA256SUMS
)

work=$(mktemp -d "$RUNNER_TEMP/leaf-release.XXXXXXXX")
trap 'rm -rf -- "$work"' EXIT

app="$work/Leaf.app"
ditto -x -k "incoming/Leaf-$LEAF_VERSION-arm64-adhoc.zip" "$work"
codesign --verify --strict --deep -R='identifier "leaf.frad.me"' "$app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = leaf.frad.me
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$LEAF_VERSION"
lipo "$app/Contents/MacOS/Leaf" -verify_arch arm64

[[ "${DEVELOPER_ID_SHA256:-}" =~ '^[[:xdigit:]]{64}$' ]] || fail 'Invalid Developer ID certificate SHA-256'
cert=${(L)DEVELOPER_ID_SHA256}
if [[ -n "${GITHUB_ACTIONS:-}" ]]; then
    fail 'Use the private release service from GitHub Actions'
elif [[ $# == 0 ]]; then
    fail 'Expected --sign-only or --keychain PROFILE'
elif [[ $1 == --keychain && $# == 2 && -n "$2" ]]; then
    notary_args=(--keychain-profile "$2")
elif [[ $1 != --sign-only || $# != 1 ]]; then
    fail 'Expected --sign-only or --keychain PROFILE'
fi

# Match both hashes on the same certificate. codesign selects by SHA-1.
identity=$(security find-certificate -a -Z -c 'Developer ID Application:' |
    awk -v pin="$cert" '/^SHA-256 hash:/ { hit = (tolower($3) == pin) }
        /^SHA-1 hash:/ && hit { print $3 }' | sort -u)
[[ "$identity" =~ '^[[:xdigit:]]{40}$' ]] || fail 'Pinned Developer ID Application certificate unavailable'
security find-identity -v -p codesigning |
    awk -v id="$identity" '$2 == id && /"Developer ID Application: / { found=1 } END { exit !found }' ||
    fail 'The matching private key is unavailable or the signing identity is invalid'
codesign --force --sign "$identity" --options runtime --timestamp "$app"
source "${0:A:h}/distribution.zsh"
verify_signed_app "$app"

if [[ "${1:-}" == --sign-only ]]; then
    mkdir "$work/signed"
    zip="Leaf-$LEAF_VERSION-arm64-signed.zip"
    ditto -c -k --keepParent "$app" "$work/signed/$zip"
    ditto -x -k "$work/signed/$zip" "$work/verify"
    codesign --verify --deep --strict -R="$requirement" "$work/verify/Leaf.app"
    (cd "$work/signed" && shasum -a 256 "$zip" > SHA256SUMS && shasum -a 256 -c SHA256SUMS)
    mv "$work/signed" signed
    echo 'Signed only. Notarization is still required before distribution.'
    exit 0
fi

ditto -c -k --keepParent "$app" "$work/submission.zip"
result=0
xcrun notarytool submit "$work/submission.zip" "${notary_args[@]}" \
    --wait --timeout 35m --no-progress --output-format plist > "$work/notary.plist" || result=$?
if submission=$(plutil -extract id raw "$work/notary.plist" 2>/dev/null); then
    echo "Apple submission $submission"
fi
verdict=$(plutil -extract status raw "$work/notary.plist" 2>/dev/null) || verdict=Unknown
[[ $result == 0 && "$verdict" == Accepted ]] || fail "Notarization did not succeed ($verdict)"
package_accepted_app "$app" "incoming/Leaf-$LEAF_VERSION-source.zip"
