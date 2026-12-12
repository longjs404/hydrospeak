import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';
import 'package:material_ui/material_ui.dart';

import '../app_state.dart';
import '../services/clip_watcher.dart';
import '../services/home_widget_sync.dart';
import '../services/linkhub.dart';
import 'common.dart';
import 'notebook_page.dart';
import 'progress_page.dart';
import 'read/clip_lookup.dart';
import 'read/lookup_sheets.dart';
import 'read/papers_page.dart';
import 'read/reader_page.dart';
import 'review_page.dart';
import 'settings_page.dart';
import 'speak/speak_page.dart';
import 'today_page.dart';
import 'wordbook/book_page.dart';
import 'wordbook/wordbook_home.dart';

class AppShell extends StatefulWidget {
  const AppShell({super.key});

  static void goTo(BuildContext context, int index) => context.findAncestorStateOfType<_AppShellState>()?.go(index);

  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> with WidgetsBindingObserver {
  int index = 0;
  late final AppState app = appOf(context, listen: false);

  void go(int i) => setState(() => index = i);

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    app.reminders.onOpen = _onNotification;
    app.reminders.launchPayload().then((p) {
      if (p != null && mounted) _onNotification(p);
    }, onError: (_) {});
    app.addListener(_syncClip);
    _syncClip();
    // LitDesk、ReviewMe 里点 hydrospeak:// 链接（docs/LINKAGE.md）
    _linkSub = app.linkhub.opens.listen(_onLink);
    app.linkhub.addListener(_onLinkHub);
    final early = app.linkhub.takePending();
    if (early != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted) _onLink(early);
      });
    }
    if (!kIsWeb && Platform.isAndroid) {
      // 桌面小组件：数据变了过几秒刷新一次；点小组件打开复习页
      app.addListener(_scheduleWidget);
      _scheduleWidget();
      HomeWidget.initiallyLaunchedFromHomeWidget().then(_onWidget, onError: (_) {});
      _widgetSub = HomeWidget.widgetClicked.listen(_onWidget, onError: (_) {});
    }
  }

  Timer? _widgetTimer;
  StreamSubscription<Uri?>? _widgetSub;
  StreamSubscription<LinkTarget>? _linkSub;

  void _scheduleWidget() {
    _widgetTimer?.cancel();
    _widgetTimer = Timer(const Duration(seconds: 3), () => updateHomeWidget(app));
  }

  void _onWidget(Uri? uri) {
    if (uri != null && uri.host == 'widget' && mounted) go(1);
  }

  /// 窗口回到前台：马上看一眼联动收件箱（刚在 LitDesk 里发来的句子不用等一分钟）。
  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) app.linkhub.tick();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    app.removeListener(_syncClip);
    app.removeListener(_scheduleWidget);
    _widgetTimer?.cancel();
    _widgetSub?.cancel();
    _linkSub?.cancel();
    app.linkhub.removeListener(_onLinkHub);
    app.clip.stop();
    super.dispose();
  }

  /// 点通知打开：查词 → 词卡，周报 → 进度页，其它 → 今日。
  void _onNotification(String payload) {
    if (!mounted) return;
    if (payload.startsWith('lookup:')) {
      bringAppToFront();
      _showWord(payload.substring(7));
      return;
    }
    go(payload == 'weekly' ? 4 : 0);
  }

  /// 收到 LitDesk 发来的生词表：提示一下，可以直接打开。
  void _onLinkHub() {
    final v = app.linkhub.lastVocab;
    if (v == null || !mounted) return;
    app.linkhub.lastVocab = null;
    final m = ScaffoldMessenger.maybeOf(context);
    m?.hideCurrentSnackBar();
    m?.showSnackBar(SnackBar(
      content: Text('收到生词表《${v.$2}》（${v.$3} 个词），已放进单词本'),
      duration: const Duration(seconds: 8),
      action: SnackBarAction(
        label: '打开',
        onPressed: () => Navigator.of(context).push(MaterialPageRoute<void>(builder: (_) => BookPage(bookId: v.$1))),
      ),
    ));
  }

  /// hydrospeak://sentences 打开句子本；hydrospeak://wordbook 打开单词本；hydrospeak://paper 切到精读，在 EndNote 文献里找到这篇后打开阅读。
  Future<void> _onLink(LinkTarget t) async {
    if (!mounted) return;
    final nav = Navigator.of(context);
    if (t.kind == 'sentences') {
      nav.popUntil((r) => r.isFirst);
      await nav.push(MaterialPageRoute<void>(builder: (_) => const NotebookPage.sentences()));
      return;
    }
    if (t.kind == 'wordbook') {
      nav.popUntil((r) => r.isFirst);
      if (t.book.isNotEmpty && app.wordbooks.book(t.book) == null) app.linkhub.tick(); // 生词表可能刚放进收件箱
      final found = t.book.isNotEmpty && app.wordbooks.book(t.book) != null;
      unawaited(nav.push(MaterialPageRoute<void>(builder: (_) => const WordBookHomePage())));
      if (found) {
        await nav.push(MaterialPageRoute<void>(builder: (_) => BookPage(bookId: t.book)));
      } else if (t.book.isNotEmpty && mounted) {
        showMessage(context, '还没收到这本生词表：LitDesk 发出后，电脑版或 Hub 一分钟内会收到');
      }
      return;
    }
    nav.popUntil((r) => r.isFirst);
    go(2);
    final hub = app.hub();
    if (hub == null) {
      showMessage(context, '还没有设置 Hub，读不到 EndNote 里的论文：在 设置 › Hub 里填写地址和令牌');
      return;
    }
    Map<String, dynamic>? paper;
    try {
      paper = LinkHubService.pickPaper(await hub.papers(), t);
    } on Exception catch (e) {
      if (mounted) showMessage(context, '读取论文列表失败：$e');
      return;
    } finally {
      hub.close();
    }
    if (!mounted) return;
    if (paper == null) {
      showMessage(context, 'EndNote 库里没有找到这篇${t.title.isEmpty ? '' : '：${t.title}'}');
    } else if (paper['has_pdf'] != true) {
      showMessage(context, '这篇在 EndNote 里没有 PDF 附件');
    } else {
      final hit = paper;
      await nav.push(MaterialPageRoute<void>(builder: (_) => ReaderPage(paper: hit)));
    }
  }

  void _showWord(String word) {
    if (word.isNotEmpty) showWordSheet(context, word, '', source: const {'from': 'clipboard'});
  }

  /// 按设置开关复制即查词（只在 Windows 上）。
  void _syncClip() {
    final want = ClipWatcher.supported && app.settings.clipLookup;
    if (want && !app.clip.running) {
      app.clip.start(_onClipWord);
    } else if (!want && app.clip.running) {
      app.clip.stop();
    }
  }

  /// 复制了一个英文词：本程序在前台时在页面底部提示，否则弹系统通知（点开看详情、加入词汇本）。
  void _onClipWord(String word) {
    if (!mounted) return;
    final r = clipLookup(app, word);
    if (r == null) return;
    app.docs.record('lookup', {'w': word, 'zh': r.zh, 'src': 'clip'});
    if (appInForeground() ?? false) {
      ScaffoldMessenger.of(context)
        ..hideCurrentSnackBar()
        ..showSnackBar(SnackBar(
          content: Text('${r.title}\n${r.body}'),
          duration: const Duration(seconds: 6),
          action: SnackBarAction(label: '详情', onPressed: () => _showWord(word)),
        ));
    } else {
      unawaited(app.reminders.showNow(20, r.title, r.body, payload: 'lookup:$word'));
    }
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
