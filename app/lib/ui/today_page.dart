import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/study.dart';
import '../core/sync.dart';
import '../core/util.dart';
import 'common.dart';
import 'listen/listening_page.dart';
import 'review_page.dart';
import 'shell.dart';
import 'speak/capsule_page.dart';
import 'speak/practice_page.dart';
import 'skill_plan.dart';
import 'wordbook/wordbook_home.dart';

class TodayPage extends StatelessWidget {
  const TodayPage({super.key});

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final study = app.study;
    final target = app.settings.dailyMinutes;
    final today = study.today;
    final minutes = today.seconds / 60;
    final due = study.dueCards(newPerDay: app.settings.newPerDay);
    final streak = study.streak();
    final week = study.recentDays(14);
    final now = DateTime.now();
    final done = minutes >= target;
    final scheme = Theme.of(context).colorScheme;
    return Scaffold(
      appBar: AppBar(title: Text('${now.month} 月 ${now.day} 日')),
      body: RefreshIndicator(
        onRefresh: () => app.sync.syncNow(),
        child: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 24), children: [
          Card(
            child: Padding(
              padding: const EdgeInsets.all(16),
              child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
                Row(children: [
                  Expanded(
                    child: Text(done ? '今天的目标完成了' : '今天已练 ${minutes.toStringAsFixed(0)} / $target 分钟',
                        style: Theme.of(context).textTheme.titleLarge),
                  ),
                  Icon(Icons.local_fire_department, color: streak > 0 ? Colors.deepOrange : scheme.outline),
                  Text(' $streak 天', style: Theme.of(context).textTheme.titleMedium),
                ]),
                const SizedBox(height: 10),
                LinearProgressIndicator(value: (minutes / target).clamp(0, 1).toDouble(), minHeight: 8),
                const SizedBox(height: 10),
                Wrap(spacing: 8, children: [
                  for (final e in today.byKind.entries)
                    Chip(visualDensity: VisualDensity.compact, label: Text('${_kindName(e.key)} ${(e.value / 60).ceil()} 分')),
                ]),
              ]),
            ),
          ),
          const SectionTitle('听说读写'),
          SkillPlanCard(app: app),
          const SectionTitle('今日套餐'),
          _ActionTile(
            icon: Icons.style,
            title: '复习卡片',
            subtitle: due.isEmpty ? '今天没有要复习的卡片' : '${due.length} 张待复习，约 ${(due.length * 0.4).ceil()} 分钟',
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ReviewSessionPage())),
          ),
          _wordBookTile(context, app),
          _ActionTile(
            icon: Icons.record_voice_over,
            title: app.settings.quietMode ? '口语（安静模式下先跳过）' : '情景口语',
            subtitle: '博后面试、做汇报、small talk、博后日常、生活场景',
            onTap: () => AppShell.goTo(context, 3),
          ),
          _ActionTile(
            icon: Icons.menu_book,
            title: '精读论文',
            subtitle: '从 EndNote 的 DailyRead 库里挑一篇，读一段、说一段',
            onTap: () => AppShell.goTo(context, 2),
          ),
          if (capsuleDue(app))
            _ActionTile(
              icon: Icons.hourglass_bottom,
              title: '进步时间胶囊',
              subtitle: capsuleEntries(app).isEmpty ? '录一段一分钟的自我介绍，作为以后对比的起点' : '该录这个月的了：同一个题目，看看和以前比有什么变化',
              onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const CapsulePage())),
            ),
          _ActionTile(
            icon: Icons.headphones,
            title: '听力',
            subtitle: '论文播客（两位主持人讲你的论文）、会议报告录音逐句精听',
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ListeningPage())),
          ),
          _ActionTile(
            icon: Icons.bolt,
            title: '3 分钟迷你练习',
            subtitle: '5 张卡片 + 3 个发音练习，保住连续天数',
            onTap: () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => const ReviewSessionPage(limit: 5, thenDrills: true))),
          ),
          SwitchListTile(
            contentPadding: const EdgeInsets.symmetric(horizontal: 4),
            title: const Text('安静模式'),
            subtitle: const Text('不方便出声时，只做看和听的练习'),
            value: app.settings.quietMode,
            onChanged: (v) => app.settings.setLocal('quiet_mode', v),
          ),
          const SectionTitle('最近两周'),
          _WeekBars(days: week, target: target),
          const SectionTitle('同步'),
          _SyncTile(app: app),
          if (!app.speech.canAssess || !app.llm.available)
            Card(
              color: scheme.secondaryContainer,
              child: ListTile(
                leading: const Icon(Icons.key),
                title: const Text('还有服务没配置'),
                subtitle: Text([
                  if (!app.llm.available) '大模型（释义、对话、反馈）',
                  if (!app.speech.canAssess) '发音评测',
                  if (!app.speech.canTranscribe) '语音识别',
                ].join('、')),
                trailing: const Icon(Icons.chevron_right),
                onTap: () => AppShell.goTo(context, 5),
              ),
            ),
        ]),
      ),
    );
  }

  /// 单词本：今天还能学几个新词；LitDesk 刚发来的生词表也在这里提一句。
  static Widget _wordBookTile(BuildContext context, AppState app) {
    final wb = app.wordbooks;
    final book = wb.current;
    final left = wb.leftToday();
    final recent = wb.imported().where((b) {
      final t = DateTime.tryParse(b.updated);
      return t != null && t.isAfter(DateTime.now().subtract(const Duration(days: 3)));
    }).firstOrNull;
    return _ActionTile(
      icon: Icons.auto_stories_outlined,
      title: book == null ? '单词本' : (left > 0 ? '单词本：今天还可以学 $left 个新词' : '单词本：今天的新词学完了'),
      subtitle: [
        if (book != null) '正在学《${book.title}》',
        if (recent != null) '新收到生词表《${recent.title}》（${recent.words.length} 个）',
      ].join('\n'),
      onTap: () {
        if (book != null && left > 0 && wb.nextNew(book, 1).isNotEmpty) {
          startLearning(context, book);
        } else {
          Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => const WordBookHomePage()));
        }
      },
    );
  }

  static String _kindName(String k) => switch (k) {
        'review' => '复习',
        'read' => '精读',
        'retell' => '复述',
        'roleplay' => '对话',
        'interview' => '面试',
        'shadow' => '跟读',
        'drill' => '发音',
        'vocab' => '词汇',
        'writing' => '写作',
        'summary' => '摘要',
        'paraphrase' => '改写',
        'timed_read' => '限时阅读',
        'impromptu' => '即兴',
        _ => k,
      };
}

class _ActionTile extends StatelessWidget {
  const _ActionTile({required this.icon, required this.title, required this.subtitle, required this.onTap});

  final IconData icon;
  final String title;
  final String subtitle;
  final VoidCallback onTap;

  @override
  Widget build(BuildContext context) => Card(
        child: ListTile(
          leading: CircleAvatar(child: Icon(icon)),
          title: Text(title),
          subtitle: Text(subtitle),
          trailing: const Icon(Icons.chevron_right),
          onTap: onTap,
        ),
      );
}

class _WeekBars extends StatelessWidget {
  const _WeekBars({required this.days, required this.target});

  final List<DayStat> days;
  final int target;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final maxMin = [target.toDouble(), ...days.map((d) => d.seconds / 60.0)].reduce((a, b) => a > b ? a : b);
    return SizedBox(
      height: 110,
      child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: [
        for (final d in days)
          Expanded(
            child: Padding(
              padding: const EdgeInsets.symmetric(horizontal: 2),
              child: Column(mainAxisAlignment: MainAxisAlignment.end, children: [
                Tooltip(
                  message: '${d.day}：${(d.seconds / 60).toStringAsFixed(0)} 分钟',
                  child: Container(
                    height: (d.seconds / 60.0 / maxMin * 80).clamp(2, 80).toDouble(),
                    decoration: BoxDecoration(
                      color: d.seconds >= target * 60 ? scheme.primary : scheme.primary.withValues(alpha: 0.35),
                      borderRadius: BorderRadius.circular(3),
                    ),
                  ),
                ),
                const SizedBox(height: 4),
                Text(parseDayKey(d.day).day.toString(), style: Theme.of(context).textTheme.labelSmall),
              ]),
            ),
          ),
      ]),
    );
  }
}

class _SyncTile extends StatelessWidget {
  const _SyncTile({required this.app});

  final AppState app;

  @override
  Widget build(BuildContext context) {
    final s = app.sync;
    final last = int.tryParse(app.db.meta('last_sync_ok') ?? '') ?? 0;
    final when = last == 0 ? '从未同步' : '上次成功：${_ago(last)}';
    final (icon, text) = switch (s.state) {
      SyncState.running => (Icons.sync, '正在同步…'),
      SyncState.error => (Icons.sync_problem, s.message),
      SyncState.notConfigured => (Icons.sync_disabled, '还没有设置 Hub：在 设置 › Hub 里填写地址和令牌'),
      _ => (Icons.cloud_done, s.message.isEmpty ? when : '${s.message} · $when'),
    };
    return Card(
      child: ListTile(
        leading: Icon(icon, color: s.state == SyncState.error ? Theme.of(context).colorScheme.error : null),
        title: Text(text),
        subtitle: Text('待上传 ${app.log.unpushedCount} 条'),
        trailing: IconButton(icon: const Icon(Icons.refresh), onPressed: () => app.sync.syncNow()),
        onTap: s.state == SyncState.notConfigured ? () => AppShell.goTo(context, 5) : null,
      ),
    );
  }

  static String _ago(int ms) {
    final d = DateTime.now().difference(DateTime.fromMillisecondsSinceEpoch(ms));
    if (d.inMinutes < 1) return '刚刚';
    if (d.inHours < 1) return '${d.inMinutes} 分钟前';
    if (d.inDays < 1) return '${d.inHours} 小时前';
    return '${d.inDays} 天前';
  }
}

/// 迷你练习的后半段：3 个随机发音练习。
List<PracticeItem> miniDrills(AppState app) {
  final all = [for (final s in app.content.drills.where((s) => s.id != 'usuk')) ...s.items];
  all.shuffle();
  return all.take(3).map(PracticeItem.fromDrill).toList();
}
