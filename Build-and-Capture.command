#!/bin/zsh -f
emulate -L zsh
setopt ERR_EXIT NO_UNSET PIPE_FAIL
umask 077
export PATH=/usr/bin:/bin:/usr/sbin:/sbin
cd -P -- "${0:A:h}"
if [[ -z "${DEVELOPER_DIR:-}" && "$(xcode-select -p)" == /Library/Developer/CommandLineTools &&
      -x /Applications/Xcode.app/Contents/Developer/usr/bin/actool ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

fail() {
    print -ru2 -- "Leaf · $*"
    exit 1
}

[[ "$(uname -s)" == Darwin ]] || fail '请在安装了 Xcode 26 或相应命令行工具的 Mac 上运行。'
build="$PWD/build"
[[ ! -L "$build" ]] || fail "无法写入符号链接 $build。"
identity=-
signing=(--timestamp=none)
case "${1:-}" in
    ""|--build-only|--gallery) ;;
    --sandbox)
        build="$build/Sandbox"
        signing+=(--options runtime --entitlements "$PWD/Leaf.entitlements")
        ;;
    --signed|--development)
        issuer='Developer ID Application'
        build="$build/Signed"
        signing=(--options runtime --timestamp)
        if [[ "$1" == --development ]]; then
            issuer='Apple Development'
            build="$PWD/build/Development"
            signing=(--options runtime --timestamp=none)
        fi
        # Select a single matching identity with its private key. Never fall
        # back to ad hoc signing or silently choose a different team.
        matches="$(security find-identity -v -p codesigning | awk -v issuer="$issuer" \
            -v id="${LEAF_SIGNING_IDENTITY:-}" 'index($0, "\"" issuer ": ") &&
            (id == "" || toupper(id) == $2) {print $2}')"
        [[ -n "$matches" ]] || fail "找不到可用的 $issuer 签名身份。请在 Xcode 的 Apple Accounts 中检查证书与私钥。"
        [[ "$matches" != *$'\n'* ]] || fail "有多个 $issuer 签名身份。请用 LEAF_SIGNING_IDENTITY 指定证书的 SHA-1 标识。"
        identity="$matches"
        ;;
    *) fail '用法：Build-and-Capture.command [--build-only | --sandbox | --gallery | --signed | --development]' ;;
esac
os_version="$(sw_vers -productVersion)"
(( ${os_version%%.*} >= 26 )) || fail "需要 macOS 26 或更新版本。当前系统为 $os_version。"

app="$build/Leaf.app"
shots="$build/Screenshots"
log="$build/Build-and-Capture.log"
error_file="$build/Capture-error.txt"
for dest in "$build" "$app" "$shots" "$log" "$error_file"; do
    [[ ! -L "$dest" ]] || fail "无法写入符号链接 $dest。"
done
mkdir -p "$build"
run="$(mktemp -d "$build/.leaf-session.XXXXXXXX")"
exec > >(tee "$log") 2>&1
print -r -- "Leaf · $(date) · macOS $os_version · $(uname -m)"
print -r -- "设备型号 $(sysctl -n hw.model)"
print -r -- "运行日志 $log"
stage=准备
TRAPEXIT() {
    local rc=$?
    if (( rc != 0 )); then
        {
            print -r -- "Leaf 在「$stage」阶段中止，退出码 $rc。"
            [[ ! -s "$run/error.txt" ]] || cat "$run/error.txt"
            print -r -- ""
            print -r -- "请查看 $log"
        } > "$error_file"
        cat "$error_file" >&2
    fi
    return $rc
}

[[ -f Resources/Info.plist && -d Sources && -d Examples && -f Package.resolved ]] || fail '请先完整解压 Leaf 项目，再运行脚本。'
if [[ -e "$app" || -e "$shots" ]]; then
    [[ -f "$build/.leaf-output" ]] || fail 'build 内已有同名内容，请先将它移到别处。'
fi
sdk="$(xcrun --sdk macosx --show-sdk-version)" || fail '找不到 macOS SDK，请确认 Xcode 或命令行工具已就绪。'
(( ${sdk%%.*} >= 26 )) || fail "当前 SDK 为 $sdk，请改用 macOS 26 SDK 或更新版本。"
xcrun --sdk macosx swiftc --version
plutil -lint Resources/Info.plist
[[ "$(plutil -extract CFBundleIdentifier raw Resources/Info.plist)" == leaf.frad.me ]] || fail 'Leaf 的包标识必须为 leaf.frad.me。'

stage=编译
print -r -- "1/3 正在编译 Leaf，使用 macOS $sdk SDK。"
bundle="$run/Leaf.app"
contents="$bundle/Contents"
mkdir -p "$contents/MacOS" "$contents/Resources"
cp -X Resources/Info.plist "$contents/Info.plist"
for resource in Resources/*; do
    [[ "$resource" == Resources/Info.plist ]] || cp -RX "$resource" "$contents/Resources/"
done
cp -RX Examples "$contents/Resources/Examples"
mkdir -p "$contents/SharedSupport/bin"
install -m 755 SharedSupport/bin/leaf "$contents/SharedSupport/bin/leaf"
if xcrun --find actool >/dev/null 2>&1; then
    xcrun actool --compile "$contents/Resources" --app-icon Leaf --platform macosx \
        --target-device mac --minimum-deployment-target 26.0 --warnings --errors \
        --output-format human-readable-text --output-partial-info-plist "$run/icon.plist" "$PWD/Leaf.icon"
    plutil -insert CFBundleIconFile -string Leaf "$contents/Info.plist"
    plutil -insert CFBundleIconName -string Leaf "$contents/Info.plist"
fi
xcrun swift build -c release --disable-index-store --only-use-versions-from-resolved-file --product Leaf
bin="$(xcrun swift build -c release --show-bin-path)"
cp -X "$bin/Leaf" "$contents/MacOS/Leaf"
xcrun strip -x "$contents/MacOS/Leaf"
stage=签名
codesign --force --sign "$identity" "${signing[@]}" "$bundle"
codesign --verify --strict -R='identifier "leaf.frad.me"' "$bundle"
if [[ "$identity" != - ]]; then
    codesign --verify --strict -R='anchor apple generic and identifier "leaf.frad.me"' "$bundle"
    codesign --display --verbose=4 "$bundle" 2>&1 | grep -Fq "Authority=$issuer: " || fail '签名证书类型不符。'
    print -r -- "已验证 $issuer 签名与 leaf.frad.me。"
fi
du -sh "$bundle"

stage=自检
print -r -- "2/3 运行 Leaf --check。"
"$contents/MacOS/Leaf" --check

# Keep prior output in this run's private folder. Never remove a user's existing app.
stage=安装到项目目录
touch "$build/.leaf-output"
if [[ -e "$app" ]]; then
    mv "$app" "$run/previous-app"
fi
mv "$bundle" "$app"
if [[ -e "$error_file" ]]; then
    mv "$error_file" "$run/previous-error.txt"
fi
print -r -- "应用位置 $app"
if [[ "${1:-}" == --build-only || "${1:-}" == --sandbox || "$identity" != - ]]; then
    print -r -- '3/3 构建完成。已跳过启动与截图。'
    exit 0
fi

stage=启动
capture_args=(--leaf-capture "$run/ready.txt")
screens=(Leaf-Light.png Leaf-Dark.png)
if [[ "${1:-}" == --gallery ]]; then
    capture_args+=(--gallery)
    screens+=(Plain.png JSON.png Markdown.png Markdown-Split.png Markdown-Dark.png Markdown-Diagram.png
              Mermaid.png Mermaid-Dark.png Mermaid-Zoom.png
              Mermaid-Horizontal.png GeoJSON.png TopoJSON.png STL.png)
fi
print -r -- "3/3 正在启动独立的 Leaf 实例。保持示例窗口打开，等待系统完成 ${#screens} 张截图。"
open -n "$app" --stderr "$run/stderr.log" --args "${capture_args[@]}"
stage=等待窗口
for (( tick=0; tick<600; tick++ )); do
    [[ ! -s "$run/error.txt" ]] || fail 'Leaf 报告截图错误。'
    if [[ -s "$run/pid" ]] && ! kill -0 "$(<"$run/pid")" 2>/dev/null; then
        fail "Leaf 在完成截图前退出，请检查 $run/stderr.log。"
    fi
    if [[ -s "$run/ready.txt" ]]; then
        stage=窗口截图
    fi
    if [[ -s "$run/complete.txt" ]]; then
        for name in "${screens[@]}"; do
            file="$run/Screenshots/$name"
            [[ -s "$file" ]] || fail "缺少截图 $name。"
            sips -g format "$file" | grep -q 'format: png' || fail "无法验证 $name。"
        done
        if [[ -e "$shots" ]]; then
            mv "$shots" "$run/previous-screenshots"
        fi
        mv "$run/Screenshots" "$shots"
        cat "$run/complete.txt"
        print -r -- "${#screens} 张原生窗口截图已保存到 $shots"
        open -R "$shots/Leaf-Light.png" || print -r -- '请直接在 Finder 中打开截图目录。'
        exit 0
    fi
    sleep 0.1
done
print -r -- "等待 60 秒后仍未完成。请保持 Mac 已解锁并检查系统提示。若 Leaf 已打开，可按 ⇧⌘4 再按空格选择窗口。会话目录 $run" > "$run/error.txt"
fail '等待超时，不会改用全屏截图。'
