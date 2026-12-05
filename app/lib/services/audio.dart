import 'dart:async';
import 'dart:io';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:path_provider/path_provider.dart';
import 'package:record/record.dart';

import 'wav.dart';

/// 录音：统一录成 16 kHz 单声道 WAV。
class VoiceRecorder extends ChangeNotifier {
  AudioRecorder? _recorder;

  AudioRecorder get _rec => _recorder ??= AudioRecorder();      // 用到时才创建，测试里不会碰到插件
  String? _path;
  bool recording = false;
  DateTime? startedAt;

  Future<bool> ensurePermission() => _rec.hasPermission();

  Future<void> start() async {
    if (recording) return;
    if (!await _rec.hasPermission()) {
      throw Exception('没有麦克风权限：请在系统设置里允许 HydroSpeak 使用麦克风');
    }
    final dir = await getTemporaryDirectory();
    _path = '${dir.path}/rec_${DateTime.now().millisecondsSinceEpoch}.wav';
    await _rec.start(
      const RecordConfig(
          encoder: AudioEncoder.wav, sampleRate: 16000, numChannels: 1, autoGain: true, noiseSuppress: true),
      path: _path!,
    );
    recording = true;
    startedAt = DateTime.now();
    notifyListeners();
  }

  /// 停止并返回 16 kHz 单声道 PCM；没录到东西返回 null。
  Future<Pcm?> stop() async {
    if (!recording) return null;
    final p = await _rec.stop();
    recording = false;
    notifyListeners();
    final path = p ?? _path;
    if (path == null) return null;
    final f = File(path);
    if (!f.existsSync()) return null;
    try {
      return normalizeWav(await f.readAsBytes());
    } finally {
      try {
        f.deleteSync();
      } catch (_) {}
    }
  }

  Future<void> cancel() async {
    if (recording) await _rec.cancel();
    recording = false;
    notifyListeners();
  }

  Duration get elapsed => startedAt == null ? Duration.zero : DateTime.now().difference(startedAt!);

  /// 录音时的音量（dBFS，-160～0），每 [interval] 一次。免手动对话靠它判断说完没有。
  Stream<double> levels({Duration interval = const Duration(milliseconds: 100)}) =>
      _rec.onAmplitudeChanged(interval).map((a) => a.current);

  @override
  void dispose() {
    _recorder?.dispose();
    super.dispose();
  }
}

/// 播放：云端合成的音频文件，或者系统自带的朗读引擎（离线兜底）。
class VoicePlayer extends ChangeNotifier {
  AudioPlayer? _audio;
  FlutterTts? _flutterTts;

  AudioPlayer get _player => _audio ??= AudioPlayer();

  FlutterTts get _tts => _flutterTts ??= FlutterTts();
  bool _ttsReady = false;
  bool playing = false;
  String? current;

  Future<void> playFile(File file, {double rate = 1.0, String? tag}) async {
    await stop();
    current = tag;
    playing = true;
    notifyListeners();
    final done = _done = Completer<void>();
    late final StreamSubscription<void> sub;
    sub = _player.onPlayerComplete.listen((_) {
      if (!done.isCompleted) done.complete();
    });
    try {
      await _player.play(DeviceFileSource(file.path));
      if ((rate - 1.0).abs() > 0.01) await _player.setPlaybackRate(rate);
      await done.future.timeout(const Duration(minutes: 5), onTimeout: () {});
    } finally {
      await sub.cancel();
      playing = false;
      current = null;
      notifyListeners();
    }
  }

  Future<void> speakSystem(String text, {double rate = 1.0, String? tag, String lang = 'en'}) async {
    await stop();
    if (!_ttsReady) {
      await _tts.awaitSpeakCompletion(true);
      _ttsReady = true;
    }
    final want = lang == 'zh' ? 'zh-CN' : 'en-US';
    if (_ttsLang != want) {
      await _tts.setLanguage(want);
      _ttsLang = want;
    }
    await _tts.setSpeechRate((0.5 * rate).clamp(0.1, 1.0));
    current = tag;
    playing = true;
    notifyListeners();
    try {
      await _tts.speak(text);
    } finally {
      playing = false;
      current = null;
      notifyListeners();
    }
  }

  String _ttsLang = '';

  /// 正在播放的那段音频播完（或被停止）时完成。
  Completer<void>? _done;

  Future<void> stop() async {
    final d = _done;
    if (d != null && !d.isCompleted) d.complete();
    if (!playing) return;
    await _audio?.stop();
    if (_ttsReady) await _tts.stop();
    playing = false;
    current = null;
    notifyListeners();
  }

  @override
  void dispose() {
    _audio?.dispose();
    super.dispose();
  }
}
