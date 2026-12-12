import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../core/stats.dart';
import '../core/util.dart';
import '../core/word_quiz.dart';
import 'listen/dictation_pages.dart';
import 'listen/listening_page.dart';
import 'read/timed_reading_page.dart';
import 'read/vocab_list_page.dart';
import 'shell.dart';
import 'speak/diary_page.dart';
import 'speak/impromptu_page.dart';
import 'speak/shadowing_page.dart';
import 'write/paraphrase_page.dart';
import 'write/summary_page.dart';
import 'write/writing_studio_page.dart';
import 'wordbook/quiz_page.dart';
import 'wordbook/wordbook_home.dart';

/// 四项技能。
const skills = ['listen', 'speak', 'read', 'write'];
const skillNames = {'listen': '听', 'speak': '说', 'read': '读', 'write': '写'};

/// 练习类别归到四项技能：复习卡片和词汇算“读”，对话、表达、发音都算“说”。
String skillOf(String kind) => switch (practiceGroupOf(kind)) {
      'listen' => 'listen',
      'read' || 'review' => 'read',
      'write' => 'write',
      _ => 'speak',
    };

/// 今天每项技能练了多少秒。
Map<String, int> skillSeconds(Map<String, int> byKind) {
  final out = {for (final s in skills) s: 0};
  byKind.forEach((k, v) => out[skillOf(k)] = (out[skillOf(k)] ?? 0) + v);
  return out;
}

/// 每天轮换的一项练习。
class SkillActivity {
  const SkillActivity(this.title, this.subtitle, this.open);

  final String title;
  final String subtitle;
  final void Function(BuildContext context) open;
}

void _push(BuildContext context, Widget page) => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => page));

final skillActivities = <String, List<SkillActivity>>{
  'listen': [
    SkillActivity('精听训练', '会议报告录音逐句精听、论文播客', (c) => _push(c, const ListeningPage())),
    SkillActivity('句子听写', '听一句写一句，按词批改', (c) => _push(c, const SentenceDictationPage())),
    SkillActivity('数字听力', '年份、百分比、单位，最容易听错的地方', (c) => _push(c, const NumbersDrillPage())),
    SkillActivity('生活对话', '24 个出国生活场景，连播着听', (c) => _push(c, const VocabListPage(kind: 'life'))),
    SkillActivity('单词听写', '听单词本里学过的词，拼出来', (c) => _push(c, const QuizPage(mode: QuizMode.listen))),
  ],
  'speak': [
    SkillActivity('即兴应答', '准备 15 秒，回答一个突然的问题', (c) => _push(c, const ImpromptuPage())),
    SkillActivity('影子跟读', '听一句跟一句，每句打发音分', (c) => _push(c, const ShadowingPage())),
    SkillActivity('情景对话', '和 AI 演面试、开会、生活场景', (c) => AppShell.goTo(c, 3)),
    SkillActivity('口语日记', '说一两分钟今天的事', (c) => _push(c, const DiaryPage())),
  ],
  'read': [
    SkillActivity('限时阅读', '计时读一篇摘要，做三道理解题', (c) => _push(c, const TimedReadingPage())),
    SkillActivity('精读论文', '读一段、说一段，生词写进 PDF', (c) => AppShell.goTo(c, 2)),
    SkillActivity('高频词汇', '你的论文里最常用的词和原句', (c) => _push(c, const VocabListPage())),
    SkillActivity('单词本', '每天一组水文气象和科研写作词，学完就进复习', (c) => _push(c, const WordBookHomePage())),
  ],
  'write': [
    SkillActivity('场景写作', '写一封工作或生活里的邮件，看批改和范文', (c) => _push(c, const WritingStudioPage())),
    SkillActivity('读后写摘要', '读一篇摘要，用自己的话写 3～5 句', (c) => _push(c, const SummaryPage())),
    SkillActivity('改写练习', '把论文句子换成自己的话', (c) => _push(c, const ParaphrasePage())),
  ],
};

/// 今天这项技能轮到哪个练习：按日期轮换，可以手动换（只影响今天）。
SkillActivity activityFor(AppState app, String skill, DateTime now) {
  final list = skillActivities[skill]!;
  final day = now.difference(DateTime(2026)).inDays;
  final shift = app.settings.local('plan_shift_${skill}_${dayKey(now)}', 0);
  return list[(day + shift + skills.indexOf(skill)) % list.length];
}

/// 今日计划卡片：听说读写各一项，每项目标是每日目标的四分之一（至少 5 分钟），练够了打勾。
class SkillPlanCard extends StatelessWidget {
  const SkillPlanCard({super.key, required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final secs = skillSeconds(app.study.today.byKind);
    final target = (app.settings.dailyMinutes / 4).ceil().clamp(5, 60);
    final scheme = Theme.of(context).colorScheme;
    final done = skills.where((s) => (secs[s] ?? 0) >= target * 60).length;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(4, 8, 4, 4),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 0, 12, 4),
            child: Text('听说读写各练 $target 分钟 · 已完成 $done / 4', style: Theme.of(context).textTheme.bodySmall),
          ),
          for (final s in skills)
            () {
              final a = activityFor(app, s, now);
              final min = ((secs[s] ?? 0) / 60).floor();
              final ok = (secs[s] ?? 0) >= target * 60;
              return ListTile(
                leading: CircleAvatar(
                  backgroundColor: ok ? scheme.primary : scheme.secondaryContainer,
                  foregroundColor: ok ? scheme.onPrimary : scheme.onSecondaryContainer,
                  child: Text(skillNames[s]!, style: const TextStyle(fontWeight: FontWeight.w700)),
                ),
                title: Text(a.title),
                subtitle: Text('${a.subtitle} · 今天 $min/$target 分', maxLines: 2, overflow: TextOverflow.ellipsis),
                trailing: Row(mainAxisSize: MainAxisSize.min, children: [
                  if (ok) Icon(Icons.check_circle, color: scheme.primary),
                  IconButton(
                    tooltip: '换一个',
                    icon: const Icon(Icons.swap_horiz),
                    onPressed: () {
                      final key = 'plan_shift_${s}_${dayKey(now)}';
                      app.settings.setLocal(key, app.settings.local(key, 0) + 1);
                    },
                  ),
                ]),
                onTap: () => a.open(context),
              );
            }(),
        ]),
      ),
    );
  }
}
