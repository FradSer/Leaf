#!/bin/zsh -f
# Sign a reviewed GitHub build without registering this Mac as a public runner.
set -euo pipefail
umask 077
fail() { print -ru2 -- "$1"; exit 1; }
if ! [[ ( $# == 3 && $3 == --sign-only ) || ( $# == 4 && $3 == --keychain && -n $4 ) ]]; then
    fail 'Usage: Tools/Sign-GitHub-Build.command RUN_ID COMMIT_SHA (--sign-only | --keychain PROFILE)'
fi
run=$1
commit=$2
shift 2
[[ $run == <1-> && $commit =~ '^[0-9a-f]{40}$' ]] || fail 'Supply a numeric run ID and full reviewed commit SHA'
[[ -z "${GITHUB_ACTIONS:-}" ]] || fail 'Run on the signing Mac'
root=${0:A:h:h}
repo=repos/FradSer/Leaf
export GH_HOST=github.com GH_PROMPT_DISABLED=1
run_path="$repo/actions/runs/$run"
details=$(gh api "$run_path" --jq '
    select(.head_repository.full_name=="FradSer/Leaf" and .head_branch=="main"
      and (.event=="push" or .event=="workflow_dispatch") and .conclusion=="success"
      and .path==".github/workflows/build.yml") | [.head_sha,.run_attempt] | @tsv')
[[ "$details" == "$commit"$'\t'<1-> ]] || fail 'Expected a successful Build Leaf run on main for that commit'
attempt=${details##*$'\t'}
record=$(gh api "$run_path/artifacts" --jq '
    .artifacts[] | select(.expired==false and (.name | startswith("Leaf-") and contains("-test-arm64-")))
    | [.name, .id, .digest] | @tsv' | awk -v n="$attempt" '$1 ~ ("-test-arm64-" n "$")')
[[ $record =~ '^Leaf-([0-9]+\.[0-9]+\.[0-9]+)-test-arm64-[0-9]+[[:blank:]]([0-9]+)[[:blank:]]sha256:([a-f0-9]{64})$' ]] ||
    fail 'No unique verified test artifact for this attempt'
export LEAF_VERSION=$match[1]
artifact=$match[2]
digest=$match[3]
DEVELOPER_ID_SHA256=${DEVELOPER_ID_SHA256:-$(gh api repos/FradSer/macos-release/environments/release/variables/DEVELOPER_ID_SHA256 --jq .value)}
export DEVELOPER_ID_SHA256
[[ $DEVELOPER_ID_SHA256 =~ '^[[:xdigit:]]{64}$' ]] || fail 'Invalid release certificate pin'

mkdir -p "$root/build"
work=$(mktemp -d "$root/build/release-$run.XXXXXXXX")
export RUNNER_TEMP=$work
cd "$work"
trap 'rm -rf -- "$work/incoming" "$work/artifact.zip"; rmdir "$work" 2>/dev/null || true' EXIT
gh api "$repo/actions/artifacts/$artifact/zip" > artifact.zip
print -r -- "$digest  artifact.zip" | shasum -a 256 -c -
ditto -x -k artifact.zip incoming
LEAF_DIGEST=$(shasum -a 256 incoming/SHA256SUMS | cut -d' ' -f1)
export LEAF_DIGEST
/bin/zsh -f "$root/.github/scripts/notarize.zsh" "$@"
echo "Verified build $commit in $work"
