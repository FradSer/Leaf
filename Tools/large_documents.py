"""Generate deterministic, local Leaf stress inputs. Python 3.9+, no dependencies."""
from hashlib import sha256
import json

MIB = 1024 * 1024
MARKS = ("LEAF-BEGIN", "LEAF-MIDDLE", "LEAF-END")
SITES = ("东堤", "潮沟", "北岸", "芦苇湾", "旧码头", "白鹭滩", "石桥", "海草床")
WEATHER = ("晴朗", "薄雾", "阵雨", "多云", "微风", "阴天")
NOTES = (
    "日出前先沿栈道走一遍，在背光处标出水线。阳光越过石桥时，倒影已经断成两段。",
    "西面的水道水色较深，沙洲边缘能看见细小的涟漪。两只白鹭先后飞向内湾。",
    "风向转北，远处的航标在雾里时隐时现。回看连续拍摄的照片，先筛掉受浪花干扰的帧。",
    "高水位时滩面只露出几块青石。等浪尖越过旧木桩，再记录第二组读数。",
    "桥下的光线变得柔和，岸边树影压在水面上。手写记录中的时间取自相机原始文件。",
)
MERMAID = (
    """flowchart TD
    A[抵达测点] --> B{水位稳定?}
    B -->|是| C[记录读数]
    B -->|否| D[稍后重测]
    D --> B
    C --> E[归档]""",
    """sequenceDiagram
    participant Crew
    participant Station
    participant Archive
    Crew->>Station: Request reading
    Station-->>Crew: Water level
    Crew->>Archive: Save observation
    Archive-->>Crew: Confirm""",
    """stateDiagram-v2
    [*] --> Planned
    Planned --> Surveyed
    Surveyed --> Checked
    Checked --> Surveyed: Retry
    Checked --> [*]: Accepted""",
    """classDiagram
    Survey "1" --> "*" Reading
    class Survey {
        +String station
        +collect()
    }
    class Reading {
        +Int level
        +String time
    }""",
)
GEO = {"type": "FeatureCollection", "features": [
    {"type": "Feature", "properties": {"name": "起点"},
     "geometry": {"type": "Point", "coordinates": [113.946, 22.512]}},
    {"type": "Feature", "properties": {"name": "步行记录"},
     "geometry": {"type": "LineString", "coordinates": [
         [113.946, 22.512], [113.957, 22.510], [113.968, 22.514]]}},
]}
TOPO = {"type": "Topology", "transform": {"scale": [0.001, 0.001], "translate": [113.946, 22.506]},
        "objects": {"survey": {"type": "Polygon", "arcs": [[0]], "properties": {"name": "观察区"}}},
        "arcs": [[[0, 0], [20, 0], [-4, 8], [-16, 0], [0, -8]]]}


def tetrahedron():
    vertices = ("0 0 0", "2 0 0", "0 2 0", "0 0 2")
    lines = ["solid beacon"]
    for normal, face in [("0 0 -1", (0, 2, 1)), ("0 -1 0", (0, 1, 3)),
                         ("-1 0 0", (0, 3, 2)), ("0.57735 0.57735 0.57735", (1, 2, 3))]:
        lines += ["  facet normal " + normal, "    outer loop"]
        lines += ["      vertex " + vertices[i] for i in face]
        lines += ["    endloop", "  endfacet"]
    return "\n".join(lines + ["endsolid beacon"])


class Writer:
    def __init__(self, stream, newline):
        self.stream = stream
        self.newline = newline
        self.digest = sha256()
        self.size = self.units = self.breaks = 0
        self.terminated = False
        self.anchors = {}
        self.diagrams = []

    def write(self, text, mark=None):
        if self.newline == "CRLF":
            text = text.replace("\n", "\r\n")
        if mark:
            prefix = text[:text.index(mark)]
            self.anchors[mark] = {
                "byte": self.size + len(prefix.encode()),
                "utf16": self.units + len(prefix.encode("utf-16-le")) // 2,
                "line": self.breaks + prefix.count("\n") + 1,
            }
        data = text.encode()
        self.stream.write(data)
        self.digest.update(data)
        self.size += len(data)
        self.units += len(text.encode("utf-16-le")) // 2
        self.breaks += text.count("\n")
        self.terminated = text.endswith("\n")

    def diagram(self, kind, source):
        tag = source.splitlines()[0] if kind == "mermaid" else kind
        self.diagrams.append({"line": self.breaks + 1, "type": tag})
        self.write(f"```{kind}\n{source}\n```\n\n")


def entry(i):
    site = SITES[i % len(SITES)]
    weather = WEATHER[(i * 7 + i // 5) % len(WEATHER)]
    note = NOTES[(i + i // 7) % len(NOTES)]
    minute = (328 + 17 * i) % 1440
    clock = f"{minute // 60:02}:{minute % 60:02}"
    level = 34 + 73 * i % 173
    photos = 6 + i * 11 % 89
    code = f"S{i:06}"
    text = f"""### {code} · {site} / {clock}

**{weather}** · 水位 `{level} cm` · 已选 {photos} 张。{note}
在[测点索引][index]中找到 *{site}*，对照编号 `IMG_{i:06}.dng`。\x20\x20
第二轮记录由另一位观察员复核，原始文件保留在本地。

"""
    if i % 3 == 0:
        return text + f"""#### 交接清单

- [x] 导出组 {i} 的照片
- [ ] 复核相邻测点
  - {SITES[(i+1) % 8]}的浮标位置
    - 检查方向和比例尺
  - 比对 `{clock}` 前后的环境声

> 记录员 🧑🏽‍🔬\x20\x20
> {NOTES[(i+2) % 5]}
>
> > 标记存疑数据，~~覆盖旧值~~ 保留两次读数。

"""
    if i % 3 == 1:
        return text + f"""| 测点 | 时间 | 高度 (cm) | 状态 |
| :--- | :---: | ---: | --- |
| {site} | {clock} | {level} | 已校准 |
| {SITES[(i+3) % 8]} | {clock} | {level+7} | 待复核 |
| {SITES[(i+6) % 8]} | {clock} | {level-3} | 已记录 |

1. 对照 [观察方法](#method) 和 [原始记录](#survey-index)。
2. 记录偏差，附一段说明。
   1. 采样地点为 {site}。
   2. 非整点样本依次归入最近的半小时。

"""
    if i % 6 == 2:
        return text + f"""```swift
struct Sample{i} {{
    let site = "{site}"
    let level = {level}
    var aboveMark: Bool {{ level > 120 }}
}}
```

"""
    return text + f"""```json
{{
  "id": "{code}",
  "site": "{site}",
  "levels": [{level}, {level+4}, {level-3}],
  "tags": ["{weather}", "low tide", "🌅"]
}}
```

"""


def markdown(w, target):
    w.write("""# LEAF-BEGIN

## Survey index

**潮汐观测手记** · 从潮沟到外海 🌊

[索引](#survey-index) · [观测方法](#method) · 14 May 2026 更新

[index]: #survey-index

## Method

在同一块刻度板前拍摄两次。每次等水面平稳，再读到最接近的厘米。
记录上的 `Cafe\u0301` 与 `Café` 是两种输入方式，保留原始拼写。

""", MARKS[0])
    # Keep figures sparse even in the largest notebook.
    stages = 4 if target < MIB else 8 if target < 12 * MIB else 12
    extras = {1: ("geojson", GEO), 3: ("topojson", TOPO), 6: ("stl", tetrahedron())}
    i = 0
    for k in range(stages):
        if k == stages // 2:
            w.write("## LEAF-MIDDLE\n\n中段复核 · 先看水位差，再检查交接清单。\n\n", MARKS[1])
        w.write(f"## 第 {k+1} 段 · {SITES[k % 8]}\n\n")
        w.diagram("mermaid", MERMAID[k % len(MERMAID)])
        if target == 2 * MIB and k in extras:
            kind, body = extras[k]
            w.diagram(kind, body if kind == "stl" else json.dumps(body, ensure_ascii=False, indent=2))
        while w.size < target * (k + 1) // stages - 450:
            w.write(entry(i))
            i += 1
    w.write("## LEAF-END\n\n观测完成。回到[测点索引][index]核对编号。\n", MARKS[2])
    return {"entries": i, "diagrams": w.diagrams}


def event(i):
    sec, ms = divmod(43 * i, 1000)
    clock = f"{sec // 3600:02}:{sec // 60 % 60:02}:{sec % 60:02}.{ms:03}"
    op = ("fetch", "decode", "crop", "archive")[i % 4]
    status = "WARN retry" if i % 157 == 0 else "INFO ok"
    return (f"2026-05-14T{clock}Z {status} id={i:08} station={i % 97:02} "
            f"job={op} frame=IMG_{i:08}.dng size={8192 + i * 719 % 920000} elapsed={i * 17 % 638}ms\n")


def telemetry(w, target):
    i = 0
    for k, mark in enumerate(MARKS):
        until = target * k // 2
        while w.size < until:
            batch = min(256, max(1, (until - w.size) // 125))
            w.write("".join(event(n) for n in range(i, i + batch)))
            i += batch
        w.write(event(i).replace("id=", mark + " id="), mark)
        i += 1
    return {"events": i}


def minified(w, target):
    encode = json.JSONEncoder(ensure_ascii=False, separators=(",", ":")).encode
    w.write('{"begin":"LEAF-BEGIN","readings":[', MARKS[0])
    i = 0
    for k in (1, 2):
        until = target * k // 2
        while w.size < until:
            batch = min(256, max(1, (until - w.size) // 205))
            rows = [{"id": n, "station": SITES[n % 8], "weather": WEATHER[n % 6],
                     "caption": NOTES[n % 5], "levels": [n % 87, n % 43, n % 109],
                     "tags": ["Bay 🏝️", "Cafe\u0301", "👩🏽‍🔬"], "verified": n % 9 != 0}
                    for n in range(i, i + batch)]
            w.write(("," if i else "") + encode(rows)[1:-1])
            i += batch
        if k == 1:
            w.write(',{"checkpoint":"LEAF-MIDDLE"}', MARKS[1])
    w.write('],"end":"LEAF-END"}', MARKS[2])
    return {"readings": i, "checkpoints": 1}


def generate(output, *, only=None, preview=False):
    jobs = [(name + ".md", n, markdown, newline) for name, n, newline in (
        ("256KiB", MIB // 4, "LF"), ("2MiB", 2 * MIB, "LF"),
        ("12MiB", 12 * MIB, "CRLF"), ("64MiB", 64 * MIB, "LF"))]
    jobs += [("144MiB.log", 144 * MIB, telemetry, "LF"), ("100MiB.json", 100 * MIB, minified, "none")]
    files = []
    for name, target, generator, newline in jobs:
        if (preview and not name.endswith(".md")) or (only and name not in only):
            continue
        with (output / name).open("xb") as stream:
            w = Writer(stream, newline)
            structure = generator(w, target)
        files.append({"name": name, "bytes": w.size, "utf16": w.units,
                      "lines": w.breaks + int(not w.terminated), "newline": newline,
                      "sha256": w.digest.hexdigest(), "anchors": w.anchors, **structure})
        print(name, w.size, "bytes", flush=True)
    meta = {"encoding": "UTF-8 without BOM", "offsets": "Zero-based byte and UTF-16 offsets. Lines start at 1 and exclude a final empty row.",
            "markdown": "Chinese and English survey notes, emoji, combining marks, links, hard and soft breaks, nested lists and quotes, tasks, tables, Swift and JSON fences.",
            "log": "ASCII telemetry with monotonic times, frame identifiers, operations and warnings.",
            "json": "A single compact JSON object with multilingual observations, nested arrays and one checkpoint. No line terminator.",
            "total_bytes": sum(f["bytes"] for f in files), "files": files}
    return meta
