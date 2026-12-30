# Leaf 0.2.3

适用于 macOS 26 及以上版本的原生文本编辑器。编辑区使用 Swift、AppKit 与 TextKit 2，工具栏和右下角的文件控件使用系统 Liquid Glass。

[官网与性能实测](https://leaf.frad.me/) · [下载与版本说明](https://github.com/FradSer/Leaf/releases) · [反馈问题](https://github.com/FradSer/Leaf/issues)

Leaf is a native UTF-8 text editor for macOS 26 and later. It includes Markdown reading, a live split preview, four diagram formats and 14 color themes. The interface is in Simplified Chinese. The app identifier is `leaf.frad.me`. [Open files from Terminal](https://leaf.frad.me/en/#terminal).

![Leaf editing Markdown on macOS](Tools/Fixtures/Leaf-Light.png)

## 在 Mac 上运行

使用完整 Xcode 从源码构建，无需开启截图。下载的预构建包仅供 Apple 芯片 Mac 使用，采用临时签名，未经公证。建议按下列步骤在本机编译。

```sh
git clone https://github.com/FradSer/Leaf.git
cd Leaf
/bin/zsh ./Build-and-Capture.command --build-only
open build/Leaf.app
```

## 在终端中使用 leaf

Leaf 采用 [CotEditor 的 cot](https://coteditor.com/cot) 的分发方式。命令随应用提供，由用户选择是否建立符号链接。应用不改动 shell 配置，也不会自行安装外部工具。

先把 Leaf.app 移到固定位置。下面以「应用程序」文件夹为例，若安装在用户目录，把 `/Applications` 换成 `"$HOME/Applications"`。如果已有同名命令，请先用 `command -v leaf` 检查它指向的位置。

```sh
mkdir -p "$HOME/.local/bin"
ln -s /Applications/Leaf.app/Contents/SharedSupport/bin/leaf "$HOME/.local/bin/leaf"
export PATH="$HOME/.local/bin:$PATH"
leaf --version
leaf README.md "Example File.swift"
leaf -g session.json
leaf -- -draft.txt
```

若新终端找不到 `leaf`，可把上面的 `export` 一行加入 `~/.zshrc`。应用留在原位置更新时，链接继续有效。仅当链接指向 Leaf 时才用 `unlink "$HOME/.local/bin/leaf"` 移除。

`leaf` 启动或切回应用。传入一个或多个已有且可读的本地文件，支持绝对路径和相对路径。`-g` 保持终端在前台，`--` 后的文件名可以以短横线开头。命令先检查整批路径，再交给系统打开，不创建缺失文件，不读取标准输入。用 `leaf --help` 查看选项。

## 沙盒构建

运行 `./Build-and-Capture.command --sandbox` 生成 `build/Sandbox/Leaf.app`，使用本地签名、强化运行时和 [App Sandbox](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox)，仅申请用户所选文件的读写权限。可用 `build/Sandbox/Leaf.app/Contents/SharedSupport/bin/leaf README.md` 验证。相邻图片可能因未获访问权限而只显示替代文字。该构建用于本地验证，未提交 Mac App Store。

## 运行截图示例

1. 完整解压工程。在已登录的图形桌面使用 Xcode 26 或更新版本，需 Swift 6.2 及以上版本。首次构建需要联网获取 `Package.resolved` 锁定的 [MermaidKit 2.13.0](https://github.com/2389-research/MermaidKit/tree/v2.13.0)。安装完整 Xcode 后可编译应用图标。
2. 双击 `Build-and-Capture.command`，或在工程目录运行 `/bin/zsh ./Build-and-Capture.command`。脚本先构建 Release、签名、自检，再启动 Leaf 并打开两份示例副本。截图期间请保持窗口打开。
3. 在 `build/Screenshots` 查看 `Leaf-Light.png` 和 `Leaf-Dark.png`。脚本检查窗口、TextKit 2、`NSGlassEffectView` 以及正文与控件的边界，用 ScreenCaptureKit 只截取当前进程的两扇示例窗口。普通启动不会截图。
4. 日常打开 `build/Leaf.app`。应用使用本机临时签名，尚未公证分发。编辑后按 `⌘S` 保存。

运行 `/bin/zsh ./Build-and-Capture.command --gallery` 可截取 15 张示例窗口，包含 Markdown 源码、阅读、并排预览、内嵌图表、Swift、纯文本、JSON、四种 Mermaid 视图、GeoJSON、TopoJSON 和 STL。需要可用的 Metal 设备，底图由系统地图服务加载。脚本只使用随应用提供的示例副本，结束时保留 Markdown 和 Swift 窗口。

构建日志位于 `build/Build-and-Capture.log`。失败时检查 `build/Capture-error.txt`。旧输出保存在当次构建的隐藏会话目录。

## 编辑

- 将指针移到标题上可看到文稿图标和下拉箭头。点按文件名，在系统文稿菜单中改名、加标签、更改位置或锁定文件。新文稿首次按 `⌘S` 选择存储位置，已保存的文稿由系统原位自动保存。用 `⇧⌘S` 复制副本，`⌥⇧⌘S` 另存为。支持系统版本记录的磁盘可从「文件」菜单浏览以前的版本。
- 写作使用居中栏与系统字体。Markdown 标题在显示时分级，标记保留在原文。代码使用等宽字体，按回车延续行首缩进，点按行号选中整行。右下角切换文件模式或跳转行，列号按 UTF-16 计数，悬停可查看编码和换行风格。
- 标题和工具栏共用一行。右侧将文稿视图和导航分组。Markdown 显示视图切换，独立图表文件显示预览按钮，所有文稿都可使用大纲和查找。大纲按需读取前 6,000 行，最多显示 120 项。Markdown 大纲识别井号和下划线式标题，跳过代码围栏里的示例。
- 在「显示 → 自定工具栏…」拖动或移除工具，也可加入「前往行」「专注模式」或拖回默认组。按 `⌥⌘T` 隐藏或显示工具栏。macOS 会保留顺序和显隐选择。专注模式只临时收起当前文稿的工具与底栏，按 `Esc` 恢复。
- `⌘T` 在当前窗口新建标签页，`⌘N` 新建文稿。打开最近使用的文稿会读取系统文稿历史。示例副本和性能测试文件不加入历史。
- `⇧⌘D` 切换专注模式，`⌘L` 前往行，`⇧⌘L` 切换行号，`⌥⌘L` 切换折行，`⌘F` 查找，`⌥⌘F` 查找并替换。Markdown 可用 `⌘B`、`⌘I`、`⌘K` 切换粗体、斜体和行内代码。可同时处理多段选区，按一次 `⌘Z` 即可撤销。

## 字体与颜色主题

选取“Leaf → 设置…”或按 `⌘,`。在“外观”中选择“跟随系统”“浅色”或“深色”，再分别选择两种外观下的主题。下方的 Swift 代码使用编辑器的着色规则，选择即预览。更改会应用到所有窗口并自动保存，按 `⌘W` 或 `Esc` 返回文稿。

“等宽字体”列出本机已安装的等宽字体。更改会应用到代码编辑、行号、Markdown 阅读中的行内代码和代码块，保留个人缩放比例。写作正文继续使用系统字体。所选字体不再可用时，Leaf 会回到系统等宽字体。

默认跟随 macOS，浅色使用 Leaf 晨光，深色使用 Leaf 暮色。“恢复默认设置”可恢复这组配色与系统等宽字体。截图脚本临时为两个示例指定不同外观，不改写偏好。手动调整设置后，两扇示例窗口也会使用新偏好。

另有 GitHub Light、GitHub Dark、Catppuccin Latte、Catppuccin Mocha、Dracula、Nord、Solarized Light、Solarized Dark 以及云白、麦纸、墨夜、深松。开源配色按 Leaf 的着色类别映射，部分色值已为正文、选区和代码块的对比度调整。[上游版本和许可](Resources/Theme-Licenses.txt)

## Markdown 阅读

打开 [深圳湾.md](Examples/深圳湾.md) 或 [潮汐记录.md](Examples/潮汐记录.md)。工具栏的四个选项依次是编辑、并排预览、阅读和图表。窄窗口会自动收起为菜单。按 `Esc` 逐层退出查找、专注或预览。

- `⌥⌘P` 切换并排预览。右侧跟随左侧插入点和滚动结束时的段落，在停笔约 60 或 110 毫秒后更新。右侧可独立滚动、选字、拷贝与查找。
- `⇧⌘R` 切换阅读。用 `⌘+`、`⌘−` 和 `⌘0` 调整或复位字号。阅读使用单独的 TextKit 2 视图，保留原文选区和撤销记录。点击 Mermaid 图表可打开矢量视图，按 `Esc` 返回。
- Foundation 在后台解析标题、引用、列表、表格、链接和代码。宽表按字段折行，Swift、JSON 等代码使用编辑区的词法着色。支持任务标记、常见脚注、页内标题链接和本地图片。本地图片限制为文稿所在目录及子目录的常用位图，单张不超过 32 MiB。远程图片显示替代文字或链接，不自动下载。HTML 保留为文字，部分组合样式与 GitHub 不同。
- 长文按页预览。点页码跳转，或用两侧箭头翻页。每页步长 20,480 个 UTF-16 单元，在前后 4,096 个单元内寻找合适边界。过长的代码围栏、段落或组合字符可能跨页。标题可按需跨页定位，重复标题、脚注、引用定义以当前页为主，另识别文首的简单页内索引。

[综合样例](Tools/Fixtures/Comprehensive.md) 包含五个图表和一张本地实机截图。另一个图片地址使用保留的 `.invalid` 域名，专门验证离线时的替代文字。

## 图表预览

打开 [图表.md](Examples/图表.md)，按 `⇧⌘V` 或点工具栏图表按钮。把插入点移入围栏可预览该图，面板箭头切换上、下一张，点标题回到源码。修改后约 180 毫秒触发刷新。可使用 [GitHub 的四种图表围栏](https://docs.github.com/en/get-started/writing-on-github/working-with-advanced-formatting/creating-diagrams)，也可直接打开对应文件。

短源码的横向图会获得更宽的初始预览，可用 [同步状态.mmd](Examples/同步状态.mmd) 试用。拖动分隔线后，当前文稿窗口记住手动比例。Mermaid 面板显示实际缩放百分比，超长图优先以可读字号打开。点缩放百分比切换实际大小和全图。选中图表时按 `⌘0` 或点双向箭头恢复适合窗口。路径旁没有足够空间时，流程图的分支文字保留原来的底色。编辑同一个流程图时会保留手动缩放和平移位置。有效的 STL 修改会保留旋转和缩放。阅读正文中，内嵌地图与模型将普通滚轮交给正文，按住 `⌥` 滚动或捏合可缩放图形。

| 围栏 | 文件扩展名 | 预览和边界 |
| --- | --- | --- |
| `mermaid` | `.mmd`、`.mermaid` | MermaidKit 本地生成单页矢量图。AppKit 缩放、适合窗口，PDFKit 绘制并支持选取、复制标签文字。上限 128 KiB、50,000 字符，流程图最多 500 条边。 |
| `geojson` | `.geojson` | MapKit 显示点、线、多边形和集合。拖动或缩放地图，点标记查看信息。 |
| `topojson` | `.topojson` | 解码共享弧段、反向索引、缩放和平移后在 MapKit 显示。 |
| `stl` | `.stl` | 仅 ASCII STL。Metal 绘制，拖动或按方向键旋转，滚轮或加减键缩放，双击或按 0 复位。上限 8 MiB、50,000 个三角面，每行 4,096 字节。 |

Mermaid 支持常见流程图、时序图、类图、状态图、实体关系图、饼图等。语法和布局与 GitHub 有差异，`info`、部分样式指令和甘特图标签不完整。需求图的说明最多显示三行。象限图与需求图会尝试避让重叠的标签，过密时仍可能出现交叉或遮挡。

地图数据按经度、纬度排列，每个图块最多 2 MiB、2,000 个几何对象，坐标处理预算为 100,000 个点。TopoJSON 解码和复用弧段都会消耗该预算。地图底图可能通过系统地图服务联网加载。Leaf 不执行文稿脚本。

## 文件与性能

23 种文件模式，未知扩展名按纯文本处理。读写 UTF-8，保留 BOM 与已有换行，回车沿用原文首个换行风格。含空字节或不能按 UTF-8 无损解码的文件会被拒绝。

文件完整解码后编辑。换行索引增量更新，超过 16,777,216 个 UTF-16 单元暂停行号、行跳转、大纲、源码着色和增量搜索，仍可按 `⌘G` 查找下一个匹配。这时 Markdown 图表面板只列当前页的图表。大于 16 MiB 的 ASCII 文件按页存储，首次输入中文只转换相关页。只要一行的 UTF-8 编码超过 4 MiB，中英文文稿也会使用分页存储，按段落边界定位和排版。分页不会改变文件格式。

行号只遍历当前视口。可见段落采用基础词法着色，每段最多 2,400 项，超过 8,192 个 UTF-16 单元的逻辑行跳过着色。打开、粘贴或合并文本时，超过 16,384 字节的行会触发自动折行。手动关掉折行后，编辑器尊重当前选择。折行时只读取布局需要的长行片段，按字形边界切分，保留原文。关闭行号索引后，编辑器会按需定位长段落。手动关闭折行时，超长行需要完整布局。

在分页文稿中向前查找至少 4 个可打印 ASCII 字符时，Leaf 会按换行边界跳过不可能匹配的纯 ASCII 文本块。系统负责确认匹配位置。跨行、正则表达式和含多语言字符的文本块仍用系统查找。

在工程目录执行以下命令。测试覆盖编码、选区、换行索引、分段布局、撤销、语法着色、主题重绘和四类图表。

```sh
export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
xcrun swift test --only-use-versions-from-resolved-file
./Tools/Test-CLI.sh
build/Leaf.app/Contents/MacOS/Leaf --check
/usr/bin/python3 Tools/benchmark.py --runs 10 --large
/usr/bin/python3 Tools/benchmark.py --runs 3 --preview --out build/Preview
/usr/bin/python3 Tools/benchmark.py --runs 10 --stress --only 8MiB-CRLF.json 32MiB-multi.json 18MiB-dense.json --out build/Stress
/usr/bin/python3 Tools/benchmark.py --runs 6 --unicode --out build/Unicode
/usr/bin/python3 Tools/benchmark.py --runs 3 --documents --out build/Documents
/usr/bin/python3 Tools/benchmark.py --runs 3 --documents --preview --out build/NotebookPreview
```

性能测试使用临时文件，每份文稿启动独立进程，在开头、中间和结尾各输入 16 个字符，然后分别撤销三组输入并核对原始字节。`build/Performance` 保存原始样本和汇总。`launch` 从创建进程计至首个窗口提交，`open` 从应用内打开文件计至同一时间点，`insert` 仅计文本插入，`commit` 包含插入、布局和窗口绘制提交，`undo` 从撤销一组输入计至该次绘制提交。测量范围不含物理键盘和显示器扫描延迟。

`--documents` 生成约 322 MiB 的固定测试数据，涵盖多语言 Markdown、144 MiB 日志和约 100 MiB 的单行 JSON。带 `--preview` 时只生成 Markdown。用 `--only 64MiB.md` 可单独测试最长的文稿。输出目录中的 `manifest.json` 记录实际字节数和 SHA-256，`samples.json` 为逐次数据，`summary.csv` 为汇总。
