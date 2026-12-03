import 'dart:typed_data';

/// WAV（PCM）工具：解析、统一成 16 kHz 单声道 16 位、按时长切段。各家语音接口都要这种格式。
class Pcm {
  Pcm(this.samples, this.sampleRate);

  /// 16 位有符号样本
  final Int16List samples;
  final int sampleRate;

  double get seconds => samples.length / sampleRate;

  Uint8List get bytes => samples.buffer.asUint8List(samples.offsetInBytes, samples.lengthInBytes);
}

class WavFormatException implements Exception {
  WavFormatException(this.message);

  final String message;

  @override
  String toString() => message;
}

Pcm parseWav(Uint8List data) {
  if (data.length < 12 || String.fromCharCodes(data.sublist(0, 4)) != 'RIFF' ||
      String.fromCharCodes(data.sublist(8, 12)) != 'WAVE') {
    throw WavFormatException('不是 WAV 文件');
  }
  final bd = ByteData.sublistView(data);
  var pos = 12;
  int? channels, rate, bits, format;
  Uint8List? pcm;
  while (pos + 8 <= data.length) {
    final id = String.fromCharCodes(data.sublist(pos, pos + 4));
    var size = bd.getUint32(pos + 4, Endian.little);
    final body = pos + 8;
    if (id == 'fmt ') {
      format = bd.getUint16(body, Endian.little);
      channels = bd.getUint16(body + 2, Endian.little);
      rate = bd.getUint32(body + 4, Endian.little);
      bits = bd.getUint16(body + 14, Endian.little);
    } else if (id == 'data') {
      if (size == 0 || body + size > data.length) size = data.length - body;  // 录音中断时头里的长度可能不对
      pcm = data.sublist(body, body + size);
    }
    pos = body + size + (size.isOdd ? 1 : 0);
  }
  if (channels == null || rate == null || bits == null || pcm == null) throw WavFormatException('WAV 文件不完整');
  if (format != 1 && format != 3 && format != 0xFFFE) throw WavFormatException('不支持的 WAV 编码：$format');
  final frame = channels * (bits ~/ 8);
  final n = pcm.length ~/ frame;
  final pd = ByteData.sublistView(pcm);
  final mono = Float64List(n);
  for (var i = 0; i < n; i++) {
    var acc = 0.0;
    for (var c = 0; c < channels; c++) {
      final o = i * frame + c * (bits ~/ 8);
      acc += switch (bits) {
        16 => pd.getInt16(o, Endian.little) / 32768.0,
        32 when format == 3 => pd.getFloat32(o, Endian.little),
        32 => pd.getInt32(o, Endian.little) / 2147483648.0,
        24 => ((pd.getUint8(o) | pd.getUint8(o + 1) << 8 | pd.getInt8(o + 2) << 16)) / 8388608.0,
        8 => (pd.getUint8(o) - 128) / 128.0,
        _ => throw WavFormatException('不支持 $bits 位 WAV'),
      };
    }
    mono[i] = acc / channels;
  }
  return Pcm(_toInt16(mono), rate);
}

Int16List _toInt16(Float64List x) {
  final out = Int16List(x.length);
  for (var i = 0; i < x.length; i++) {
    out[i] = (x[i].clamp(-1.0, 1.0) * 32767).round();
  }
  return out;
}

/// 线性插值重采样到目标采样率。
Pcm resample(Pcm p, int target) {
  if (p.sampleRate == target || p.samples.isEmpty) return p;
  final ratio = p.sampleRate / target;
  final n = (p.samples.length / ratio).floor();
  final out = Int16List(n);
  for (var i = 0; i < n; i++) {
    final x = i * ratio;
    final a = x.floor();
    final b = a + 1 < p.samples.length ? a + 1 : a;
    final t = x - a;
    out[i] = (p.samples[a] * (1 - t) + p.samples[b] * t).round();
  }
  return Pcm(out, target);
}

/// 任意 WAV → 16 kHz 单声道 16 位 PCM。
Pcm normalizeWav(Uint8List wav) => resample(parseWav(wav), 16000);

Uint8List buildWav(Pcm p) {
  final pcm = p.bytes;
  final out = BytesBuilder();
  final h = ByteData(44);
  void tag(int at, String s) {
    for (var i = 0; i < 4; i++) {
      h.setUint8(at + i, s.codeUnitAt(i));
    }
  }

  tag(0, 'RIFF');
  h.setUint32(4, 36 + pcm.length, Endian.little);
  tag(8, 'WAVE');
  tag(12, 'fmt ');
  h.setUint32(16, 16, Endian.little);
  h.setUint16(20, 1, Endian.little);
  h.setUint16(22, 1, Endian.little);
  h.setUint32(24, p.sampleRate, Endian.little);
  h.setUint32(28, p.sampleRate * 2, Endian.little);
  h.setUint16(32, 2, Endian.little);
  h.setUint16(34, 16, Endian.little);
  tag(36, 'data');
  h.setUint32(40, pcm.length, Endian.little);
  out.add(h.buffer.asUint8List());
  out.add(pcm);
  return out.toBytes();
}

/// 按最长 [maxSeconds] 切段，尽量在静音处切开，避免把单词切成两半。
List<Pcm> splitPcm(Pcm p, double maxSeconds) {
  final maxLen = (maxSeconds * p.sampleRate).floor();
  if (p.samples.length <= maxLen) return [p];
  final win = p.sampleRate ~/ 50;                         // 20 ms 一窗
  final out = <Pcm>[];
  var start = 0;
  while (p.samples.length - start > maxLen) {
    final searchFrom = start + (maxLen * 0.7).floor();
    var best = start + maxLen;
    var bestEnergy = double.infinity;
    for (var s = searchFrom; s + win <= start + maxLen; s += win) {
      var e = 0.0;
      for (var i = s; i < s + win; i++) {
        e += p.samples[i].abs();
      }
      if (e < bestEnergy) {
        bestEnergy = e;
        best = s + win ~/ 2;
      }
    }
    out.add(Pcm(Int16List.fromList(p.samples.sublist(start, best)), p.sampleRate));
    start = best;
  }
  out.add(Pcm(Int16List.fromList(p.samples.sublist(start)), p.sampleRate));
  return out;
}

/// 有效说话时长（秒）：能量高于噪声底的部分，用来判断“到底说话了没有”。
double voicedSeconds(Pcm p) {
  final win = p.sampleRate ~/ 50;
  if (p.samples.length < win) return 0;
  var voiced = 0;
  for (var s = 0; s + win <= p.samples.length; s += win) {
    var e = 0.0;
    for (var i = s; i < s + win; i++) {
      e += p.samples[i].abs();
    }
    if (e / win > 500) voiced++;
  }
  return voiced * win / p.sampleRate;
}
