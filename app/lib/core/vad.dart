/// 免手动对话：根据录音音量判断“开口了没有”“说完了没有”。
enum VadEvent {
  /// 说完了（开口后停顿够久）
  end,

  /// 一直没开口
  timeout,

  /// 说得太久，强制结束
  tooLong,
}

/// 每隔 [tick] 喂一次当前音量（dBFS，-160～0）。
/// 开口前跟踪环境噪声：取较小的值，再慢慢回升，适应环境变化；高出噪声 12 dB 算有声音。
/// 门限限制在 -48～-22 dBFS 之间，噪声估计不准时也不会太灵或太钝。
class SpeechEndDetector {
  SpeechEndDetector({
    this.silence = const Duration(milliseconds: 1600),
    this.maxWait = const Duration(seconds: 10),
    this.maxSpeech = const Duration(seconds: 90),
    this.tick = const Duration(milliseconds: 100),
  });

  final Duration silence;
  final Duration maxWait;
  final Duration maxSpeech;
  final Duration tick;

  double? floor;
  bool started = false;
  int _loudMs = 0;
  int _speechMs = 0;
  int _silenceMs = 0;
  int _elapsedMs = 0;

  double get threshold => ((floor ?? -60) + 12).clamp(-48.0, -22.0);

  /// 开口以后说了多久（毫秒，不含停顿）。
  int get speechMs => _speechMs;

  VadEvent? feed(double db) {
    final t = tick.inMilliseconds;
    _elapsedMs += t;
    final v = db.isFinite ? db.clamp(-160.0, 0.0) : -160.0;
    if (!started) {
      // -100 dB 以下是还没有数据（录音刚开始时会报 -160），不参与噪声估计
      if (v > -100) floor = floor == null || v < floor! ? v : floor! + 0.5;
      final loud = v > threshold;
      _loudMs = loud ? _loudMs + t : 0;
      if (_loudMs >= 200) {
        started = true;
        _speechMs = _loudMs;
        _silenceMs = 0;
        _elapsedMs = _loudMs;
        return null;
      }
      return _elapsedMs >= maxWait.inMilliseconds ? VadEvent.timeout : null;
    }
    if (v > threshold) {
      _speechMs += t;
      _silenceMs = 0;
    } else {
      _silenceMs += t;
    }
    if (_elapsedMs >= maxSpeech.inMilliseconds) return VadEvent.tooLong;
    if (_silenceMs >= silence.inMilliseconds && _speechMs >= 300) return VadEvent.end;
    return null;
  }
}
