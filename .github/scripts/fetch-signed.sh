# Download a private draft asset, never a tag's public release or a PR artifact.
set -euo pipefail
[[ "$LEAF_VERSION" =~ ^[0-9]+\.[0-9]+\.[0-9]+$ && "$LEAF_SIGNED_SHA256" =~ ^[0-9a-f]{64}$ ]] ||
    { echo 'Expected a version like 0.2.4 and the signing Mac’s lowercase SHA-256.' >&2; exit 1; }
tag="v$LEAF_VERSION"
file="Leaf-$LEAF_VERSION-arm64-signed.zip"
gh release view "$tag" --repo FradSer/Leaf --json isDraft,tagName,assets |
    jq -e --arg tag "$tag" --arg name "$file" --arg digest "sha256:$LEAF_SIGNED_SHA256" '
      .isDraft and .tagName == $tag and
      ([.assets[] | select(.name == $name and .state == "uploaded" and .digest == $digest)] | length == 1)
    ' >/dev/null || { echo 'Expected a draft and exactly one matching signed ZIP.' >&2; exit 1; }
gh release download "$tag" --repo FradSer/Leaf --pattern "$file" --output signed.zip
printf '%s  signed.zip\n' "$LEAF_SIGNED_SHA256" | shasum -a 256 -c -
