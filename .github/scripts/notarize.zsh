# Only the approved macOS job receives the release environment.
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
keychain="$work/leaf.keychain-db"
cleanup() {
    if [[ -e "$keychain" ]]; then security delete-keychain "$keychain" || true; fi
    rm -rf -- "$work"
}
trap cleanup EXIT

app="$work/Leaf.app"
ditto -x -k "incoming/Leaf-$LEAF_VERSION-arm64-adhoc.zip" "$work"
codesign --verify --strict --deep -R='identifier "leaf.frad.me"' "$app"
test "$(plutil -extract CFBundleIdentifier raw "$app/Contents/Info.plist")" = leaf.frad.me
test "$(plutil -extract CFBundleShortVersionString raw "$app/Contents/Info.plist")" = "$LEAF_VERSION"
lipo "$app/Contents/MacOS/Leaf" -verify_arch arm64

for name in DEVELOPER_ID_SHA256 DEVELOPER_ID_P12_BASE64 DEVELOPER_ID_P12_PASSWORD \
            APP_STORE_CONNECT_KEY_ID APP_STORE_CONNECT_ISSUER_ID APP_STORE_CONNECT_KEY_P8_BASE64; do
    [[ -n "${(P)name:-}" ]] || fail "Missing $name in the release environment"
done
[[ "$DEVELOPER_ID_SHA256" =~ '^[[:xdigit:]]{64}$' ]] || fail 'Invalid Developer ID certificate SHA-256'
print -rn -- "$DEVELOPER_ID_P12_BASE64" | base64 -D > "$work/signing.p12"
print -rn -- "$APP_STORE_CONNECT_KEY_P8_BASE64" | base64 -D > "$work/AuthKey.p8"
unset DEVELOPER_ID_P12_BASE64 APP_STORE_CONNECT_KEY_P8_BASE64

password=$(openssl rand -hex 32)
security create-keychain -p "$password" "$keychain"
security unlock-keychain -p "$password" "$keychain"
security import "$work/signing.p12" -f pkcs12 -P "$DEVELOPER_ID_P12_PASSWORD" \
    -k "$keychain" -T /usr/bin/codesign >/dev/null
unset DEVELOPER_ID_P12_PASSWORD
rm "$work/signing.p12"
security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null
unset password

# Match the public certificate before using its private key. codesign selects by SHA-1.
identity=$(security find-identity -v -p codesigning "$keychain" |
    awk '/"Developer ID Application: / { print $2 }')
[[ "$identity" =~ '^[[:xdigit:]]{40}$' ]] || fail 'Expected exactly one Developer ID Application identity'
cert=$(security find-certificate -c 'Developer ID Application:' -p "$keychain" |
    openssl x509 -outform der | shasum -a 256 | cut -d' ' -f1)
[[ "$cert" = "${(L)DEVELOPER_ID_SHA256}" ]] || fail 'Unexpected Developer ID certificate'
codesign --force --keychain "$keychain" --sign "$identity" --options runtime --timestamp "$app"
security delete-keychain "$keychain"
requirement='anchor apple generic and identifier "leaf.frad.me" and certificate leaf[field.1.2.840.113635.100.6.1.13] exists'
codesign --verify --deep --strict -R="$requirement" "$app"
codesign -d --extract-certificates="$work/cert" "$app" 2>"$work/signature.txt"
[[ "$(shasum -a 256 "$work/cert0" | cut -d' ' -f1)" = "$cert" ]] || fail 'Signing certificate mismatch'
codesign -d --verbose=4 "$app" 2>"$work/signature.txt"
grep -q 'flags=.*runtime' "$work/signature.txt"
grep -q '^Timestamp=' "$work/signature.txt"

ditto -c -k --keepParent "$app" "$work/submission.zip"
result=0
xcrun notarytool submit "$work/submission.zip" --key "$work/AuthKey.p8" \
    --key-id "$APP_STORE_CONNECT_KEY_ID" --issuer "$APP_STORE_CONNECT_ISSUER_ID" \
    --wait --timeout 35m --no-progress --output-format plist > "$work/notary.plist" || result=$?
rm "$work/AuthKey.p8"
if submission=$(plutil -extract id raw "$work/notary.plist" 2>/dev/null); then
    echo "Apple submission $submission"
fi
verdict=$(plutil -extract status raw "$work/notary.plist" 2>/dev/null) || verdict=Unknown
[[ $result == 0 && "$verdict" == Accepted ]] || fail "Notarization did not succeed ($verdict)"
xcrun stapler staple "$app"

mkdir distribution
zip="Leaf-$LEAF_VERSION-arm64.zip"
ditto -c -k --keepParent "$app" "distribution/$zip"
ditto -x -k "distribution/$zip" "$work/verify"
final="$work/verify/Leaf.app"
codesign --verify --deep --strict -R="$requirement" "$final"
xcrun stapler validate "$final"
syspolicy_check distribution "$final"
cp "incoming/Leaf-$LEAF_VERSION-source.zip" distribution/
cd distribution
shasum -a 256 *.zip > SHA256SUMS
shasum -a 256 -c SHA256SUMS
echo "Leaf $LEAF_VERSION · leaf.frad.me · Developer ID verified, Apple notarization accepted and ticket validated." >> "$GITHUB_STEP_SUMMARY"
