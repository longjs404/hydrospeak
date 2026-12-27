import 'package:longjs_linkhub/plans.dart' as shared;
import 'dart:io';

import 'package:app_links/app_links.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import 'app_state.dart';
import 'ui/common.dart';
import 'ui/shell.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  try {
    final state = await AppState.create();
    runApp(ChangeNotifierProvider<AppState>.value(value: state, child: const HydroSpeakApp()));
    if (Platform.isWindows) {
      // hydrospeak:// 链接：第一次启动带的和之后别的软件转过来的都从这里来（LitDesk 等，见 docs/LINKAGE.md）
      AppLinks().uriLinkStream.listen((u) => state.linkhub.handleLink('$u'), onError: (_) {});
    }
    await state.startBackground();
  } catch (e, st) {
    runApp(StartupError('$e\n\n$st'));
  }
}

class HydroSpeakApp extends StatelessWidget {
  const HydroSpeakApp({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
        title: 'HydroSpeak',
        debugShowCheckedModeBanner: false,
        theme: buildTheme(Brightness.light),
        darkTheme: buildTheme(Brightness.dark),
        home: shared.PlanFrame(
        root: context.select<AppState, String>((s) => s.linkhub.enabled ? s.linkhub.dir : ''),
        child: const AppShell(),
      ),
      );
}

class StartupError extends StatelessWidget {
  const StartupError(this.message, {super.key});

  final String message;

  @override
  Widget build(BuildContext context) => MaterialApp(
        home: Scaffold(
          appBar: AppBar(title: const Text('HydroSpeak 启动失败')),
          body: SingleChildScrollView(padding: const EdgeInsets.all(16), child: SelectableText(message)),
        ),
      );
}
