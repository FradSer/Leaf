# 深圳湾晨潮观测

**东堤样线 B17** · 2026 年 5 月 14 日 · Field log 042

清晨六点，潮水刚退过第二级石阶。我们沿堤向东走了三站，拍下水尺和滩面的变化。中站一度被浪花遮住，补拍后才看清刻度。

[现场记录](#field-notes) · [数据交接](#handoff) · [附录](#appendix)

> 本卷为联合观测演练。水位以本次架设的标尺零点为准，地图坐标仅供路线复核。

## Field notes

The crew visited three stations in one hour. Glare obscured the gauge at station B, so the team took a second exposure.

🌅 06:10，东堤起点。相机时钟与记录仪相差两秒。
回看画面时，先用靠岸的白色浮标对齐两个时间轴。

记录员　林岚 🧑🏽‍🔬\
复核员　周遥 👩‍💻\
采样窗　06:10–07:10（UTC+8）

### 水尺与相机

这次交接需**同时保留 *原始读数* 和复核结论**。中站的 ~~143 cm~~ 已改为 **134 cm**，原片留在 `B17/0640/RAW`。[^correction]

#### 现场分工

1. 在木桩旁固定三脚架。
   1. 将镜头中心对准水尺。
   2. 拍一张包含整根木桩的环境照。
2. 每隔三十分钟记录一次。
   - [x] 确认浮标在取景框内
   - [x] 保存读数和拍摄时间
     - [x] 复查中站的反光
     - [ ] 归还防水记录板
3. 把原片和校对表分别交给复核员。

##### 读数方法

> 浪尖掠过刻度时，先等水线稳定。
>
> > 06:40 复核记录\
> > 同一机位的第二张照片里，水线落在 130 与 140 之间，靠近 134。

###### 文件名与字符

标牌上的 `Café` 与记录板上的 `Café` 看起来相同。前者使用单个 é，后者由 e 和组合重音符构成。文件名里的 \*、\_、\[旧\] 与 \# 都按原字符抄录。代码中的反引号写作 `` `B17` ``。

***

观测结果
========

三站读数在一小时内下降 **29 cm**。相邻两站分别下降 14 和 15 cm。沿途更换了测点，不能据此推算单站退潮速度。

水位与影像
----------

| 站点 | 时间 | 水位 (cm) | 复测 (cm) |
| :--- | :---: | ---: | ---: |
| A · 石阶 | 06:10 | 148 | |
| B · 木桩 | 06:40 | 134 | 134 |
| C · 滩口 | 07:10 | 119 | |

| 影像 | 处理 | 备注 |
| :--- | :---: | :--- |
| `B17-A` | 收录 | 水尺清晰，白色浮标位于画面左下。 |
| `B17-B` | 复核 | 水面反光横跨两格刻度。第二次曝光缩短一档后，能看清木桩靠海一侧的水线。两张照片按原拍摄顺序保留，归档标签为「原片 \| 复核」。 |
| `B17-C` | 收录 | 参见[现场记录](#field-notes)。 |

## Handoff

采集端按本地时间写入照片名，交换文件使用带时区的时间。下面的 Swift 片段用于核对读数是否按站点依次下降。

```swift
let readings = [148, 134, 119]
let drops = zip(readings, readings.dropFirst()).map { $0.0 - $0.1 }
print(drops)  // [14, 15]
```

~~~json
{
  "transect": "B17",
  "station": "B",
  "at": "2026-05-14T06:40:00+08:00",
  "level_cm": 134,
  "verified": true,
  "frames": ["B17-B-01", "B17-B-02"],
  "note": "逆光，复核成功 ✅"
}
~~~

### 采集与签收

每一站都要收到归档回执。网络中断时，记录仪保留本地副本，恢复连接后再继续。

```mermaid
sequenceDiagram
    autonumber
    actor Crew as 记录员
    participant Logger as 记录仪
    participant Desk as 复核台
    participant Vault as 档案库
    Crew->>Logger: 开始样线 B17
    Note over Crew,Logger: 校准设备时钟
    loop 每个测点
        Crew->>Logger: 提交水位与照片
        Logger->>Desk: 发送原始记录
        alt 刻度可读
            Desk-->>Logger: 确认读数
        else 画面反光
            Desk-->>Crew: 请求补拍
            Crew->>Desk: 补交同机位照片
            Desk-->>Logger: 返回复测值
        end
        Logger->>Vault: 保存原片与复核记录
        Vault-->>Logger: 返回归档编号
        Logger-->>Crew: 显示签收状态
    end
    Crew->>Desk: 结束采集
    Desk-->>Crew: 交付汇总表
```

### 异常读数的去向

中站经过补拍和双人复核，最终进入正式记录。无法确认的样本留在待查清单。

```mermaid
flowchart TD
    A[接收原片] --> B{时间完整吗}
    B -->|否| C[核对相机时钟]
    B -->|是| D{水尺清晰吗}
    C --> E{能恢复时间吗}
    E -->|能| D
    E -->|不能| F[标记待查]
    D -->|否| G[补拍同一机位]
    D -->|是| H[独立读数]
    G --> I{水线可辨吗}
    I -->|可辨| H
    I -->|仍模糊| F
    H --> J{两人读数一致吗}
    J -->|是| K[写入汇总表]
    J -->|否| L[交第三人复核]
    L --> M{有明确结论吗}
    M -->|有| K
    M -->|无| F
    F --> N[签收清单]
    K --> N
```

### 样线与责任区

路线从石阶经过木桩，抵达滩口。坐标按经度、纬度排列，字段含义见 [GeoJSON 规范][geo]。

```geojson
{
  "type": "FeatureCollection",
  "features": [
    {
      "type": "Feature",
      "properties": {"name": "B · 木桩", "description": "06:40 / 134 cm"},
      "geometry": {"type": "Point", "coordinates": [113.954, 22.509]}
    },
    {
      "type": "Feature",
      "properties": {"name": "B17 东堤样线"},
      "geometry": {
        "type": "LineString",
        "coordinates": [[113.949, 22.508], [113.954, 22.509], [113.959, 22.511]]
      }
    }
  ]
}
```

木桩位于东西两区的公共边上。两区共用第 2 条弧，东区沿相反方向引用该弧。

```topojson
{
  "type": "Topology",
  "transform": {"scale": [0.001, 0.001], "translate": [113.948, 22.506]},
  "objects": {
    "west": {"type": "Polygon", "arcs": [[0, 1, 2]]},
    "east": {"type": "Polygon", "arcs": [[3, -2]]}
  },
  "arcs": [
    [[0, 0], [6, 0]],
    [[6, 0], [0, 6]],
    [[6, 6], [-6, 0], [0, -6]],
    [[6, 0], [6, 0], [0, 6], [-6, 0]]
  ]
}
```

### 机位标记

三棱锥的三个直角边各长 2 cm。将底面贴在记录板上，尖端标示相机朝向。

```stl
solid beacon
  facet normal 0 0 -1
    outer loop
      vertex 0 0 0
      vertex 0 2 0
      vertex 2 0 0
    endloop
  endfacet
  facet normal 0 -1 0
    outer loop
      vertex 0 0 0
      vertex 2 0 0
      vertex 0 0 2
    endloop
  endfacet
  facet normal -1 0 0
    outer loop
      vertex 0 0 0
      vertex 0 0 2
      vertex 0 2 0
    endloop
  endfacet
  facet normal 0.57735 0.57735 0.57735
    outer loop
      vertex 2 0 0
      vertex 0 2 0
      vertex 0 0 2
    endloop
  endfacet
endsolid beacon
```

---

## Appendix

### 归档附件

交接时保留了本地编辑窗口的截图。云图由气象组单独保管，离线副本只列图名。

![Leaf screenshot](Leaf-Light.png)

![东堤上空气象云图，06:30，远程附件](https://images.example.invalid/b17/clouds.png)

### 原件摘录

以下为旧版手册中的标注示例，保留围栏本身，方便下次核查格式。

````text
```mermaid
flowchart LR
    Draft --> Review
```
````

旧设备的交接字段为 <span lang="en">Field copy</span>。原始标签随记录一并留存。

<details>
<summary>校对备注</summary>
保留第一次曝光的文件。
</details>

参考网址 <https://geojson.org/>。拓扑格式说明见 [TopoJSON](https://github.com/topojson/topojson-specification)。

[geo]: https://www.rfc-editor.org/rfc/rfc7946 "The GeoJSON Format"

[^correction]: 复核员对照 06:40:12 和 06:40:18 的照片，确认记录板上十位与个位曾被抄反。

___

**B17 · 交接完成** — LEAF-END
