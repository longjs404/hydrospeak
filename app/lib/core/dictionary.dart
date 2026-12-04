import 'dart:convert';
import 'dart:io';
import 'dart:isolate';

import 'package:flutter/foundation.dart';

/// 词典里的一条。
class DictEntry {
  const DictEntry({
    required this.word,
    required this.ipa,
    required this.zh,
    required this.rank,
    required this.tags,
    required this.lemma,
  });

  final String word;

  /// 美式音标（CMUdict 转写；少数词来自 ECDICT）。
  final String ipa;
  final String zh;

  /// COCA 词频排名，越大越少见（99999 表示没有词频数据）。
  final int rank;

  /// 考试标签位：中考 1、高考 2、四级 4、六级 8、考研 16、托福 32、雅思 64、GRE 128。
  final int tags;

  /// 原形（basins → basin）。
  final String lemma;

  static const tagNames = {1: '中考', 2: '高考', 4: '四级', 8: '六级', 16: '考研', 32: '托福', 64: '雅思', 128: 'GRE'};

  String get tagText => [for (final e in tagNames.entries) if (tags & e.key != 0) e.value].join(' ');
}

final _inflectionNote = RegExp(r'的(?:名词)?(?:复数|过去式|过去分词|现在分词|第三人称单数|比较级|最高级)');
const _ligatures = {'ﬁ': 'fi', 'ﬂ': 'fl', 'ﬀ': 'ff', 'ﬃ': 'ffi', 'ﬄ': 'ffl', '’': "'"};

/// 离线英汉词典（约 5.6 万词条，ECDICT 释义 + CMUdict 美式音标），与 Hub 用的是同一份数据。
/// 词条按字母排好序，查词用二分查找，不需要把整本词典拆成对象。
class OfflineDictionary {
  OfflineDictionary._(this._entries, this._forms);

  final List<String> _entries;
  final List<String> _forms;

  int get length => _entries.length;

  /// gzip 压缩的词典文件 → 词典（在后台 isolate 里解压、切行）。
  static Future<OfflineDictionary> fromGzip(List<int> bytes) async {
    final parts = await Isolate.run(() => _split(bytes));
    return OfflineDictionary._(parts.$1, parts.$2);
  }

  /// 同步版本（测试用）。
  @visibleForTesting
  static OfflineDictionary fromGzipSync(List<int> bytes) {
    final parts = _split(bytes);
    return OfflineDictionary._(parts.$1, parts.$2);
  }

  static (List<String>, List<String>) _split(List<int> bytes) {
    final text = utf8.decode(GZipCodec().decode(bytes));
    final lines = const LineSplitter().convert(text);
    final cut = lines.indexOf('#forms');
    return (
      cut < 0 ? lines : lines.sublist(0, cut),
      cut < 0 ? <String>[] : lines.sublist(cut + 1).where((l) => l.isNotEmpty).toList(),
    );
  }

  static String? _find(List<String> lines, String key) {
    var lo = 0, hi = lines.length - 1;
    while (lo <= hi) {
      final mid = (lo + hi) >> 1;
      final line = lines[mid];
      final tab = line.indexOf('\t');
      final k = tab < 0 ? line : line.substring(0, tab);
      final c = k.compareTo(key);
      if (c == 0) return line;
      if (c < 0) {
        lo = mid + 1;
      } else {
        hi = mid - 1;
      }
    }
    return null;
  }

  List<String>? _entry(String w) => _find(_entries, w)?.split('\t');

  String? _lemmaOf(String w) => _find(_forms, w)?.split('\t')[1];

  static String clean(String word) {
    var w = word.trim();
    _ligatures.forEach((a, b) => w = w.replaceAll(a, b));
    return w.toLowerCase().replaceAll(RegExp(r"^[^a-z]+|[^a-z]+$"), '');
  }

  String? _guess(String w) {
    final c = <String>[
      if (w.endsWith('ies')) '${w.substring(0, w.length - 3)}y',
      if (w.endsWith('es')) ...[w.substring(0, w.length - 2), w.substring(0, w.length - 1)],
      if (w.endsWith('s')) w.substring(0, w.length - 1),
      if (w.endsWith('ed')) ...[w.substring(0, w.length - 2), w.substring(0, w.length - 1), if (w.length > 4) w.substring(0, w.length - 3)],
      if (w.endsWith('ing') && w.length > 5) ...[w.substring(0, w.length - 3), '${w.substring(0, w.length - 3)}e', w.substring(0, w.length - 4)],
    ];
    for (final x in c) {
      if (x.length >= 3 && _entry(x) != null) return x;
    }
    return null;
  }

  /// 查词：变形词给出原形的释义和词频；查不到返回 null。与 Hub 的 vocab.Dictionary.lookup 一致。
  DictEntry? lookup(String word) {
    final w = clean(word);
    if (w.isEmpty) return null;
    final e = _entry(w);
    var lemma = _lemmaOf(w);
    final le = lemma == null ? null : _entry(lemma);
    if (e != null && (lemma == null || le == null || !_inflectionNote.hasMatch(e[2]))) {
      final r = int.tryParse(e[3]) ?? 0;
      final lr = le == null ? 0 : int.tryParse(le[3]) ?? 0;
      return DictEntry(
        word: w,
        ipa: e[1],
        zh: e[2],
        rank: r > 0 && lr > 0 && lr < r ? lr : r,
        tags: (int.tryParse(e[4]) ?? 0) | (le == null ? 0 : int.tryParse(le[4]) ?? 0),
        lemma: le != null ? lemma! : w,
      );
    }
    if (le == null) lemma = _guess(w);
    if (lemma == null) return null;
    final l = _entry(lemma)!;
    return DictEntry(
        word: w,
        ipa: e?[1] ?? l[1],
        zh: l[2],
        rank: int.tryParse(l[3]) ?? 0,
        tags: int.tryParse(l[4]) ?? 0,
        lemma: lemma);
  }
}
