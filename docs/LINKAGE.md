# LinkHub 联动协议 v1

适用软件：LitDesk（文献）、ResearchNote（会议笔记）、HydroSpeak（专业英语）、ReviewMe（复盘）。
本文件是几个软件共同遵守的接口，改动前先在这里改，再改各仓库。各仓库 docs/LINKAGE.md 放同一份副本。

## 1. 总体

- 同一台电脑上的软件通过一个本机文件夹交换数据，这个文件夹叫联动目录；再用自定义链接互相打开。
- 默认位置 `<文档>/LinkHub`，Windows 为 `%USERPROFILE%\Documents\LinkHub`。每个软件设置里可以改，几个软件指向同一个文件夹就能联动。
- 每个软件只写自己的文件夹，以及发给别的软件的收件箱条目，不改别人的文件。
- 写文件一律先写同名 `.tmp`，再改名覆盖；读的时候忽略 `.tmp`。
- JSON 用 UTF-8、无 BOM。时间用带时区的 ISO 8601（`2026-12-11T12:06:00+08:00`），日期用 `YYYY-MM-DD`（本地时区）。
- 读的一方忽略不认识的字段和 kind；`format` 或 `version` 不认识的文件整个跳过，不报错崩溃。
- 手机上看不到联动目录。有 OSS 同步的软件（ResearchNote、ReviewMe）在电脑端把联动内容导入自己的数据，再随自己的同步到手机。

软件编号：`litdesk`、`researchnote`、`hydrospeak`、`reviewme`。

## 2. 目录结构

```
LinkHub/
  apps/<app>.json                      每个软件启动时登记
  litdesk/library.json                 LitDesk 文献目录
  litdesk/comparisons.json             LitDesk 对比与归纳结论
  researchnote/papers.json             ResearchNote 文献讨论记录
  activity/<app>/<YYYY-MM>.json        每个软件每月一个活动记录文件
  inbox/<to>/<YYYYMMDD-HHMMSS>-<from>-<6位随机>.json   发给某个软件的条目
  inbox/<to>/done/                     处理完的条目移到这里，保留 30 天
  inbox/<to>/failed/                   处理失败的条目，旁边放同名 .error.txt
```

## 3. 软件登记 `apps/<app>.json`

```json
{"format": "linkhub-app", "version": 1, "app": "litdesk", "name": "LitDesk", "app_version": "2.0.0",
 "scheme": "litdesk", "updated": "2026-12-11T12:00:00+08:00", "accepts": ["paper"]}
```

`accepts` 列出本软件收件箱接受的条目 kind，别的软件据此决定显示哪些“发送到…”按钮。

## 4. 文献引用 PaperRef

所有条目里提到文献都用同一结构，字段都可缺省：

```json
{"doi": "10.1000/xyz123", "enl_id": 12, "title": "…", "first_author": "Zhang", "year": 2021,
 "journal": "…", "citation": "{Zhang, 2021 #12}"}
```

对应规则：先比 DOI（小写，去掉 `https://doi.org/` 前缀），再比 EndNote 记录号 `enl_id`（同一个 EndNote 库），最后比规整后的标题（小写、去标点空白）。

## 5. LitDesk 文献目录 `litdesk/library.json`

LitDesk 每次同步 EndNote 后重写。

```json
{"format": "litdesk-library", "version": 1, "updated": "…", "enl_path": "D:\\desktop\\PaperRead\\DailyRead.enl",
 "papers": [{"uid": "p_…", "enl_id": 12, "doi": "…", "title": "…", "authors": ["Zhang, S.", "…"], "year": 2021,
             "journal": "…", "readnum": "1001", "read": true, "label": "…", "citation": "{Zhang, 2021 #12}",
             "has_pdf": true, "has_md": true, "link": "litdesk://paper?enl=12"}]}
```

`litdesk/comparisons.json`：`{"format": "litdesk-comparisons", "version": 1, "updated": "…", "items": [{"id": 3, "name": "…", "updated": "…", "papers": [PaperRef…], "summary_md": "…", "link": "litdesk://compare?id=3"}]}`

## 6. ResearchNote 讨论记录 `researchnote/papers.json`

沿用 ResearchNote 已有的“导出给 LitDesk”格式 `researchnote-papers` v1（每篇文献带 title、authors、year、venue、doi、endnote_record、note、discussions），ResearchNote 在记录有变化时自动写到这里，不再需要手动导出。

## 7. 活动记录 `activity/<app>/<YYYY-MM>.json`

每个软件把自己每天做了什么写进当月文件，ReviewMe 读所有软件的活动，用在日、周、月、年复盘的汇总栏。软件在活动有变化时重写当月文件，按 `id` 合并，同一条活动重写不会重复。

```json
{"format": "linkhub-activity", "version": 1, "app": "litdesk", "month": "2026-12", "updated": "…",
 "days": {"2026-12-11": [
   {"id": "read-12", "time": "2026-12-11T10:21:00+08:00", "kind": "paper_read", "title": "…",
    "detail": "", "minutes": null, "count": 1, "refs": [PaperRef], "link": "litdesk://paper?enl=12"}]}}
```

| 软件 | kind | 含义 | 主要字段 |
|---|---|---|---|
| litdesk | paper_added | 新加入文献库 | refs |
| litdesk | paper_read | 标记读完（ReadNum 变为已读） | refs |
| litdesk | note | md 要点新写或更新 | refs |
| litdesk | comparison | 新建或更新对比、归纳异同 | title、refs、link |
| researchnote | meeting | 会议或组会记录 | title、minutes、detail |
| researchnote | discussion | 文献讨论 | refs、detail |
| researchnote | todo_done | 完成事项 | title |
| hydrospeak | practice | 练习（精读、口语、听力、写作） | minutes、detail 写练习类型 |
| hydrospeak | sentence | 收藏句子 | count |
| hydrospeak | review | 复习卡片 | count |
| reviewme | review | 提交复盘 | detail 写周期 |

## 8. 收件箱条目 `inbox/<to>/…json`

```json
{"format": "linkhub-item", "version": 1, "id": "a1b2c3d4e5f6", "from": "litdesk", "to": "researchnote",
 "created": "…", "kind": "comparison", "title": "…", "text": "Markdown 正文", "refs": [PaperRef],
 "link": "litdesk://compare?id=3", "extra": {}}
```

| kind | 接收方 | 含义 | extra |
|---|---|---|---|
| note | researchnote | 一条笔记进收件箱 | |
| comparison | researchnote | 对比结论，text 含表格和归纳 | `compare_id` |
| sentence | hydrospeak | 好句子进句子本，text 是原句 | `translation`、`note`、`section` |
| review_note | reviewme | 记入某天或某期复盘 | `date`、`period`（默认 day） |
| signal | reviewme | 信号观察 | `signal`（信号名，可空）、`direction`（利好、中性、利空）、`strength`（1–3） |
| decision | reviewme | 一个决定的草稿，text 写理由 | `confidence`（0–1）、`review_date` |
| paper | litdesk | 请 LitDesk 定位或标记一篇文献 | `action`（open） |

接收方在启动、窗口获得焦点和每 60 秒检查自己的收件箱：导入成功的移到 `done/`，格式不对的移到 `failed/` 并写 `.error.txt`。导入前可以让用户确认，也可以直接放进软件里的“收件箱”列表。

## 9. 链接

| 链接 | 作用 |
|---|---|
| `litdesk://paper?doi=…&enl=…&title=…` | 打开文献详情（按第 4 节规则匹配） |
| `litdesk://compare?id=…` | 打开对比 |
| `litdesk://search?q=…` | 检索 |
| `researchnote://paper?doi=…&enl=…&title=…` | 打开这篇文献的讨论记录 |
| `researchnote://meeting?id=…` | 打开会议 |
| `hydrospeak://paper?enl=…&doi=…` | 精读这篇 |
| `hydrospeak://sentences` | 句子本 |
| `reviewme://review?period=day&date=2026-12-11` | 打开某期复盘，period 取 day、week、month、year、3y、5y、10y |
| `reviewme://decision?id=…` | 打开决定 |
| `reviewme://quick` | 打开今日速填（小窗口只填当天的日复盘） |

参数值用 UTF-8 百分号编码。Windows 上每个软件启动时（设置里可关）在 `HKCU\Software\Classes\<scheme>` 登记：默认值 `URL:<名字> Protocol`，空字符串值 `URL Protocol`，`shell\open\command` 为 `"<exe 路径>" "%1"`。软件只允许单实例，第二次启动把链接转给正在运行的窗口。安卓用 intent-filter 登记同一个 scheme。

## 10. 共享设置

ResearchNote 连接码（`RN1.` + base64url(zlib(JSON))，见 researchnote 仓库 packages/rn_sync/lib/src/connection.dart）里有 OSS 设置（键 `o`）、加密口令（`x`）和大模型设置（`a.llm`）。别的软件可以提供“粘贴 ResearchNote 连接码”导入大模型和 OSS 设置；同一个 bucket 用不同前缀，例如 ReviewMe 用 `reviewme/`。连接码等同密码，只在自己的设备之间传。

## 11. 实现状态

| 软件 | 写 | 读 | 链接 |
|---|---|---|---|
| LitDesk | library、comparisons、activity、发 note/comparison/sentence/review_note | researchnote/papers.json、inbox/litdesk | litdesk:// |
| ResearchNote | researchnote/papers.json、activity | litdesk/library.json、inbox/researchnote | researchnote:// |
| HydroSpeak | activity | inbox/hydrospeak | hydrospeak:// |
| ReviewMe | activity | 所有 activity、inbox/reviewme | reviewme:// |
