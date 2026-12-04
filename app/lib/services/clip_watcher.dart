import 'dart:async';
import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:flutter/foundation.dart' show kIsWeb;
import 'package:flutter/services.dart';

typedef _U32Native = Uint32 Function();
typedef _U32Dart = int Function();
typedef _HwndNative = IntPtr Function();
typedef _HwndDart = int Function();
typedef _PidNative = Uint32 Function(IntPtr hwnd, Pointer<Uint32> pid);
typedef _PidDart = int Function(int hwnd, Pointer<Uint32> pid);
typedef _FindNative = IntPtr Function(IntPtr parent, IntPtr after, Pointer<Utf16> cls, Pointer<Utf16> title);
typedef _FindDart = int Function(int parent, int after, Pointer<Utf16> cls, Pointer<Utf16> title);
typedef _HwndIntNative = Int32 Function(IntPtr hwnd, Int32 cmd);
typedef _HwndIntDart = int Function(int hwnd, int cmd);
typedef _HwndBoolNative = Int32 Function(IntPtr hwnd);
typedef _HwndBoolDart = int Function(int hwnd);

/// 复制即查词（电脑端）：在任何程序里复制一个英文词或短语，自动查词。
/// 用 Windows 的剪贴板序号判断有没有新复制的内容，只在变化时才读剪贴板，不和别的程序抢剪贴板。
class ClipWatcher {
  ClipWatcher({Future<String?> Function()? read, this._sequence, this.interval = const Duration(milliseconds: 600)})
      : _read = read ?? _readClipboard;

  final Future<String?> Function() _read;
  final Duration interval;
  int Function()? _sequence;
  Timer? _timer;
  int? _lastSeq;
  String? _lastText;
  String? _ignore;
  bool _busy = false;
  void Function(String word)? onWord;

  static bool get supported => !kIsWeb && Platform.isWindows;

  static Future<String?> _readClipboard() async => (await Clipboard.getData(Clipboard.kTextPlain))?.text;

  static int Function()? _windowsSequence() {
    if (!Platform.isWindows) return null;
    try {
      return DynamicLibrary.open('user32.dll').lookupFunction<_U32Native, _U32Dart>('GetClipboardSequenceNumber');
    } catch (_) {
      return null;
    }
  }

  bool get running => _timer != null;

  void start(void Function(String word) handler) {
    onWord = handler;
    _sequence ??= _windowsSequence();
    _timer ??= Timer.periodic(interval, (_) => poll());
  }

  void stop() {
    _timer?.cancel();
    _timer = null;
    _lastSeq = null;
    _lastText = null;
  }

  /// 应用自己往剪贴板里放的内容不查。
  void ignore(String text) => _ignore = text;

  Future<void> poll() async {
    if (_busy) return;
    _busy = true;
    try {
      final seq = _sequence;
      if (seq != null) {
        final s = seq();
        final first = _lastSeq == null;
        if (s == _lastSeq) return;
        _lastSeq = s;
        if (first) return; // 启动时剪贴板里原有的内容不查
      }
      final t = await _read();
      if (t == null) return;
      if (seq == null) {
        final first = _lastText == null;
        if (t == _lastText) return;
        _lastText = t;
        if (first) return;
      }
      if (_ignore != null && t == _ignore) {
        _ignore = null;
        return;
      }
      final w = lookupCandidate(t);
      if (w != null) onWord?.call(w);
    } catch (_) {
      // 剪贴板被别的程序占着时读取会失败，下次再说
    } finally {
      _busy = false;
    }
  }
}

/// 剪贴板里的文字值不值得查：1 到 4 个英文词（可带连字符、撇号），去掉两端的引号、括号和标点；
/// 从 PDF 复制时跨行断开的连字符会接上。不是要查的词返回 null。
String? lookupCandidate(String text) {
  var t = text.replaceAll(RegExp(r'(?<=[A-Za-z])-\s*[\r\n]+\s*(?=[a-z])'), '').replaceAll(RegExp(r'\s+'), ' ').trim();
  t = t.replaceAll(RegExp(r'''^["'“”‘’(\[{<«]+|["'“”‘’)\]}>».,;:!?]+$'''), '').trim();
  if (t.isEmpty || t.length > 48) return null;
  if (!RegExp(r"^[A-Za-z][A-Za-z'’-]*( [A-Za-z][A-Za-z'’-]*){0,3}$").hasMatch(t)) return null;
  if (t.replaceAll(RegExp('[^A-Za-z]'), '').length < 2) return null;
  return t.replaceAll('’', "'");
}

/// 当前在最前面的窗口是不是本程序的（Windows）。拿不到时返回 null。
bool? appInForeground() {
  if (!Platform.isWindows) return null;
  try {
    final user32 = DynamicLibrary.open('user32.dll');
    final fg = user32.lookupFunction<_HwndNative, _HwndDart>('GetForegroundWindow');
    final owner = user32.lookupFunction<_PidNative, _PidDart>('GetWindowThreadProcessId');
    final hwnd = fg();
    if (hwnd == 0) return false;
    final p = calloc<Uint32>();
    try {
      owner(hwnd, p);
      return p.value == pid;
    } finally {
      calloc.free(p);
    }
  } catch (_) {
    return null;
  }
}

/// 把本程序的窗口提到最前面（点查词通知时用；Windows 不允许时任务栏图标会闪烁）。
void bringAppToFront() {
  if (!Platform.isWindows) return;
  try {
    final user32 = DynamicLibrary.open('user32.dll');
    final find = user32.lookupFunction<_FindNative, _FindDart>('FindWindowExW');
    final owner = user32.lookupFunction<_PidNative, _PidDart>('GetWindowThreadProcessId');
    final show = user32.lookupFunction<_HwndIntNative, _HwndIntDart>('ShowWindow');
    final iconic = user32.lookupFunction<_HwndBoolNative, _HwndBoolDart>('IsIconic');
    final front = user32.lookupFunction<_HwndBoolNative, _HwndBoolDart>('SetForegroundWindow');
    final cls = 'FLUTTER_RUNNER_WIN32_WINDOW'.toNativeUtf16();
    final p = calloc<Uint32>();
    try {
      var hwnd = 0;
      while (true) {
        hwnd = find(0, hwnd, cls, nullptr);
        if (hwnd == 0) return;
        owner(hwnd, p);
        if (p.value == pid) break;
      }
      if (iconic(hwnd) != 0) show(hwnd, 9); // SW_RESTORE
      front(hwnd);
    } finally {
      calloc.free(p);
      calloc.free(cls);
    }
  } catch (_) {}
}
