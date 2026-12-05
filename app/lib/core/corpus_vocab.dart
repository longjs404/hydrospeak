import 'dart:convert';

import 'db.dart';
import 'util.dart';

/// 高频词汇表的分类（生活词汇是应用自带的场景对话，不来自论文）。
const vocabKinds = {'academic': '学术通用词', 'term': '专业术语', 'phrase': '搭配和复合词', 'life': '生活词汇'};

/// 难度档（按词频排名）。
const vocabLevels = {'basic': '常见', 'mid': '中级', 'adv': '高级'};

/// 排序方式。
const vocabSorts = {'df': '用到的论文最多', 'freq': '出现次数最多', 'rare': '难词在前', 'alpha': '字母顺序'};

/// 词表里的一个词（或搭配），统计自你的 EndNote 库。
class VocabItem {
  VocabItem({
    required this.w,
    required this.kind,
    this.freq = 0,
    this.df = 0,
    this.rank = 0,
    this.ipa = '',
    this.zh = '',
    this.tags = 0,
  });

  factory VocabItem.fromJson(Map<String, dynamic> j) => VocabItem(
        w: asStr(j['w']),
        kind: asStr(j['kind'], 'academic'),
        freq: asInt(j['freq']),
        df: asInt(j['df']),
        rank: asInt(j['rank']),
        ipa: asStr(j['ipa']),
        zh: asStr(j['zh']),
        tags: asInt(j['tags']),
      );

  final String w;
  final String kind;

  /// 全库出现次数、用到它的论文篇数
  final int freq;
  final int df;

  /// 普通英语里的词频排名（0 表示词典里没有）
  final int rank;
  final String ipa;
  final String zh;
  final int tags;

  Map<String, dynamic> toJson() =>
      {'w': w, 'kind': kind, 'freq': freq, 'df': df, 'rank': rank, 'ipa': ipa, 'zh': zh, 'tags': tags};

  /// 列表里显示的简短释义：词典释义去掉换行，最多两个词性。
  String get shortZh {
    final s = zh.replaceAll(r'\n', '；').replaceAll('\n', '；').replaceAll(RegExp(r'\s+'), ' ').trim();
    final parts = s.split('；').where((p) => p.trim().isNotEmpty).take(2).join('；');
    return parts.length > 60 ? '${parts.substring(0, 60)}…' : parts;
  }

  String get level => rank == 0 || rank > 12000 ? 'adv' : (rank <= 5000 ? 'basic' : 'mid');
}

/// 本机缓存：词表和看过的词的原句，离线也能看。
class CorpusCache {
  CorpusCache(this.db);

  final AppDatabase db;

  static const _vocabKey = 'corpus_vocab';
  static const _atKey = 'corpus_vocab_at';

  List<VocabItem> vocab() {
    final raw = db.meta(_vocabKey);
    if (raw == null) return [];
    try {
      return [for (final e in asList(jsonDecode(raw))) VocabItem.fromJson(asMap(e))];
    } on FormatException {
      return [];
    }
  }

  /// Hub 上词表最后更新的时间（秒）；和 Hub 一样就不用重新下载。
  int get updatedAt => int.tryParse(db.meta(_atKey) ?? '') ?? 0;

  void saveVocab(List<VocabItem> items, int at) {
    db.setMeta(_vocabKey, jsonEncode([for (final i in items) i.toJson()]));
    db.setMeta(_atKey, '$at');
  }

  Map<String, dynamic>? sentences(String q) {
    final raw = db.meta('corpus_s:${q.trim().toLowerCase()}');
    return raw == null ? null : asMap(jsonDecode(raw));
  }

  void saveSentences(String q, Map<String, dynamic> page) => db.setMeta('corpus_s:${q.trim().toLowerCase()}', jsonEncode(page));
}

/// 在应用里筛选、排序（几千条很快）。[hide] 里的词（已认识）不显示。
List<VocabItem> filterVocab(
  List<VocabItem> all, {
  String kind = '',
  String sort = 'df',
  String level = '',
  String q = '',
  Set<String> hide = const {},
}) {
  final ql = q.trim().toLowerCase();
  final out = all.where((x) {
    if (kind.isNotEmpty && x.kind != kind) return false;
    if (level.isNotEmpty && x.kind != 'phrase' && x.level != level) return false;
    if (hide.contains(x.w)) return false;
    if (ql.isNotEmpty && !x.w.contains(ql) && !x.zh.contains(ql)) return false;
    return true;
  }).toList();
  if (ql.isNotEmpty) {
    int score(VocabItem x) => x.w == ql ? 0 : (x.w.startsWith(ql) ? 1 : (x.w.contains(ql) ? 2 : 3));
    out.sort((a, b) => score(a) != score(b) ? score(a).compareTo(score(b)) : b.df.compareTo(a.df));
    return out;
  }
  int byDf(VocabItem a, VocabItem b) => b.df != a.df ? b.df.compareTo(a.df) : b.freq.compareTo(a.freq);
  switch (sort) {
    case 'freq':
      out.sort((a, b) => b.freq != a.freq ? b.freq.compareTo(a.freq) : b.df.compareTo(a.df));
    case 'alpha':
      out.sort((a, b) => a.w.compareTo(b.w));
    case 'rare':
      int r(VocabItem x) => x.rank == 0 ? 1 << 30 : x.rank;
      out.sort((a, b) => r(b) != r(a) ? r(b).compareTo(r(a)) : byDf(a, b));
    default:
      out.sort(byDf);
  }
  return out;
}

/// 原句里命中的位置 [[start, end], ...] → 分段（普通文字、命中的词交替）。
List<(String, bool)> splitBySpans(String text, List spans) {
  final out = <(String, bool)>[];
  var i = 0;
  for (final s in spans) {
    final p = asList(s);
    if (p.length != 2) continue;
    final a = asInt(p[0]).clamp(0, text.length), b = asInt(p[1]).clamp(0, text.length);
    if (a < i || b <= a) continue;
    if (a > i) out.add((text.substring(i, a), false));
    out.add((text.substring(a, b), true));
    i = b;
  }
  if (i < text.length) out.add((text.substring(i), false));
  return out;
}
