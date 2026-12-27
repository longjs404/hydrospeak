import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:open_filex/open_filex.dart';
import 'package:provider/provider.dart';
import 'package:url_launcher/url_launcher.dart';

import '../app_state.dart';
import '../services/speech.dart';
import '../services/wav.dart';

const brandBlue = Color(0xFF1F5FC8);

ThemeData buildTheme(Brightness b) {
  final scheme = ColorScheme.fromSeed(seedColor: brandBlue, brightness: b);
  return ThemeData(
    colorScheme: scheme,
    useMaterial3: true,
    fontFamilyFallback: const ['Microsoft YaHei UI', 'PingFang SC', 'Noto Sans CJK SC', 'sans-serif'],
    cardTheme: const CardThemeData(margin: EdgeInsets.symmetric(vertical: 6), clipBehavior: Clip.antiAlias),
    inputDecorationTheme: const InputDecorationTheme(border: OutlineInputBorder(), isDense: true),
  );
}

AppState appOf(BuildContext context, {bool listen = true}) => Provider.of<AppState>(context, listen: listen);

void showMessage(BuildContext context, String msg) {
  final m = ScaffoldMessenger.maybeOf(context);
  m?.hideCurrentSnackBar();
  m?.showSnackBar(SnackBar(content: Text(msg), duration: Duration(seconds: msg.length > 40 ? 6 : 3)));
}

/// 执行异步操作；出错时用中文提示，不让界面崩掉。
Future<T?> guarded<T>(BuildContext context, Future<T> Function() fn) async {
  try {
    return await fn();
  } on Exception catch (e) {
    if (context.mounted) showMessage(context, e.toString().replaceFirst('Exception: ', ''));
    return null;
  }
}

class SectionTitle extends StatelessWidget {
  const SectionTitle(this.text, {super.key, this.trailing});

  final String text;
  final Widget? trailing;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.fromLTRB(4, 16, 4, 6),
        child: Row(children: [
          Expanded(
              child: Text(text,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w600))),
          ?trailing,
        ]),
      );
}

class Bullet extends StatelessWidget {
  const Bullet(this.text, {super.key, this.color});

  final String text;
  final Color? color;

  @override
  Widget build(BuildContext context) => Padding(
        padding: const EdgeInsets.symmetric(vertical: 2),
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('•  ', style: TextStyle(color: color ?? Theme.of(context).colorScheme.primary)),
          Expanded(child: Text(text)),
        ]),
      );
}

/// 朗读按钮：点一下播放，播放中显示进度圈。
class SpeakButton extends StatefulWidget {
  const SpeakButton(this.text, {super.key, this.male = false, this.rate, this.icon = Icons.volume_up, this.tooltip});

  final String text;
  final bool male;
  final double? rate;
  final IconData icon;
  final String? tooltip;

  @override
  State<SpeakButton> createState() => _SpeakButtonState();
}

class _SpeakButtonState extends State<SpeakButton> {
  bool busy = false;

  @override
  Widget build(BuildContext context) => IconButton(
        tooltip: widget.tooltip ?? (widget.rate != null && widget.rate! < 1 ? '慢速朗读' : '朗读'),
        icon: busy
            ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
            : Icon(widget.icon),
        onPressed: busy
            ? () => appOf(context, listen: false).player.stop()
            : () async {
                setState(() => busy = true);
                await guarded(context,
                    () => appOf(context, listen: false).speak(widget.text, male: widget.male, rate: widget.rate));
                if (mounted) setState(() => busy = false);
              },
      );
}

/// 录音按钮：点一下开始，再点一下结束；超过 [maxSeconds] 自动结束。
class RecordButton extends StatefulWidget {
  const RecordButton({super.key, required this.onDone, this.maxSeconds = 30, this.label = '点击开始说', this.big = true});

  final Future<void> Function(Pcm pcm) onDone;
  final int maxSeconds;
  final String label;
  final bool big;

  @override
  State<RecordButton> createState() => _RecordButtonState();
}

class _RecordButtonState extends State<RecordButton> {
  Timer? _tick;
  int _seconds = 0;
  bool _processing = false;

  /// 正在进行的录音是不是这个按钮开始的（别处——比如免手动对话——开始的录音不归它管）。
  bool _mine = false;
  late final AppState _app = appOf(context, listen: false);

  Future<void> _toggle() async {
    final app = _app;
    final rec = app.recorder;
    if (rec.recording) {
      _tick?.cancel();
      _mine = false;
      final pcm = await rec.stop();
      if (!mounted) return;
      setState(() => _processing = true);
      if (pcm == null || pcm.seconds < 0.4) {
        showMessage(context, '录音太短，请再说一次');
      } else {
        await guarded(context, () => widget.onDone(pcm));
      }
      if (mounted) setState(() => _processing = false);
      return;
    }
    await app.player.stop();
    if (!mounted) return;
    final ok = await guarded(context, () async {
      await rec.start();
      return true;
    });
    if (ok == true) _mine = true;
    if (ok != true || !mounted) return;
    setState(() => _seconds = 0);
    _tick = Timer.periodic(const Duration(seconds: 1), (t) {
      if (!mounted) return;
      setState(() => _seconds++);
      if (_seconds >= widget.maxSeconds) _toggle();
    });
  }

  @override
  void initState() {
    super.initState();
    _app;                                     // 先取到依赖，dispose 时不再查找上下文
  }

  @override
  void dispose() {
    _tick?.cancel();
    if (_mine && _app.recorder.recording) _app.recorder.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final rec = context.watch<AppState>().recorder;
    final active = rec.recording;
    final scheme = Theme.of(context).colorScheme;
    final label = _processing ? '正在处理…' : (active ? '再点一下结束（$_seconds 秒）' : widget.label);
    final size = widget.big ? 76.0 : 52.0;
    return Column(mainAxisSize: MainAxisSize.min, children: [
      SizedBox(
        width: size,
        height: size,
        child: FilledButton(
          style: FilledButton.styleFrom(
            shape: const CircleBorder(),
            padding: EdgeInsets.zero,
            backgroundColor: active ? scheme.error : scheme.primary,
          ),
          onPressed: _processing ? null : _toggle,
          child: _processing
              ? const SizedBox(width: 26, height: 26, child: CircularProgressIndicator(strokeWidth: 3, color: Colors.white))
              : Icon(active ? Icons.stop_rounded : Icons.mic_rounded, size: size * 0.45),
        ),
      ),
      const SizedBox(height: 6),
      Text(label, style: Theme.of(context).textTheme.bodySmall),
    ]);
  }
}

Color scoreColor(BuildContext context, double? s) {
  if (s == null) return Theme.of(context).colorScheme.onSurfaceVariant;
  if (s >= 80) return Colors.green.shade700;
  if (s >= 60) return Colors.orange.shade800;
  return Colors.red.shade700;
}

/// 发音评测结果：分数 + 逐词着色（绿好、橙一般、红差，漏读划线）。
class PronView extends StatelessWidget {
  const PronView(this.r, {super.key});

  final PronResult r;

  @override
  Widget build(BuildContext context) {
    Widget chip(String name, double? v) => v == null
        ? const SizedBox.shrink()
        : Padding(
            padding: const EdgeInsets.only(right: 6, bottom: 6),
            child: Chip(
              visualDensity: VisualDensity.compact,
              label: Text('$name ${v.toStringAsFixed(0)}', style: TextStyle(color: scoreColor(context, v))),
            ),
          );
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      Wrap(children: [
        chip('总分', r.overall),
        chip('准确', r.accuracy),
        chip('流利', r.fluency),
        chip('完整', r.completeness),
        chip('韵律', r.prosody),
      ]),
      if (r.words.isNotEmpty)
        Text.rich(TextSpan(children: [
          for (final w in r.words)
            TextSpan(
              text: '${w.word} ',
              style: TextStyle(
                fontSize: 17,
                color: w.error == 'omission' ? Colors.grey : scoreColor(context, w.score ?? (w.error.isEmpty ? 90 : 40)),
                decoration: w.error == 'omission' ? TextDecoration.lineThrough : null,
                fontWeight: w.error == 'mispronunciation' ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
        ])),
      if (r.recognized.isNotEmpty)
        Padding(
          padding: const EdgeInsets.only(top: 6),
          child: Text('识别为：${r.recognized}', style: Theme.of(context).textTheme.bodySmall),
        ),
      Padding(
        padding: const EdgeInsets.only(top: 2),
        child: Text('评分：${r.provider}', style: Theme.of(context).textTheme.labelSmall),
      ),
    ]);
  }
}

class EmptyHint extends StatelessWidget {
  const EmptyHint({super.key, required this.icon, required this.text, this.action});

  final IconData icon;
  final String text;
  final Widget? action;

  @override
  Widget build(BuildContext context) => Center(
        child: Padding(
          padding: const EdgeInsets.all(32),
          child: Column(mainAxisSize: MainAxisSize.min, children: [
            Icon(icon, size: 48, color: Theme.of(context).colorScheme.outline),
            const SizedBox(height: 12),
            Text(text, textAlign: TextAlign.center),
            if (action != null) ...[const SizedBox(height: 12), action!],
          ]),
        ),
      );
}

/// 页面停留计时：离开时记一段练习时长。
mixin PracticeTimer<T extends StatefulWidget> on State<T> {
  final Stopwatch practiceWatch = Stopwatch();
  int practiceItems = 0;
  int _speechTurn = 0;
  Timer? _switchTimer;
  late final String _turnTag = 'next-$hashCode';

  // Ignore an older audio request when synthesis finishes after another tap.
  void speakNext(String text, {bool male = false, double? rate, Future<void> Function()? play}) {
    final app = _practiceApp;
    final turn = ++_speechTurn;
    _switchTimer?.cancel();
    if (app.player.current == _turnTag) unawaited(app.player.stop());
    bool valid() => mounted && turn == _speechTurn &&
        (ModalRoute.of(context)?.isCurrent ?? true) && !app.recorder.recording &&
        app.settings.local<bool>('auto_next_voice', true);
    if (text.trim().isEmpty || !valid()) return;
    _switchTimer = Timer(const Duration(milliseconds: 140), () async {
      if (!valid()) return;
      try {
        if (play != null) {
          await play();
        } else {
          await app.speak(text, male: male, rate: rate, tag: _turnTag, mayPlay: valid);
        }
      } catch (_) {
        if (mounted && valid()) showMessage(context, '未能自动朗读，可点喇叭重试或在设置里检查语音服务');
      }
    });
  }
  late final AppState _practiceApp;

  String get practiceKind;

  String get practiceRef => '';

  @override
  void initState() {
    super.initState();
    _practiceApp = appOf(context, listen: false);
    practiceWatch.start();
  }

  void flushPractice() {
    final secs = practiceWatch.elapsed.inSeconds;
    practiceWatch
      ..reset()
      ..start();
    if (secs < 10 && practiceItems == 0) return;
    // 离开页面前没操作超过 15 分钟的部分不算（可能放着没管）
    final items = practiceItems, kind = practiceKind, ref = practiceRef, study = _practiceApp.study;
    practiceItems = 0;
    // 推迟到当前帧结束：dispose 期间组件树锁定，不能触发重建
    scheduleMicrotask(() => study.logPractice(kind, secs.clamp(0, 15 * 60), items: items, ref: ref));
  }

  @override
  void dispose() {
    _speechTurn++;
    _switchTimer?.cancel();
    if (_practiceApp.player.current == _turnTag) scheduleMicrotask(() => _practiceApp.player.stop());
    flushPractice();
    super.dispose();
  }
}

/// 用系统默认程序打开本机文件（PDF、音频等）。安卓经 FileProvider 交给其它应用；电脑上直接交给系统。
Future<String?> openLocalFile(String path, {String? mime}) async {
  if (Platform.isAndroid || Platform.isIOS) {
    final r = await OpenFilex.open(path, type: mime);
    return r.type == ResultType.done ? null : (r.message.isEmpty ? '没有能打开这个文件的应用' : r.message);
  }
  final ok = await launchUrl(Uri.file(path));
  return ok ? null : '打不开文件：$path';
}

/// 用系统打开链接（网页、litdesk:// 这类别的软件的链接）；打不开时在页面底部提示。
Future<void> openExternal(BuildContext context, String url) async {
  final uri = Uri.tryParse(url);
  var ok = false;
  try {
    ok = uri != null && await launchUrl(uri, mode: LaunchMode.externalApplication);
  } catch (_) {}
  if (!ok && context.mounted) showMessage(context, '打不开链接：$url');
}

/// 确认对话框：点确认按钮返回 true。
Future<bool> confirmDialog(BuildContext context, String title, String body, {String ok = '删除'}) async =>
    await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Text(title),
        content: Text(body),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx, false), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, true), child: Text(ok)),
        ],
      ),
    ) ??
    false;
