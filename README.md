# HydroSpeak · 水文气象专业英语

给水文气象方向研究者的英语练习软件：读 EndNote 里的论文原文、练博后面试和学术汇报、small talk、博后日常和出国生活场景。
Windows 电脑和安卓手机共用一套代码，三台设备的学习进度通过口袋盘电脑上的 Hub 同步。

| 组成 | 运行在哪里 | 作用 |
|---|---|---|
| `app/` HydroSpeak 应用（Flutter） | 两台 Windows 电脑、安卓手机 | 复习卡片、精读、口语对话、跟读评分、术语库、每日提醒 |
| `hub/` HydroSpeak Hub（Python） | 口袋盘那台 24 小时开机的电脑 | 保存三台设备的学习记录并互相同步；只读访问 EndNote 库，提供论文列表、正文和要点笔记；扫描全库术语 |

## 安装

最新安装包在仓库的 **Releases → latest**（每次推送到 main 自动打包）：

- `HydroSpeak-Setup-x.y.z.exe`：Windows 应用安装包（装到当前用户目录，不需要管理员权限）
- `HydroSpeak-x.y.z-N.apk`：安卓手机安装包
- `HydroSpeakHub-x.y.z.zip`：Hub，解压到口袋盘电脑任意位置
- `HydroSpeak-x.y.z-portable.zip`：Windows 免安装版（解压即用，和安装版二选一）

安装包没有做付费的代码签名，Windows 可能提示“Windows 已保护你的电脑”，点“更多信息”→“仍要运行”。

### 1. 口袋盘电脑：启动 Hub

1. 解压 `HydroSpeakHub-x.y.z.zip`，双击 `HydroSpeakHub\HydroSpeakHub.exe`。第一次运行时 Windows 防火墙会询问是否允许通信，**专用网络和公用网络都勾上**，否则其它设备经 Tailscale 连不上。
2. 窗口里会显示 **Tailscale 地址** 和 **令牌**。默认读取 `D:\desktop\PaperRead\DailyRead.enl`（与 LitDesk 相同）；不对的话点“选择文献库…”。
3. 勾选“开机自动启动”。关闭窗口时选“否”会最小化，Hub 继续运行。
4. 数据保存在 exe 旁边的 `hub_data` 文件夹（同步记录 `sync.db`、配置 `config.json`、缓存）。对 EndNote 只读，不会修改文献库。

### 2. 两台电脑和手机：安装应用并连接 Hub

1. 确认这台设备的 Tailscale 已连上（安卓同一时间只能开一个 VPN 类应用）。
2. 打开 HydroSpeak → 设置 → Hub，填 Hub 窗口上的 Tailscale 地址（例如 `100.101.102.103:8790`）和令牌，点“保存并测试”。口袋盘电脑自己装的 HydroSpeak 直接填 `127.0.0.1`。
3. 在任意一台设备的 设置 › 服务 里填写 API 密钥，会加密后经 Hub 同步到另外两台，不用每台都填。

### 3. 手机提醒

设置 › 学习与提醒 › “测试”：允许通知、允许“闹钟和提醒”。国产系统还要在系统设置里允许 HydroSpeak **自启动**、把电池优化设为**不限制**，否则后台提醒可能被杀掉。
电脑端在应用开着时到点弹出提醒。

## 服务配置（设置 › 服务）

每种能力按“使用顺序”依次尝试，前一家失败自动换下一家。

| 能力 | 默认顺序 | 说明 |
|---|---|---|
| 大模型（释义、长难句、对话、反馈、术语补全） | DeepSeek → 通义千问 → 其它兼容接口 | DeepSeek 用 `deepseek-flash`，已关闭思考模式以保证对话速度 |
| 朗读 | Azure → 通义千问 → 讯飞 → 系统朗读 | 美式口音：Azure `en-US-AvaNeural` / `en-US-AndrewNeural`，通义 `Jennifer` / `Ryan` |
| 语音识别 | 通义千问 → Azure → 讯飞 | 通义 `qwen3-asr-flash` 单次最长 5 分钟，适合口头复述 |
| 发音评测 | Azure → 讯飞 → 识别比对 | Azure 给出准确、流利、完整、韵律分和逐词结果；都没有时退回“识别结果与原句比对” |

## 功能（第一期）

- **复习**：句子、搭配、术语、纠错四类卡片；看中文提示把英文说出来，按发音评分建议评级；FSRS 间隔重复（关闭随机扰动，三端重放结果一致）。
- **精读**：DailyRead 库按 ReadNum 从新到旧，推荐“今日一篇”；长按选词查释义（先查内置水文气象术语表，再由大模型结合上下文解释）；点段落选句子拆解、收藏、跟读；读完口头复述，对照摘要和要点评分。
- **口语**：博后面试（完整流程、技术追问，可粘贴招聘广告）、做汇报（报告后提问、海报、两分钟推介）、small talk、博后日常、生活场景，以及自定义情境预演；卡壳时写中文求助；结束后统一纠错，一键加入卡片和错误档案。
- **发音专项**：词重音、易错音、地名、数字单位与公式读法、英美差异、汇报常用句。
- **术语库**：Hub 扫描 EndNote 全库（和你自己的稿件文件夹）统计高频术语和搭配，大模型补全中文标准名、美式音标和重音。
- **每日**：默认 22:00 提醒（三端共用，可改），没练完 22:45 再提醒一次；15 分钟目标；连续天数；安静模式。

## 同步原理

每台设备有自己的本地数据库，断网照常使用。所有学习行为记成“事件”，只追加不修改；每台设备只上传自己的事件，再拉取其它设备的事件，按时间顺序重放出卡片状态和统计。所以两台电脑不会互相覆盖进度，重复同步也不会重复计数。
服务配置（含 API 密钥）用 Hub 令牌派生的密钥 AES-GCM 加密后存在 Hub 上。

## 开发

```bash
# 应用
cd app && flutter pub get && flutter analyze && flutter test
# Hub
cd hub && pip install -r requirements.txt && python -m pytest -q
python -m hydrospeak_hub --enl D:\path\DailyRead.enl     # 命令行方式运行 Hub
# 内置术语表（由 Hub 的分主题术语表和 tools/build_glossary.py 里的多义词表生成）
python tools/build_glossary.py
```

GitHub Actions（`.github/workflows/build.yml`）：测试 → 安卓 APK / Windows 安装包 + Hub → 发布到 Releases 的 `latest`。

### 安卓签名

APK 每次签名一致才能覆盖安装（不丢本机数据）。在仓库 Settings → Secrets and variables → Actions 添加：
`ANDROID_KEYSTORE_BASE64`（签名文件的 Base64）和 `ANDROID_KEY_PASSWORD`。没有配置时 CI 用调试签名打包，并给出警告。

## 致谢与许可

- EndNote 读取、PDF 抽取、要点笔记解析和分主题术语表源自 LitDesk。
- PDF 抽取使用 PyMuPDF（AGPL）；`hub/hydrospeak_hub/resources/en_zipf.tsv.gz` 由 [wordfreq](https://github.com/rspeer/wordfreq) 的英文词频数据生成（CC BY-SA 4.0）。
