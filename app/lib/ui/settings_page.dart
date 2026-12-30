import 'dart:io';

import 'package:longjs_linkhub/sync_delay_tile.dart';
import 'package:longjs_linkhub/managed_oss.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/connection.dart';
import '../core/settings.dart';
import '../core/util.dart';
import '../services/clip_watcher.dart';
import '../services/hub.dart';
import '../services/llm.dart';
import '../services/relay.dart';
import '../services/url_scheme.dart';
import 'common.dart';
import 'scan_page.dart';
import 'package:longjs_linkhub/model_card.dart';
import 'package:longjs_linkhub/pairing.dart';
import 'speak/place_dialog.dart';

class SettingsPage extends StatelessWidget {
  const SettingsPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    return Scaffold(
      appBar: AppBar(title: const Text('设置')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        if (app.settings.managed case final profile?)
          ManagedSyncPanel(profile: profile, enabled: app.settings.automatic,
            status: app.sync.message, onSync: () => app.sync.syncNow())
        else ...[
          const SectionTitle('连接 LinkHub'),
          _HubSection(app: app),
          const SectionTitle('OSS 中转'),
          _RelaySection(app: app),
        ],
        const ModelCard(),
        const SectionTitle('学习与提醒'),
        _StudySection(app: app),
        const SectionTitle('口语练习'),
        _SpeakSection(app: app),
        const SectionTitle('生词标注（精读高亮、写入 PDF）'),
        _VocabSection(app: app),
        const SectionTitle('服务（只需在一台设备上填写，自动加密同步到另外两台）'),
        _ProvidersSection(app: app),
        if (Platform.isWindows || app.linkhub.enabled) ...[
          const SectionTitle('联动（同一台电脑上的 LitDesk、ResearchNote、ReviewMe）'),
          _LinkSection(app: app),
        ],
        const SectionTitle('关于'),
        Card(
          child: Column(children: [
            ListTile(title: const Text('HydroSpeak ${AppState.version}'), subtitle: Text('本机 ID：${app.log.deviceId}\n本机事件 ${app.db.select('SELECT count(*) AS n FROM events').first['n']} 条')),
            ListTile(
              leading: const Icon(Icons.build_outlined),
              title: const Text('重建本地数据'),
              subtitle: const Text('按全部学习记录重新计算卡片状态和统计；数据不会丢失'),
              onTap: () {
                app.log.rebuild();
                showMessage(context, '已重建');
              },
            ),
          ]),
        ),
      ]),
    );
  }
}

class _HubSection extends StatefulWidget {
  const _HubSection({required this.app});

  final AppState app;

  @override
  State<_HubSection> createState() => _HubSectionState();
}

class _HubSectionState extends State<_HubSection> {
  late final url = TextEditingController(text: widget.app.settings.hubUrl);
  late final token = TextEditingController(text: widget.app.settings.hubToken);
  late final name = TextEditingController(text: widget.app.settings.deviceName);
  String result = '';
  bool testing = false;
  bool showToken = false;

  Future<void> _save() async {
    final s = widget.app.settings;
    s.setLocal('hub_url', splitAddresses(url.text).map(HubClient.normalize).join('\n'));
    s.setLocal('hub_token', token.text.trim());
    s.setLocal('device_name', name.text.trim());
    s.db.setMeta('profile_seen', '');
    widget.app.sync.start();
    url.text = s.hubUrl;
  }

  Future<void> _applyCode(String text) async {
    final ConnectionInfo info;
    try {
      info = ConnectionCode.parse(text);
    } on FormatException catch (e) {
      showMessage(context, e.message);
      return;
    }
    if (!await confirmPair(context, 'HydroSpeak', info.urls, storage: info.relay != null)) return;
    if (!mounted) return;
    await widget.app.settings.applyConnection(info);
    widget.app.sync.start();
    url.text = widget.app.settings.hubUrl;
    token.text = info.token;
    if (mounted) {
      showMessage(context, '已填好 ${info.urls.length} 个地址和令牌${info.relay != null ? '，以及 OSS 中转' : ''}，正在测试…');
    }
    await _test(save: false);
  }

  Future<void> _paste() async {
    final data = await Clipboard.getData(Clipboard.kTextPlain);
    final text = data?.text ?? '';
    if (!ConnectionCode.looksLike(text)) {
      if (mounted) showMessage(context, '剪贴板里没有连接码：请先在 Hub 窗口上点“复制连接码”，再回来点这里');
      return;
    }
    await _applyCode(text);
  }

  Future<void> _scan() async {
    final code = await Navigator.push<String>(context, MaterialPageRoute(builder: (_) => const ScanCodePage()));
    if (code != null && mounted) await _applyCode(code);
  }

  Future<void> _test({bool save = true}) async {
    if (save) await _save();
    setState(() {
      testing = true;
      result = '';
    });
    final hub = widget.app.hub();
    if (hub == null) {
      setState(() {
        testing = false;
        result = '请先填写地址和令牌（或粘贴连接码）';
      });
      return;
    }
    try {
      final info = await hub.info();
      final lib = asMap(info['library']);
      final devices = asList(info['devices']).map(asMap).map((d) => '${asStr(d['name'], '未命名')}（${asStr(d['platform'])}）').join('、');
      result = '连接成功（${hub.routeLabel}）。'
          '${lib['state'] == 'ok' ? '文献库 ${lib['records']} 条，PDF ${lib['with_pdf']} 篇。' : '文献库：${asStr(lib['message'])}'}'
          '${devices.isEmpty ? '' : '\n已同步过的设备：$devices'}';
    } on Exception catch (e) {
      result = e.toString();
    } finally {
      hub.close();
      if (mounted) setState(() => testing = false);
    }
  }

  @override
  Widget build(BuildContext context) => Card(
        child: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Wrap(spacing: 8, runSpacing: 8, children: [
              FilledButton.tonalIcon(
                  onPressed: testing ? null : _paste, icon: const Icon(Icons.content_paste), label: const Text('粘贴连接码')),
              if (Platform.isAndroid)
                FilledButton.tonalIcon(
                    onPressed: testing ? null : _scan, icon: const Icon(Icons.qr_code_scanner), label: const Text('扫码填写地址和端口')),
            ]),
            const Padding(
              padding: EdgeInsets.only(top: 6, bottom: 4),
              child: Text('在 Hub 窗口上点“复制连接码”或“显示二维码”，地址、令牌和中转设置一次填好。也可以手动填写：',
                  style: TextStyle(fontSize: 12, color: Colors.black54)),
            ),
            TextField(
              controller: url,
              minLines: 1,
              maxLines: 4,
              decoration: const InputDecoration(
                labelText: 'Hub 地址（可以填多个，每行一个）',
                hintText: '例如 100.101.102.103:8790',
                helperText: '同时试所有地址，用最先连上的那个；都连不上时走 OSS 中转（如已设置）',
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: token,
              obscureText: !showToken,
              decoration: InputDecoration(
                labelText: '令牌',
                suffixIcon: IconButton(
                  tooltip: showToken ? '隐藏' : '显示',
                  icon: Icon(showToken ? Icons.visibility_off : Icons.visibility),
                  onPressed: () => setState(() => showToken = !showToken),
                ),
              ),
            ),
            const SizedBox(height: 12),
            SyncDelayTile(
              enabled: widget.app.settings.autoSync,
              minutes: widget.app.settings.syncMinutes,
              onChanged: (enabled, minutes) {
                widget.app.settings.autoSync = enabled;
                widget.app.settings.syncMinutes = minutes;
                widget.app.sync.start();
                setState(() {});
              },
            ),
            TextField(controller: name, decoration: const InputDecoration(labelText: '这台设备的名字', hintText: '例如 办公室电脑、笔记本、手机')),
            const SizedBox(height: 12),
            Wrap(spacing: 8, runSpacing: 8, crossAxisAlignment: WrapCrossAlignment.center, children: [
              FilledButton(onPressed: testing ? null : _test, child: Text(testing ? '正在测试…' : '保存并测试')),
              OutlinedButton(onPressed: () => widget.app.sync.syncNow(), child: const Text('立即同步')),
              if (widget.app.hubRoute.isNotEmpty)
                Text('当前线路：${widget.app.hubRoute}', style: const TextStyle(fontSize: 12, color: Colors.black54)),
            ]),
            if (result.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 12), child: SelectableText(result)),
          ]),
        ),
      );
}

class _RelaySection extends StatefulWidget {
  const _RelaySection({required this.app});

  final AppState app;

  @override
  State<_RelaySection> createState() => _RelaySectionState();
}

class _RelaySectionState extends State<_RelaySection> {
  String result = '';
  bool busy = false;

  Future<void> _test() async {
    final cfg = widget.app.settings.relay;
    final token = widget.app.settings.hubToken;
    if (cfg == null || token.isEmpty) return;
    setState(() {
      busy = true;
      result = '';
    });
    final route = RelayRoute(cfg, token);
    try {
      result = await route.selfTest();
    } on Exception catch (e) {
      result = '$e';
    } finally {
      route.close();
      if (mounted) setState(() => busy = false);
    }
  }

  Future<void> _edit() async {
    final cur = widget.app.settings.relay;
    final c = {
      'endpoint': TextEditingController(text: cur?.endpoint ?? ''),
      'bucket': TextEditingController(text: cur?.bucket ?? ''),
      'access_key_id': TextEditingController(text: cur?.accessKeyId ?? ''),
      'access_key_secret': TextEditingController(text: cur?.accessKeySecret ?? ''),
      'prefix': TextEditingController(text: cur?.prefix ?? 'hydrospeak/'),
    };
    const labels = {
      'endpoint': 'Endpoint（例如 oss-cn-beijing.aliyuncs.com）',
      'bucket': 'Bucket',
      'access_key_id': 'AccessKey ID',
      'access_key_secret': 'AccessKey Secret',
      'prefix': '前缀',
    };
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('OSS 中转'),
        content: SingleChildScrollView(
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            const Text('优先使用直连。跨网中转前，请在电脑 Hub 打开中转时段，然后点立即同步。', style: TextStyle(fontSize: 12)),
            for (final e in c.entries)
              TextField(
                controller: e.value,
                obscureText: e.key == 'access_key_secret',
                decoration: InputDecoration(labelText: labels[e.key]),
              ),
          ]),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: const Text('保存')),
        ],
      ),
    );
    if (ok != true) return;
    final cfg = RelayConfig.fromJson({for (final e in c.entries) e.key: e.value.text});
    await widget.app.settings.saveRelay(cfg);
    widget.app.sync.start();
    if (cfg == null && mounted) showMessage(context, '没有填全，已清除 OSS 中转设置');
  }

  @override
  Widget build(BuildContext context) {
    final cfg = widget.app.settings.relay;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text(cfg == null
              ? '未设置。手机不能开 Tailscale（例如要用别的 VPN）或不在同一网络时，可以经你自己的阿里云 OSS 存储桶连到 Hub；'
                  '在 Hub 窗口里设置好后，重新扫码或粘贴连接码。'
              : '已设置：${cfg.bucket}（${cfg.region}）。优先直连。跨网同步前，在电脑 Hub 开启「中转 15 分钟」或「持续中转」。'),
          const SizedBox(height: 8),
          Wrap(spacing: 8, runSpacing: 8, children: [
            if (cfg != null) FilledButton.tonal(onPressed: busy ? null : _test, child: Text(busy ? '正在测试…' : '测试中转')),
            OutlinedButton(onPressed: busy ? null : _edit, child: Text(cfg == null ? '手动填写' : '修改')),
            if (cfg != null)
              TextButton(onPressed: busy ? null : () => widget.app.settings.saveRelay(null), child: const Text('不用中转')),
          ]),
          if (result.isNotEmpty) Padding(padding: const EdgeInsets.only(top: 8), child: SelectableText(result)),
        ]),
      ),
    );
  }
}

class _VocabSection extends StatelessWidget {
  const _VocabSection({required this.app});

  final AppState app;

  Future<void> _manageKnown(BuildContext context) async {
    await showModalBottomSheet(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => StatefulBuilder(builder: (ctx, setSheet) {
        final words = app.docs.knownWords().toList()..sort();
        return SizedBox(
          height: MediaQuery.sizeOf(ctx).height * 0.6,
          child: words.isEmpty
              ? const EmptyHint(icon: Icons.inbox_outlined, text: '还没有标为“已认识”的词')
              : ListView(children: [
                  Padding(padding: const EdgeInsets.fromLTRB(20, 0, 20, 8), child: Text('已认识的词 ${words.length} 个：不再高亮、不写进 PDF')),
                  for (final w in words)
                    ListTile(
                      dense: true,
                      title: Text(w),
                      trailing: TextButton(
                        onPressed: () {
                          app.docs.setKnown(w, false);
                          setSheet(() {});
                        },
                        child: const Text('恢复标注'),
                      ),
                    ),
                ]),
        );
      }),
    );
  }

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    return Card(
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          const Text('标多少生词'),
          const SizedBox(height: 6),
          SegmentedButton<int>(
            segments: const [
              ButtonSegment(value: 1, label: Text('多')),
              ButtonSegment(value: 2, label: Text('适中')),
              ButtonSegment(value: 3, label: Text('少')),
            ],
            selected: {s.vocabLevel},
            onSelectionChanged: (v) => s.setSynced('vocab_level', v.first),
          ),
          const Padding(
            padding: EdgeInsets.only(top: 4, bottom: 8),
            child: Text('多：四级以上的词都标；适中：较少见的词和术语；少：只标少见的术语。按 COCA 词频和考试词表判断。',
                style: TextStyle(fontSize: 12, color: Colors.black54)),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('专业术语（术语表和我的术语库）'),
            value: s.vocabTerms,
            onChanged: (v) => s.setSynced('vocab_terms', v),
          ),
          SwitchListTile(
            contentPadding: EdgeInsets.zero,
            title: const Text('难词（学术词汇、少见词）'),
            value: s.vocabWords,
            onChanged: (v) => s.setSynced('vocab_words', v),
          ),
          if (ClipWatcher.supported)
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('复制即查词'),
              subtitle: const Text('在任何程序里（EndNote、PDF 阅读器、浏览器）复制一个英文词或 4 个词以内的短语，右下角弹出中文释义；点通知可以加入词汇本。'),
              value: s.clipLookup,
              onChanged: (v) => s.setLocal('clip_lookup', v),
            ),
          Row(children: [
            const Expanded(child: Text('写入 PDF 时同一个词')),
            DropdownButton<String>(
              value: s.annotDensity,
              items: const [
                DropdownMenuItem(value: 'page', child: Text('每页标一次')),
                DropdownMenuItem(value: 'doc', child: Text('全文标一次')),
                DropdownMenuItem(value: 'all', child: Text('每次出现都标')),
              ],
              onChanged: (v) => s.setSynced('annot_density', v ?? 'page'),
            ),
          ]),
          Row(children: [
            const Expanded(child: Text('PDF 里的样式')),
            DropdownButton<String>(
              value: s.annotStyle,
              items: const [
                DropdownMenuItem(value: 'highlight', child: Text('高亮（术语蓝、难词黄）')),
                DropdownMenuItem(value: 'underline', child: Text('下划线')),
              ],
              onChanged: (v) => s.setSynced('annot_style', v ?? 'highlight'),
            ),
          ]),
          const SizedBox(height: 4),
          OutlinedButton.icon(
            onPressed: () => _manageKnown(context),
            icon: const Icon(Icons.done_all),
            label: Text('已认识的词（${app.docs.knownWords().length}）'),
          ),
        ]),
      ),
    );
  }
}

class _SpeakSection extends StatelessWidget {
  const _SpeakSection({required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    final place = targetPlaceLabel(s.targetCountry, s.targetCity);
    const pauses = [1200, 1600, 2200, 3000];
    return Card(
      child: Column(children: [
        ListTile(
          leading: const Icon(Icons.public),
          title: const Text('出国目标'),
          subtitle: Text(place.isEmpty ? '没有设置：对话按一般情况' : '$place：生活场景的机构、手续、地名按这里来'),
          trailing: const Icon(Icons.chevron_right),
          onTap: () => editTargetPlace(context),
        ),
        ListTile(
          leading: const Icon(Icons.record_voice_over_outlined),
          title: const Text('免手动对话：停顿多久算说完'),
          subtitle: const Text('说话时常停下来想词，就选长一点'),
          trailing: DropdownButton<int>(
            value: pauses.contains(s.handsFreePauseMs) ? s.handsFreePauseMs : 1600,
            items: [for (final ms in pauses) DropdownMenuItem(value: ms, child: Text('${(ms / 1000).toStringAsFixed(1)} 秒'))],
            onChanged: (v) {
              if (v != null) s.setSynced('handsfree_pause_ms', v);
            },
          ),
        ),
      ]),
    );
  }
}

class _StudySection extends StatelessWidget {
  const _StudySection({required this.app});

  final AppState app;

  Future<void> _pickTime(BuildContext context, String key, String current) async {
    final p = current.split(':');
    final t = await showTimePicker(
      context: context,
      initialTime: TimeOfDay(hour: int.tryParse(p.first) ?? 22, minute: int.tryParse(p.last) ?? 0),
    );
    if (t == null) return;
    app.settings.setSynced(key, '${t.hour.toString().padLeft(2, '0')}:${t.minute.toString().padLeft(2, '0')}');
    await app.rescheduleReminders();
  }

  @override
  Widget build(BuildContext context) {
    final s = app.settings;
    return Card(
      child: Column(children: [
        ListTile(
          title: const Text('每天目标'),
          trailing: DropdownButton<int>(
            value: s.dailyMinutes,
            items: [for (final m in const [10, 15, 20, 30, 45]) DropdownMenuItem(value: m, child: Text('$m 分钟'))],
            onChanged: (v) {
              if (v == null) return;
              s.setSynced('daily_minutes', v);
              app.rescheduleReminders();
            },
          ),
        ),
        ListTile(
          title: const Text('每天最多新卡'),
          trailing: DropdownButton<int>(
            value: s.newPerDay,
            items: [for (final m in const [5, 10, 15, 20, 30]) DropdownMenuItem(value: m, child: Text('$m 张'))],
            onChanged: (v) => v == null ? null : s.setSynced('new_per_day', v),
          ),
        ),
        ListTile(
          title: const Text('每日提醒'),
          subtitle: Text(app.reminders.status.isEmpty ? '三台设备共用这个时间' : app.reminders.status),
          trailing: TextButton(onPressed: () => _pickTime(context, 'reminder_time', s.reminderTime), child: Text(s.reminderTime)),
        ),
        SwitchListTile(
          title: const Text('没练完再提醒一次'),
          subtitle: const Text('给一个 3 分钟迷你练习，保住连续天数'),
          value: s.followupEnabled,
          onChanged: (v) {
            s.setSynced('followup_enabled', v);
            app.rescheduleReminders();
          },
          secondary: TextButton(onPressed: () => _pickTime(context, 'followup_time', s.followupTime), child: Text(s.followupTime)),
        ),
        SwitchListTile(
          title: const Text('每周日 21:00 推送周报'),
          subtitle: const Text('这一周的练习时长、发音和语速变化，以及下周建议'),
          value: s.weeklyReport,
          onChanged: (v) {
            s.setSynced('weekly_report', v);
            app.rescheduleReminders();
          },
        ),
        ListTile(
          title: const Text('提醒权限与测试'),
          subtitle: const Text('安卓：允许通知和“闹钟和提醒”；国产系统还要允许自启动、关闭电池优化'),
          trailing: OutlinedButton(
            onPressed: () async {
              await app.reminders.requestPermissions();
              await app.reminders.showTest();
              await app.rescheduleReminders();
            },
            child: const Text('测试'),
          ),
        ),
        ListTile(
          title: const Text('朗读语速'),
          subtitle: Slider(
            value: s.speechRate.clamp(0.6, 1.3),
            min: 0.6,
            max: 1.3,
            divisions: 7,
            label: s.speechRate.toStringAsFixed(1),
            onChanged: (v) => s.setSynced('speech_rate', double.parse(v.toStringAsFixed(1))),
          ),
        ),
        SwitchListTile(
          title: const Text('下一项自动朗读'),
          subtitle: const Text('学单词、复习和跟读时朗读新内容。拼写小测不提示答案。'),
          value: s.local<bool>('auto_next_voice', true),
          onChanged: (v) => s.setLocal('auto_next_voice', v),
        ),
        SwitchListTile(
          title: const Text('安静模式（本机）'),
          subtitle: const Text('不方便出声时只做看和听的练习，对话改为打字'),
          value: s.quietMode,
          onChanged: (v) => s.setLocal('quiet_mode', v),
        ),
      ]),
    );
  }
}

class _ProvidersSection extends StatefulWidget {
  const _ProvidersSection({required this.app});

  final AppState app;

  @override
  State<_ProvidersSection> createState() => _ProvidersSectionState();
}

class _Field {
  const _Field(this.section, this.key, this.label, {this.secret = false, this.hint = ''});

  final String section;
  final String key;
  final String label;
  final bool secret;
  final String hint;
}

class _ProvidersSectionState extends State<_ProvidersSection> {
  late ProviderConfig cfg = ProviderConfig(Map<String, dynamic>.from(_deepCopy(widget.app.settings.providers.raw)));
  final Map<String, TextEditingController> ctrls = {};
  final Map<String, String> testResult = {};
  bool dirty = false;

  static Map<String, dynamic> _deepCopy(Map<String, dynamic> m) =>
      m.map((k, v) => MapEntry(k, v is Map ? _deepCopy(asMap(v)) : (v is List ? List.of(v) : v)));

  static const providers = <String, (String, String, List<_Field>, List<String>)>{
    'deepseek': ('DeepSeek', '对话、释义、纠错', [
      _Field('deepseek', 'api_key', 'API Key', secret: true),
      _Field('deepseek', 'model', '模型', hint: 'deepseek-flash'),
    ], ['llm']),
    'dashscope': ('通义千问（阿里云百炼）', '对话、语音识别、朗读', [
      _Field('dashscope', 'api_key', 'API Key', secret: true),
      _Field('dashscope', 'base_url', '接口地址', hint: 'https://dashscope.aliyuncs.com'),
      _Field('dashscope', 'chat_model', '对话模型', hint: 'qwen-plus'),
      _Field('dashscope', 'asr_model', '识别模型', hint: 'qwen3-asr-flash'),
      _Field('dashscope', 'tts_model', '朗读模型', hint: 'qwen3-tts-flash'),
      _Field('dashscope', 'tts_voice', '女声', hint: 'Jennifer（美式）'),
      _Field('dashscope', 'tts_voice_male', '男声', hint: 'Ryan'),
    ], ['llm', 'asr', 'tts']),
    'azure': ('Azure 语音', '发音评测（含韵律）、美式朗读、识别', [
      _Field('azure', 'key', '密钥', secret: true),
      _Field('azure', 'region', '区域', hint: 'eastasia'),
      _Field('azure', 'voice', '女声', hint: 'en-US-AvaNeural'),
      _Field('azure', 'voice_male', '男声', hint: 'en-US-AndrewNeural'),
    ], ['pron', 'tts', 'asr']),
    'xfyun': ('讯飞开放平台', '发音评测、识别、朗读', [
      _Field('xfyun', 'app_id', 'APPID'),
      _Field('xfyun', 'api_key', 'APIKey', secret: true),
      _Field('xfyun', 'api_secret', 'APISecret', secret: true),
      _Field('xfyun', 'tts_voice', '发音人（vcn）', hint: 'xiaoyan；开通英文发音人后可填其 vcn'),
    ], ['pron', 'asr', 'tts']),
    'custom': ('其它 OpenAI 兼容接口', 'Kimi、智谱、OpenAI 等', [
      _Field('custom', 'label', '名称'),
      _Field('custom', 'base_url', '接口地址', hint: 'https://api.example.com/v1'),
      _Field('custom', 'api_key', 'API Key', secret: true),
      _Field('custom', 'model', '模型'),
    ], ['llm']),
  };

  static const capNames = {'llm': '大模型', 'tts': '朗读', 'asr': '语音识别', 'pron': '发音评测'};
  static const providerNames = {
    'deepseek': 'DeepSeek',
    'dashscope': '通义千问',
    'azure': 'Azure',
    'xfyun': '讯飞',
    'custom': '其它接口',
    'system': '系统朗读（离线）',
    'asr': '识别比对（兜底）',
  };

  TextEditingController _ctrl(_Field f) => ctrls.putIfAbsent('${f.section}.${f.key}', () {
        final c = TextEditingController(text: cfg.get(f.section, f.key));
        c.addListener(() {
          if (c.text != cfg.get(f.section, f.key)) {
            cfg.set(f.section, f.key, c.text.trim());
            if (!dirty) setState(() => dirty = true);
          }
        });
        return c;
      });

  Future<void> _save() async {
    await widget.app.settings.saveProviders(cfg);
    setState(() => dirty = false);
    if (widget.app.settings.profileDirty) widget.app.sync.scheduleSoon();
    if (mounted) showMessage(context, '已保存，会自动同步到另外两台设备');
  }

  Future<void> _test(String id, String cap) async {
    if (dirty) await _save();
    setState(() => testResult['$id.$cap'] = '测试中…');
    String r;
    if (cap == 'llm') {
      final p = buildLlmProviders(cfg).where((x) => x.id == id).firstOrNull;
      if (p == null) {
        r = '未填写完整';
      } else {
        try {
          final text = await p.chat([const ChatMsg.user('Reply with exactly one word: OK')], maxTokens: 20);
          r = '成功：$text';
        } on Exception catch (e) {
          r = '失败：$e';
        }
      }
    } else {
      r = await widget.app.speech.testProvider(id, cap);
    }
    if (mounted) setState(() => testResult['$id.$cap'] = r);
  }

  Future<void> _editOrder(String cap) async {
    final order = List<String>.from(cfg.order(cap));
    final all = switch (cap) {
      'llm' => ['deepseek', 'dashscope', 'custom'],
      'tts' => ['azure', 'dashscope', 'xfyun', 'system'],
      'asr' => ['dashscope', 'azure', 'xfyun'],
      _ => ['azure', 'xfyun', 'asr'],
    };
    for (final a in all) {
      if (!order.contains(a)) order.add(a);
    }
    final r = await showDialog<List<String>>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: Text('${capNames[cap]}：使用顺序'),
          content: SizedBox(
            width: 360,
            height: 60.0 * order.length,
            child: ReorderableListView(
              buildDefaultDragHandles: true,
              onReorderItem: (a, b) => setS(() => order.insert(b, order.removeAt(a))),
              children: [
                for (final id in order)
                  ListTile(
                    key: ValueKey(id),
                    title: Text(providerNames[id] ?? id),
                    subtitle: Text(cfg.has(id) ? '已配置' : '未配置（会跳过）'),
                    trailing: const Icon(Icons.drag_handle),
                  ),
              ],
            ),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, order), child: const Text('确定')),
          ],
        ),
      ),
    );
    if (r != null) {
      setState(() {
        cfg.setOrder(cap, r);
        dirty = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) => Column(children: [
        Card(
          child: Column(children: [
            for (final cap in capNames.keys)
              ListTile(
                title: Text('${capNames[cap]}的使用顺序'),
                subtitle: Text(cfg.order(cap).map((id) => '${providerNames[id] ?? id}${cfg.has(id) ? '' : '（未配置）'}').join(' → ')),
                trailing: const Icon(Icons.swap_vert),
                onTap: () => _editOrder(cap),
              ),
          ]),
        ),
        for (final e in providers.entries)
          Card(
            child: ExpansionTile(
              title: Text(e.value.$1),
              subtitle: Text('${e.value.$2}${cfg.has(e.key) ? ' · 已配置' : ''}'),
              childrenPadding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
              children: [
                for (final f in e.value.$3)
                  Padding(
                    padding: const EdgeInsets.only(top: 10),
                    child: TextField(
                      controller: _ctrl(f),
                      obscureText: f.secret,
                      decoration: InputDecoration(labelText: f.label, hintText: f.hint),
                    ),
                  ),
                const SizedBox(height: 8),
                Wrap(spacing: 8, children: [
                  for (final cap in e.value.$4)
                    OutlinedButton(onPressed: () => _test(e.key, cap), child: Text('测试${capNames[cap]}')),
                ]),
                for (final cap in e.value.$4)
                  if (testResult['${e.key}.$cap'] != null)
                    Padding(
                      padding: const EdgeInsets.only(top: 6),
                      child: SelectableText('${capNames[cap]}：${testResult['${e.key}.$cap']}'),
                    ),
              ],
            ),
          ),
        if (dirty)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: FilledButton.icon(onPressed: _save, icon: const Icon(Icons.save), label: const Text('保存服务设置')),
          ),
      ]);
}

/// 联动：LitDesk 里选的原句进句子本，练习记录给 ReviewMe 复盘，hydrospeak:// 链接打开精读和句子本（docs/LINKAGE.md）。
class _LinkSection extends StatelessWidget {
  const _LinkSection({required this.app});

  final AppState app;

  static const _names = {'litdesk': 'LitDesk', 'researchnote': 'ResearchNote', 'reviewme': 'ReviewMe'};

  Future<void> _pickDir(BuildContext context) async {
    final hub = app.linkhub;
    final uri = await FilePicker.pickDirectory(
        dialogTitle: '选择联动目录（几个软件设成同一个）', initialDirectory: Directory(hub.dir).existsSync() ? hub.dir : null);
    if (uri == null) return;
    hub.dir = uri.scheme == 'file' ? uri.toFilePath() : uri.toString();
  }

  @override
  Widget build(BuildContext context) => ListenableBuilder(
        listenable: app.linkhub,
        builder: (context, _) {
          final hub = app.linkhub;
          final apps = hub.enabled ? hub.apps() : const <String, Map<String, dynamic>>{};
          final theme = Theme.of(context);
          return Card(
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              SwitchListTile(
                title: const Text('开启联动'),
                subtitle: const Text('LitDesk 里选的原句自动进句子本；每天的练习记录交给 ReviewMe 复盘；别的软件里能直接打开这里的精读和句子本'),
                value: hub.enabled,
                onChanged: (v) => hub.enabled = v,
              ),
              if (hub.enabled) ...[
                ListTile(
                  leading: const Icon(Icons.folder_outlined),
                  title: const Text('联动目录'),
                  subtitle: Text('${hub.dir}\n几个软件要设成同一个文件夹，默认是 文档\\LinkHub'),
                  trailing: Wrap(spacing: 4, children: [
                    TextButton(onPressed: () => _pickDir(context), child: const Text('更改')),
                    if (app.settings.local<String>('linkage_dir', '').isNotEmpty)
                      TextButton(onPressed: () => hub.dir = '', child: const Text('默认')),
                    IconButton(
                      tooltip: '打开文件夹',
                      icon: const Icon(Icons.open_in_new),
                      onPressed: () async {
                        Directory(hub.dir).createSync(recursive: true);
                        final err = await openLocalFile(hub.dir);
                        if (err != null && context.mounted) showMessage(context, err);
                      },
                    ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Wrap(spacing: 8, runSpacing: 8, children: [
                    for (final a in _names.keys)
                      Chip(
                        avatar: Icon(apps.containsKey(a) ? Icons.link : Icons.link_off, size: 18),
                        label: Text('${_names[a]}${apps.containsKey(a) ? ' ${asStr(apps[a]!['app_version'])}' : '（还没有登记）'}'),
                      ),
                  ]),
                ),
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 12),
                  child: Text(
                    [
                      if (hub.imported > 0) '这次启动后收到 ${hub.imported} 句',
                      if (hub.lastWrite != null) '上次检查 ${TimeOfDay.fromDateTime(hub.lastWrite!).format(context)}',
                      if (hub.lastError.isNotEmpty) '出错：${hub.lastError}',
                    ].join(' · '),
                    style: theme.textTheme.bodySmall?.copyWith(color: hub.lastError.isNotEmpty ? theme.colorScheme.error : null),
                  ),
                ),
                if (Platform.isWindows)
                  SwitchListTile(
                    title: const Text('登记 hydrospeak:// 链接'),
                    subtitle: const Text('LitDesk、ReviewMe 里点“去 HydroSpeak 精读”“打开句子本”时打开这里'),
                    value: hub.registerLinks,
                    onChanged: (v) {
                      hub.registerLinks = v;
                      if (v) registerUrlScheme(scheme: 'hydrospeak', name: 'HydroSpeak');
                    },
                  ),
              ],
            ]),
          );
        },
      );
}
