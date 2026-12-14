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
- 手机上看不到联动目录。有 OSS 同步的软件（ResearchNote、ReviewMe）在电脑端把联动内容导入自己的数据，再随自己的同步到手机。HydroSpeak 由电脑版或 HydroSpeak Hub 导入（见第 8 节 vocab），经 Hub 同步到手机。

软件编号：`litdesk`、`researchnote`、`hydrospeak`、`reviewme`、`interviewmate`（InterviewMate 会议同传）。

## 2. 目录结构

```
LinkHub/
  apps/<app>.json                      每个软件启动时登记
  litdesk/library.json                 LitDesk 文献目录
  litdesk/comparisons.json             LitDesk 对比与归纳结论
  researchnote/papers.json             ResearchNote 文献讨论记录
  reviewme/plan.json                   ReviewMe 当前目标、本周计划和习惯（只读，给别的软件显示）
  hydrospeak/words.json                HydroSpeak 认识的词和正在学的词（LitDesk 挑生词时跳过、标出）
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
| researchnote | daily_log | 写科研日志 | title 写第一行，detail 写摘要，link 为 `researchnote://entry?id=day-YYYY-MM-DD` |
| researchnote | question_resolved | 问题得到解答 | title 写问题，detail 写答案 |
| hydrospeak | practice | 练习（精读、口语、听力、写作） | minutes、detail 写练习类型 |
| hydrospeak | sentence | 收藏句子 | count |
| hydrospeak | review | 复习卡片 | count |
| hydrospeak | words | 单词本学新词、标认识 | count，detail 写单词本名 |
| reviewme | review | 提交复盘 | detail 写周期 |
| reviewme | task_done | 完成一项计划 | title，detail 写所属目标 |
| reviewme | habit | 习惯打卡 | title 写习惯名，count |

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
| question | researchnote | 一个要问的问题进 ResearchNote 的待问 | `person`（要问的人的名字，可空） |
| action | researchnote | 一项行动进 ResearchNote | `due`（日期，可空）、`owner`（负责人名字，可空） |
| transcript | researchnote | 一场会议的逐句记录（InterviewMate 同传结束后发），text 是 Markdown | `started`、`ended`（ISO 时间）、`meeting`（ResearchNote 会议 id，可空）、`lang`（如 `en>zh`） |
| sentence | hydrospeak | 好句子进句子本，text 是原句 | `translation`、`note`、`section` |
| vocab | hydrospeak | 生词表进单词本（电脑和手机都能学） | `list_id`、`list`、`level`、`items`（见下） |
| review_note | reviewme | 记入某天或某期复盘 | `date`、`period`（默认 day） |
| signal | reviewme | 信号观察 | `signal`（信号名，可空）、`direction`（利好、中性、利空）、`strength`（1–3） |
| decision | reviewme | 一个决定的草稿，text 写理由 | `confidence`（0–1）、`review_date` |
| task | reviewme | 一项待办进 ReviewMe 的计划（先进收件箱，确认后加入） | `due`（日期，可空）、`period`（day、week、month，默认 week）、`goal`（目标名，可空） |
| paper | litdesk | 请 LitDesk 定位或标记一篇文献 | `action`（open） |

接收方在启动、窗口获得焦点和每 60 秒检查自己的收件箱：导入成功的移到 `done/`，格式不对的移到 `failed/` 并写 `.error.txt`。导入前可以让用户确认，也可以直接放进软件里的“收件箱”列表。

ResearchNote 收到的条目：note、comparison 进收件箱并关联 refs 里的文献；question 进待问，`person` 按姓名或别名对上人物；action 进行动，带截止日和负责人；transcript 放进时间重叠的会议（`meeting` 指定时直接放进去，都没有就新建一场已结束的会议），作为一条记录，可以再让 AI 整理出决定、行动和问题。条目都带来源软件的标签和 `link`，在记录页可以点回去。

ReviewMe 计划 `reviewme/plan.json`（ReviewMe 在计划、目标或打卡变化时重写）：

```json
{"format": "reviewme-plan", "version": 1, "updated": "…", "today": "2026-12-11",
 "goals": [{"id": "…", "title": "…", "horizon": "year", "area": "科研", "progress": 0.4, "due": "2026-12-31", "link": "reviewme://goal?id=…"}],
 "week": {"period": "2026-W50", "start": "2026-12-07", "end": "2026-12-13", "done": 3, "total": 7,
          "items": [{"id": "…", "title": "…", "goal": "…", "due": "2026-12-11", "done": false, "today": true, "link": "reviewme://plan?period=week&date=2026-12-11"}]},
 "habits": [{"id": "…", "name": "…", "today": true, "week_count": 4, "week_target": 5, "streak": 6}]}
```

别的软件可以在首页显示“本周重点”和今天的待办；要加待办用收件箱 `task` 条目。

HydroSpeak 生词表 `vocab`（LitDesk 从论文里挑生词发给 HydroSpeak）：

```json
{"format": "linkhub-item", "version": 1, "id": "…", "from": "litdesk", "to": "hydrospeak", "created": "…",
 "kind": "vocab", "title": "生词表：<文献标题或对比名>", "text": "", "refs": [PaperRef…], "link": "litdesk://paper?enl=12",
 "extra": {"list_id": "paper-12", "list": "<词表名>", "level": 2,
   "items": [{"key": "evapotranspiration", "kind": "term", "text": "evapotranspiration", "zh": "蒸散发", "ipa": "…",
              "rank": 0, "forms": ["evapotranspiration"], "count": 7, "example": "<论文原句>", "page": 3, "ref": 0,
              "note": "", "examples": [{"text": "…", "page": 5, "ref": 0}]}]}}
```

- 条目字段沿用 HydroSpeak Hub `vocab.py` 里 `select()` 的输出。`kind` 取 term、word、phrase；`key` 是小写原形，用来去重；`zh`、`ipa` 可空，HydroSpeak 用自己的词典补；`level` 是挑词难度 1–3；`rank` 是词频排名（术语为 0）；`ref` 是 `refs` 的下标；`page` 是 PDF 页码，来自 md 要点时为 0；`note`、`examples` 可选。
- `list_id` 是稳定的词表 id（例如 `paper-12`、`compare-3`）。同一个 `from` + `list_id` 再发一次就更新 HydroSpeak 里同一本单词本：新词加入，已有的词更新释义和例句，新条目里没有的词保留。没有 `list_id` 时按 `list` 名字对应。一条最多 300 个词，更多就拆成几条同 `list_id` 的条目。
- HydroSpeak 电脑版和 HydroSpeak Hub 都处理 `vocab`，谁先看到谁导入。单词本和词的 id 只由 `from`、`list_id`、`key` 决定，重复导入结果相同。导入后随 HydroSpeak 的同步到手机；Hub 和 LitDesk 在同一台电脑时，电脑版没开也能到手机。`sentence` 只由电脑版处理。
- 联动目录里没有 `apps/hydrospeak.json` 时（电脑版没装或没开过），Hub 登记一份，`accepts` 只有 `vocab`，并带 `"via": "hub"`；电脑版启动后改写成完整的。

HydroSpeak 词汇状态 `hydrospeak/words.json`（HydroSpeak 电脑版在标认识、学新词后重写；电脑版没开时 HydroSpeak Hub 按同步数据重写，手机上的进度也算在内）：

```json
{"format": "hydrospeak-words", "version": 1, "updated": "…", "known": ["runoff", "…"], "learning": ["evapotranspiration", "…"]}
```

`known` 是标为认识的词（小写原形），`learning` 是进了复习的词和搭配（小写）。LitDesk 挑生词时可以跳过 `known`，把 `learning` 标成“在学”。

## 9. 链接

| 链接 | 作用 |
|---|---|
| `litdesk://paper?doi=…&enl=…&title=…` | 打开文献详情（按第 4 节规则匹配） |
| `litdesk://compare?id=…` | 打开对比 |
| `litdesk://search?q=…` | 检索 |
| `litdesk://plan` | 打开阅读计划看板 |
| `litdesk://stats?tab=…` | 打开统计，`tab` 取 reading（阅读看板）、authors（作者统计）、terms（数据与方法） |
| `litdesk://words?list=…` | 打开某张生词表（`list` 是生词表的 `list_id`） |
| `litdesk://settings` | 打开设置 |
| `researchnote://paper?doi=…&enl=…&title=…` | 打开这篇文献的讨论记录 |
| `researchnote://meeting?id=…` | 打开会议 |
| `researchnote://entry?id=…` | 打开一条记录（行动、决定、问题等）；`id=day-YYYY-MM-DD` 打开那天的科研日志 |
| `researchnote://search?q=…` | 在 ResearchNote 里搜索 |
| `hydrospeak://paper?enl=…&doi=…` | 精读这篇 |
| `hydrospeak://sentences` | 句子本 |
| `hydrospeak://wordbook?list=…&from=litdesk` | 打开某本单词本（`from` 默认 litdesk；不带参数打开单词本页；`book=…` 直接给单词本 id，内置的有 `hydromet-core`、`academic-writing`、`ai-data`、`life-abroad`） |
| `reviewme://review?period=day&date=2026-12-11` | 打开某期复盘，period 取 day、week、month、year、3y、5y、10y |
| `reviewme://decision?id=…` | 打开决定 |
| `reviewme://quick` | 打开今日速填（小窗口只填当天的日复盘） |
| `reviewme://plan?period=week&date=2026-12-11` | 打开某周（或 day、month）的计划 |
| `reviewme://goal?id=…` | 打开目标 |

参数值用 UTF-8 百分号编码。Windows 上每个软件启动时（设置里可关）在 `HKCU\Software\Classes\<scheme>` 登记：默认值 `URL:<名字> Protocol`，空字符串值 `URL Protocol`，`shell\open\command` 为 `"<exe 路径>" "%1"`。软件只允许单实例，第二次启动把链接转给正在运行的窗口。安卓用 intent-filter 登记同一个 scheme。

## 10. 共享设置

ResearchNote 连接码（`RN1.` + base64url(zlib(JSON))，见 researchnote 仓库 packages/rn_sync/lib/src/connection.dart）里有 OSS 设置（键 `o`）、加密口令（`x`）和大模型设置（`a.llm`）。别的软件可以提供“粘贴 ResearchNote 连接码”导入大模型和 OSS 设置；同一个 bucket 用不同前缀，例如 ReviewMe 用 `reviewme/`。连接码等同密码，只在自己的设备之间传。

## 11. 实现状态

| 软件 | 写 | 读 | 链接 |
|---|---|---|---|
| LitDesk | library、comparisons、activity、发 note/comparison/sentence/review_note/vocab/task/question | researchnote/papers.json、hydrospeak/words.json、reviewme/plan.json、inbox/litdesk（paper） | litdesk://（paper、compare、search、plan、stats、words、settings） |
| ResearchNote | researchnote/papers.json、activity、发 sentence/task/decision/review_note | litdesk/library.json、litdesk/comparisons.json、reviewme/plan.json、inbox/researchnote（note、comparison、question、action、transcript） | researchnote://（paper、meeting、entry、search；安卓也登记） |
| HydroSpeak | activity、hydrospeak/words.json、发 task（本周背词计划） | inbox/hydrospeak（sentence、vocab；Hub 也读 vocab） | hydrospeak://（paper、sentences、wordbook） |
| ReviewMe | activity、reviewme/plan.json | 所有 activity、inbox/reviewme | reviewme:// |
