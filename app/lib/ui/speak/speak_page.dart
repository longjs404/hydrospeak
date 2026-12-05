import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../../app_state.dart';
import '../../core/content.dart';
import '../common.dart';
import 'capsule_page.dart';
import 'diary_page.dart';
import 'interview_bank_page.dart';
import 'mistakes_page.dart';
import 'phrasebank_page.dart';
import 'place_dialog.dart';
import 'practice_page.dart';
import 'pron_page.dart';
import 'rehearsal_page.dart';
import 'roleplay_page.dart';
import 'transcript_import_page.dart';
import '../write/paraphrase_page.dart';
import '../write/summary_page.dart';
import '../write/writing_studio_page.dart';
import 'impromptu_page.dart';
import 'shadowing_page.dart';

class SpeakPage extends StatelessWidget {
  const SpeakPage({super.key});

  static IconData _icon(String name) => switch (name) {
        'work' => Icons.work_outline,
        'present' => Icons.co_present_outlined,
        'coffee' => Icons.local_cafe_outlined,
        'groups' => Icons.groups_outlined,
        'home' => Icons.home_outlined,
        _ => Icons.chat_outlined,
      };

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final sessions = app.study.sessions(limit: 5);
    final sentenceCards = app.study.allCards(kind: 'sentence', limit: 50);
    final place = targetPlaceLabel(app.settings.targetCountry, app.settings.targetCity);
    return Scaffold(
      appBar: AppBar(title: const Text('口语')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
        if (app.settings.quietMode)
          const Card(child: ListTile(leading: Icon(Icons.volume_off), title: Text('安静模式已开：对话可以打字回复，跟读只听不录'))),
        const SectionTitle('专项练习'),
        _FeatureGrid(items: [
          (Icons.work_history_outlined, '面试答案库', '按你的经历起草，练到脱稿', () => const InterviewBankPage()),
          (Icons.slideshow_outlined, '汇报排练', '导入幻灯片，计时、语速、提问', () => const RehearsalPage()),
          (Icons.edit_calendar_outlined, '口语日记', '每天说一两分钟，改成地道说法', () => const DiaryPage()),
          (Icons.graphic_eq, '发音诊断', '找出最常错的音，针对练', () => const PronDiagnosisPage()),
          (Icons.rule, '错误档案', '反复犯的错，针对练到说对', () => const MistakesPage()),
          (Icons.format_quote, '学术句型', '按功能学句型，用它说自己的研究', () => const PhrasebankPage()),
          (Icons.hourglass_bottom, '时间胶囊', '每月录一分钟，看自己的进步', () => const CapsulePage()),
          (Icons.upload_file, '导入真实对话', '会议、面试的记录，复盘成练习', () => const TranscriptImportPage()),
          (Icons.bolt, '即兴应答', '准备 15 秒就开口，练临场组织', () => const ImpromptuPage()),
          (Icons.multitrack_audio, '影子跟读', '听一句跟一句，模仿语调连读', () => const ShadowingPage()),
        ]),
        SectionTitle('情景对话',
            trailing: TextButton.icon(
              icon: const Icon(Icons.public, size: 18),
              label: Text(place.isEmpty ? '设置出国目标' : '目标：$place'),
              onPressed: () => editTargetPlace(context),
            )),
        for (final g in app.content.groups)
          Card(
            child: ExpansionTile(
              leading: Icon(_icon(g.icon)),
              title: Text(g.title),
              subtitle: Text(g.id == 'life' && place.isNotEmpty ? '${g.desc}（按$place的情况）' : g.desc),
              initiallyExpanded: g.id == 'interview',
              children: [
                for (final s in app.content.inGroup(g.id))
                  ListTile(
                    title: Text(s.title),
                    subtitle: Text(s.desc, maxLines: 2, overflow: TextOverflow.ellipsis),
                    trailing: const Icon(Icons.chevron_right),
                    onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RoleplayPage(scenario: s))),
                  ),
              ],
            ),
          ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.edit_note),
            title: const Text('自定义情境预演'),
            subtitle: const Text('明天要和 PI 谈事、给房东打电话？描述一下，马上练一遍'),
            trailing: const Icon(Icons.chevron_right),
            onTap: () => _custom(context),
          ),
        ),
        const SectionTitle('写作'),
        _FeatureGrid(items: [
          (Icons.mail_outline, '场景写作', '邮件、消息：先写再看批改和范文', () => const WritingStudioPage()),
          (Icons.auto_awesome, '帮我写', '说中文，写成地道英文邮件', () => const WritingStudioPage(tab: 1)),
          (Icons.summarize_outlined, '读后写摘要', '读一篇摘要，用自己的话写', () => const SummaryPage()),
          (Icons.swap_horiz, '改写练习', '把论文句子换成自己的话', () => const ParaphrasePage()),
        ]),
        const SectionTitle('发音与跟读'),
        for (final d in app.content.drills)
          Card(
            child: ListTile(
              leading: const Icon(Icons.graphic_eq),
              title: Text(d.title),
              subtitle: Text(d.desc, maxLines: 2, overflow: TextOverflow.ellipsis),
              trailing: Text('${d.items.length}'),
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => DrillSectionPage(d))),
            ),
          ),
        Card(
          child: ListTile(
            leading: const Icon(Icons.bookmark_outline),
            title: const Text('跟读我收藏的句子'),
            subtitle: Text(sentenceCards.isEmpty ? '精读时收藏的整句会出现在这里' : '${sentenceCards.length} 句'),
            enabled: sentenceCards.isNotEmpty,
            onTap: () => Navigator.of(context).push(MaterialPageRoute(
                builder: (_) => PracticePage(
                    title: '跟读收藏句', items: sentenceCards.map(PracticeItem.fromCard).toList(), kind: 'shadow'))),
          ),
        ),
        if (sessions.isNotEmpty) ...[
          const SectionTitle('最近的对话'),
          for (final s in sessions)
            Card(
              child: ListTile(
                title: Text(s['title'] as String),
                subtitle: Text(s['summary'] as String, maxLines: 2, overflow: TextOverflow.ellipsis),
                trailing: Text(_score(s['data'] as String)),
              ),
            ),
        ],
      ]),
    );
  }

  static String _score(String data) {
    final m = RegExp(r'"score":\s*(\d+)').firstMatch(data);
    return m == null ? '' : '${m.group(1)} 分';
  }

  Future<void> _custom(BuildContext context) async {
    final ctrl = TextEditingController();
    var male = false;
    final text = await showDialog<String>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setS) => AlertDialog(
          title: const Text('描述你要预演的情境'),
          content: SizedBox(
            width: 480,
            child: Column(mainAxisSize: MainAxisSize.min, children: [
              TextField(
                controller: ctrl,
                maxLines: 4,
                autofocus: true,
                decoration: const InputDecoration(
                    hintText: '例如：明天要和导师讨论能不能把论文投到 Nature Water，他可能担心数据不够；我想说服他'),
              ),
              SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('对方用男声'),
                  value: male,
                  onChanged: (v) => setS(() => male = v)),
            ]),
          ),
          actions: [
            TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
            FilledButton(onPressed: () => Navigator.pop(ctx, ctrl.text.trim()), child: const Text('开始')),
          ],
        ),
      ),
    );
    if (text == null || text.isEmpty || !context.mounted) return;
    Navigator.of(context).push(MaterialPageRoute(builder: (_) => RoleplayPage(scenario: Scenario.custom(text, male: male))));
  }
}

/// 两列的功能入口。
class _FeatureGrid extends StatelessWidget {
  const _FeatureGrid({required this.items});

  final List<(IconData, String, String, Widget Function())> items;

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: (ctx, c) {
        final cols = c.maxWidth >= 700 ? 4 : 2;
        final w = (c.maxWidth - (cols - 1) * 8) / cols;
        return Wrap(spacing: 8, runSpacing: 8, children: [
          for (final (icon, title, sub, page) in items)
            SizedBox(
              width: w,
              child: Card(
                margin: EdgeInsets.zero,
                child: InkWell(
                  borderRadius: BorderRadius.circular(12),
                  onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => page())),
                  child: Padding(
                    padding: const EdgeInsets.all(12),
                    child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                      Icon(icon, color: Theme.of(context).colorScheme.primary),
                      const SizedBox(height: 6),
                      Text(title, style: const TextStyle(fontWeight: FontWeight.w600)),
                      Text(sub, style: Theme.of(context).textTheme.bodySmall, maxLines: 2, overflow: TextOverflow.ellipsis),
                    ]),
                  ),
                ),
              ),
            ),
        ]);
      });
}
