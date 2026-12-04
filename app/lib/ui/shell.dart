import 'package:material_ui/material_ui.dart';

import 'common.dart';
import 'progress_page.dart';
import 'read/papers_page.dart';
import 'review_page.dart';
import 'settings_page.dart';
import 'speak/speak_page.dart';
import 'today_page.dart';

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  static void goTo(BuildContext context, int index) => context.findAncestorStateOfType<_AppShellState>()?.go(index);

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  int index = 0;

  void go(int i) => setState(() => index = i);

  @override
  void initState() {
    super.initState();
    final app = appOf(context, listen: false);
    app.reminders.onOpen = _onNotification;
    app.reminders.launchPayload().then((p) {
      if (p != null && mounted) _onNotification(p);
    }, onError: (_) {});
  }

  /// 点通知打开：周报 → 进度页，其它 → 今日。
  void _onNotification(String payload) {
    if (!mounted) return;
    go(payload == 'weekly' ? 4 : 0);
  }

  static const destinations = [
    (Icons.today_outlined, Icons.today, '今日'),
    (Icons.style_outlined, Icons.style, '复习'),
    (Icons.menu_book_outlined, Icons.menu_book, '精读'),
    (Icons.record_voice_over_outlined, Icons.record_voice_over, '口语'),
    (Icons.insights_outlined, Icons.insights, '进度'),
    (Icons.settings_outlined, Icons.settings, '设置'),
  ];

  Widget _page(int i) => switch (i) {
        0 => const TodayPage(),
        1 => const ReviewPage(),
        2 => const PapersPage(),
        3 => const SpeakPage(),
        4 => const ProgressPage(),
        _ => const SettingsPage(),
      };

  @override
  Widget build(BuildContext context) {
    final wide = MediaQuery.sizeOf(context).width >= 760;
    final body = KeyedSubtree(key: ValueKey(index), child: _page(index));
    if (wide) {
      return Scaffold(
        body: Row(children: [
          NavigationRail(
            selectedIndex: index,
            onDestinationSelected: go,
            labelType: NavigationRailLabelType.all,
            leading: const Padding(
              padding: EdgeInsets.only(top: 12, bottom: 8),
              child: Text('HydroSpeak', style: TextStyle(fontWeight: FontWeight.w700)),
            ),
            destinations: [
              for (final d in destinations)
                NavigationRailDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: Text(d.$3)),
            ],
          ),
          const VerticalDivider(width: 1),
          Expanded(child: body),
        ]),
      );
    }
    return Scaffold(
      body: body,
      bottomNavigationBar: NavigationBar(
        selectedIndex: index,
        onDestinationSelected: go,
        labelBehavior: NavigationDestinationLabelBehavior.alwaysShow,
        destinations: [
          for (final d in destinations) NavigationDestination(icon: Icon(d.$1), selectedIcon: Icon(d.$2), label: d.$3),
        ],
      ),
    );
  }
}
