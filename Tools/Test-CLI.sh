#!/bin/zsh -f
setopt ERR_EXIT NO_UNSET

sourceCLI=${0:P:h:h}/SharedSupport/bin/leaf
[[ -x $sourceCLI ]]
work=$(/usr/bin/mktemp -d "${TMPDIR:-/tmp}/leaf-cli.XXXXXXXX")
work=${work:P}
trap '/bin/rm -r -- "$work" </dev/null' EXIT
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
/bin/chmod 400 "${names[1]}"
/bin/ln -s "${names[1]}" shortcut
expected+=("$work/${names[1]}")
check shortcut
expected=(-g -a "$app" "${(@)names:P}")
check -g -- "${names[@]}"
check --background "./${names[1]}" "$work/${names[2]}" -- "${names[3]}" --help
[[ $(./leaf -h) == *--background* && $(./leaf --help) == *--version* ]]
[[ $(./leaf -v) == 'Leaf 9.8.7' && $(./leaf --version) == 'Leaf 9.8.7' ]]
[[ $(LC_ALL= LC_MESSAGES= LANG=zh_CN.UTF-8 ./leaf -h) == *'显示此帮助'* ]]
[[ $(LC_ALL= LC_MESSAGES=en_US.UTF-8 LANG=zh_CN.UTF-8 ./leaf --help) == *'Show this help'* ]]
[[ $(LC_ALL=zh_CN.UTF-8 LC_MESSAGES=en_US.UTF-8 ./leaf --help) == *'显示此帮助'* ]]
[[ $(LC_ALL=de_DE.UTF-8 ./leaf -h) == *'Show this help'* ]]
if LC_ALL=zh_CN.UTF-8 ./leaf --unknown > output 2> error; then exit 1; fi
[[ ! -s output && $(<error) == *'未知选项 --unknown'* ]]
if LC_ALL=en_US.UTF-8 ./leaf --unknown > output 2> error; then exit 1; fi
[[ ! -s output && $(<error) == *'Unknown option --unknown'* ]]

/usr/bin/mkfifo pipe
invalid=(missing docs pipe --unknown - '' "file://$work/shortcut")
/bin/chmod 000 "${names[1]}"
[[ -r ${names[1]} ]] || invalid+=("${names[1]}" shortcut)
for bad in "${invalid[@]}"; do
    if ./leaf "${names[2]}" "$bad" > output 2> error || [[ -s output || ! -s error ]]; then
        print -ru2 -- "Expected rejection before launch for ${(q)bad}"
        exit 1
    fi
done
[[ ! -e missing ]]
print -r -- 'Leaf CLI checks passed.'
