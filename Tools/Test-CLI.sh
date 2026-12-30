#!/bin/zsh -f
setopt ERR_EXIT NO_UNSET

sourceCLI=${0:P:h:h}/SharedSupport/bin/leaf
[[ -x $sourceCLI ]]
work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/leaf-cli.XXXXXXXX")
work=${work:P}
trap '/bin/rm -r -- "$work"' EXIT
cd -- "$work"
app="$work/Renamed 叶.app"
cli="$app/Contents/SharedSupport/bin/leaf"
/bin/mkdir -p "${cli:h}" bin docs
/usr/bin/plutil -create binary1 "$app/Contents/Info.plist"
/usr/bin/plutil -insert CFBundleShortVersionString -string 9.8.7 "$app/Contents/Info.plist"

# Replace the launch in the test copy with NUL-delimited argument output.
/usr/bin/sed 's|^exec /usr/bin/open |print -rN -- |' "$sourceCLI" > "$cli"
[[ $(<"$cli") != *'/usr/bin/open'* ]]
/bin/chmod +x "$cli"
/bin/ln -s "../${cli#$work/}" bin/leaf
/bin/ln -s bin/leaf leaf

check() {
    local result
    if ! result=$(./leaf "$@") || [[ $result != "$(print -rN -- "${expected[@]}")" ]]; then
        print -ru2 -- "Unexpected launch arguments for leaf $*"
        exit 1
    fi
}

expected=(-a "$app")
{
    check
    read -r untouched
    [[ $untouched == 'stdin' ]]
} <<< 'stdin'
names=('docs/笔记 #1?.md' 'a*[b]$file' $'two\nlines' '--help')
for name in "${names[@]}" --unknown -; do : > "$name"; done
/bin/ln -s "${names[1]}" shortcut
expected+=("$work/${names[1]}")
check shortcut
expected=(-g -a "$app" "${(@)names:P}")
check -g -- "${names[@]}"
check --background "./${names[1]}" "$work/${names[2]}" -- "${names[3]}" --help
[[ $(./leaf -h) == *--background* && $(./leaf --help) == *--version* ]]
[[ $(./leaf -v) == 'Leaf 9.8.7' && $(./leaf --version) == 'Leaf 9.8.7' ]]

/usr/bin/mkfifo pipe
for bad in missing docs pipe --unknown - '' "file://$work/shortcut"; do
    if ./leaf "${names[1]}" "$bad" > output 2> error || [[ -s output || ! -s error ]]; then
        print -ru2 -- "Expected rejection before launch for ${(q)bad}"
        exit 1
    fi
done
[[ ! -e missing ]]
print -r -- 'Leaf CLI checks passed.'
