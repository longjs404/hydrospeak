import 'dart:convert';

import 'package:crypto/crypto.dart';

/// 可替换的时钟：测试里用固定时间。
class Clock {
  const Clock();

  DateTime now() => DateTime.now();

  int nowMs() => now().millisecondsSinceEpoch;
}

class ManualClock extends Clock {
  ManualClock(this.current);

  DateTime current;

  @override
  DateTime now() => current;

  void advance(Duration d) => current = current.add(d);
}

/// 本地日期键，例如 2026-12-04。连续天数按设备当地日期计算。
String dayKey(DateTime local) {
  String two(int v) => v.toString().padLeft(2, '0');
  return '${local.year}-${two(local.month)}-${two(local.day)}';
}

DateTime parseDayKey(String key) {
  final p = key.split('-').map(int.parse).toList();
  return DateTime(p[0], p[1], p[2]);
}

String shortHash(String s) => sha1.convert(utf8.encode(s)).toString().substring(0, 16);

Map<String, dynamic> asMap(Object? v) =>
    v is Map ? v.map((k, val) => MapEntry(k.toString(), val)) : <String, dynamic>{};

List<dynamic> asList(Object? v) => v is List ? v : const [];

String asStr(Object? v, [String fallback = '']) => v == null ? fallback : v.toString();

int asInt(Object? v, [int fallback = 0]) {
  if (v is int) return v;
  if (v is num) return v.toInt();
  return int.tryParse(asStr(v)) ?? fallback;
}

double? asDouble(Object? v) {
  if (v is num) return v.toDouble();
  return double.tryParse(asStr(v));
}

/// 从大模型回复里取出 JSON（容忍 ```json 代码块和前后多余文字）。
Object? extractJson(String text) {
  var t = text.trim();
  final fence = RegExp(r'```(?:json)?\s*([\s\S]*?)```').firstMatch(t);
  if (fence != null) t = fence.group(1)!.trim();
  try {
    return jsonDecode(t);
  } catch (_) {}
  for (final pair in const [
    ['{', '}'],
    ['[', ']'],
  ]) {
    final a = t.indexOf(pair[0]);
    final b = t.lastIndexOf(pair[1]);
    if (a >= 0 && b > a) {
      try {
        return jsonDecode(t.substring(a, b + 1));
      } catch (_) {}
    }
  }
  return null;
}

/// 英文句子切分（保护 et al.、Fig.、小数等），与 Hub 端的规则一致。
List<String> splitSentences(String text) {
  const abbrev = [
    'et al.', 'e.g.', 'i.e.', 'Fig.', 'Figs.', 'Eq.', 'Eqs.', 'vs.', 'cf.', 'approx.', 'ca.', 'No.', 'Sect.',
    'Ref.', 'Refs.', 'Tab.', 'resp.', 'Dr.', 'Prof.', 'U.S.', 'Jan.', 'Feb.', 'Mar.', 'Apr.', 'Jun.', 'Jul.',
    'Aug.', 'Sep.', 'Sept.', 'Oct.', 'Nov.', 'Dec.',
  ];
  const dot = '․';
  var s = text;
  for (final a in abbrev) {
    s = s.replaceAll(a, a.replaceAll('.', dot));
  }
  s = s.replaceAllMapped(RegExp(r'(\d)\.(\d)'), (m) => '${m[1]}$dot${m[2]}');
  final parts = s.split(RegExp(r'''(?<=[.!?])\s+(?=[A-Z(\["'])'''));
  return [
    for (final p in parts)
      if (p.trim().isNotEmpty) p.replaceAll(dot, '.').trim(),
  ];
}

/// 统计英文单词数（用于语速等）。
int wordCount(String text) => RegExp(r"[A-Za-z0-9][A-Za-z0-9'\-]*").allMatches(text).length;

/// 两段英文的词级相似度（0~1），用于没有发音评测服务时粗略判断“说对了多少”。
double wordOverlap(String target, String said) {
  List<String> words(String s) =>
      RegExp(r"[a-z0-9']+").allMatches(s.toLowerCase()).map((m) => m[0]!).toList();
  final t = words(target);
  final s = words(said);
  if (t.isEmpty) return 0;
  // 最长公共子序列，保留词序
  final dp = List.generate(t.length + 1, (_) => List.filled(s.length + 1, 0));
  for (var i = 1; i <= t.length; i++) {
    for (var j = 1; j <= s.length; j++) {
      dp[i][j] = t[i - 1] == s[j - 1] ? dp[i - 1][j - 1] + 1 : (dp[i - 1][j] > dp[i][j - 1] ? dp[i - 1][j] : dp[i][j - 1]);
    }
  }
  return dp[t.length][s.length] / t.length;
}

/// 导出文件名：只保留字母（含中文）、数字、空格和 . _ -，过长截断。
String safeFileName(String s, {int max = 80}) {
  var t = s.replaceAll(RegExp(r'[^\p{L}\p{N} ._-]', unicode: true), ' ').replaceAll(RegExp(r'\s+'), ' ').trim();
  if (t.length > max) t = t.substring(0, max).trim();
  return t.isEmpty ? 'file' : t;
}
