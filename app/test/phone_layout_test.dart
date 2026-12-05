import 'package:flutter_test/flutter_test.dart';
import 'package:hydrospeak/app_state.dart';
import 'package:hydrospeak/core/settings.dart';
import 'package:hydrospeak/ui/listen/listening_page.dart';
import 'package:hydrospeak/ui/listen/podcast_page.dart';
import 'package:hydrospeak/ui/notebook_page.dart';
import 'package:hydrospeak/ui/speak/diary_page.dart';
import 'package:hydrospeak/ui/speak/interview_bank_page.dart';
import 'package:hydrospeak/ui/speak/pron_page.dart';
import 'package:hydrospeak/ui/speak/rehearsal_page.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'listen_features_test.dart' show podcastLlm;
import 'ui_test.dart' show loadContent;

/// 手机宽度（360 dp）下各个专项页面不溢出。
Future<void> phone(WidgetTester tester, AppState app, Widget page) async {
  tester.view.physicalSize = const Size(1080, 2220);
  tester.view.devicePixelRatio = 3.0;
  addTearDown(tester.view.resetPhysicalSize);
  addTearDown(tester.view.resetDevicePixelRatio);
  await tester.pumpWidget(ChangeNotifierProvider<AppState>.value(value: app, child: MaterialApp(key: UniqueKey(), home: page)));
  await tester.pumpAndSettle();
}

void main() {
  testWidgets('论文播客：生成前、生成后', (tester) async {
    final app = AppState.test(content: loadContent(), llmClient: podcastLlm([]));
    await app.settings.saveProviders(ProviderConfig()..set('deepseek', 'api_key', 'sk-test'));
    await phone(tester, app,
        const PodcastPage(paperKey: 'k', title: 'A long paper title about permafrost thaw and runoff on the Tibetan Plateau', paras: ['x']));
    await tester.tap(find.text('生成播客'));
    await tester.pumpAndSettle();
    expect(find.text('So what is this paper about?'), findsOneWidget);
  });

  testWidgets('精听：列表和逐句页', (tester) async {
    final app = AppState.test(content: loadContent());
    app.docs.put('listen', 'l1', {
      'title': 'A very long recording title from the AGU Fall Meeting 2025 hydrology session',
      'ext': 'mp3',
      'device': 'other',
      'sentences': [
        {'s': 0, 'e': 3000, 't': 'Good morning, everyone.'},
      ],
      'zh': <String>[],
    });
    await phone(tester, app, const ListeningPage());
    await tester.ensureVisible(find.textContaining('A very long recording'));
    await tester.pumpAndSettle();
    await tester.tap(find.textContaining('A very long recording'));
    await tester.pumpAndSettle();
    expect(find.text('第 1 / 1 句'), findsOneWidget);
  });

  testWidgets('词汇本：最近查过', (tester) async {
    final app = AppState.test(content: loadContent());
    for (final w in ['evapotranspiration', 'snow water equivalent', 'albedo', 'nonstationarity', 'baseflow recession']) {
      app.docs.record('lookup', {'w': w, 'zh': 'zh', 'src': 'clip'});
    }
    await phone(tester, app, const NotebookPage.words());
    expect(find.text('albedo'), findsOneWidget);
  });

  testWidgets('面试答案库：列表和一道题', (tester) async {
    final app = AppState.test(content: loadContent());
    await phone(tester, app, const InterviewBankPage());
    await tester.tap(find.text('Tell me about yourself.'));
    await tester.pumpAndSettle();
    expect(find.text('Tell me about yourself.'), findsWidgets);
  });

  testWidgets('汇报排练、口语日记、发音诊断', (tester) async {
    final app = AppState.test(content: loadContent());
    await phone(tester, app, const RehearsalPage());
    await tester.tap(find.text('粘贴讲稿'));
    await tester.pumpAndSettle();
    await tester.enterText(find.byType(TextField).first, 'Group meeting on frozen ground hydrology and runoff projections');
    await tester.enterText(find.byType(TextField).last, 'Title slide\n\nMethods: differentiable model\n\nResults');
    await tester.tap(find.text('创建'));
    await tester.pumpAndSettle();
    expect(tester.takeException(), isNull);

    await phone(tester, app, const DiaryPage());
    expect(find.text('今天的题目'), findsOneWidget);

    for (var i = 0; i < 6; i++) {
      app.docs.record('pron', {
        'o': 60,
        'words': [
          {'w': 'thermal', 's': 40, 'e': 'mispronunciation', 'p': [['θ', 25], ['ɝ', 80], ['m', 90]]},
        ],
      });
    }
    await phone(tester, app, const PronDiagnosisPage());
    expect(find.text('你最弱的几个音'), findsOneWidget);
  });
}
