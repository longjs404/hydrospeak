import 'dart:convert';
import 'dart:math';

import 'db.dart';
import 'docs.dart';
import 'util.dart';

/// 练习类别：进度面板按这几类堆叠显示。
const practiceGroups = <String, String>{
  'review': '复习',
  'read': '阅读',
  'talk': '对话',
  'speak': '表达',
  'pron': '发音',
  'listen': '听力',
  'write': '写作',
};

String practiceGroupOf(String kind) => switch (kind) {
      'review' || 'notebook' || 'vocab' => 'review',
      'read' || 'retell' || 'timed_read' => 'read',
      'interview' || 'roleplay' => 'talk',
      'diary' || 'answers' || 'rehearsal' || 'mistakes' || 'patterns' || 'capsule' || 'impromptu' => 'speak',
      'writing' || 'summary' || 'paraphrase' => 'write',
      'listen' || 'podcast' || 'playlist' || 'numbers' || 'dictation' => 'listen',
      _ => 'pron',
    };

/// 一周的汇总。
class WeekSummary {
  WeekSummary({
    required this.start,
    required this.minutes,
    required this.activeDays,
    required this.byGroup,
    required this.reviews,
    required this.newCards,
    required this.pronAvg,
    required this.pronCount,
    required this.wpmAvg,
    required this.speakingMinutes,
  });

  final DateTime start;
  final int minutes;
  final int activeDays;
  final Map<String, int> byGroup;
  final int reviews;
  final int newCards;
  final double? pronAvg;
  final int pronCount;
  final double? wpmAvg;
  final int speakingMinutes;
}

/// 进度面板和每周报告用到的统计（只读本地数据库）。
class Stats {
  Stats(this.db, this.docs, {this.clock = const Clock()});

  final AppDatabase db;
  final Docs docs;
  final Clock clock;

  DateTime get today {
    final n = clock.now();
    return DateTime(n.year, n.month, n.day);
  }

  List<String> days(int n, {DateTime? end}) {
    final e = end ?? today;
    return [for (var i = n - 1; i >= 0; i--) dayKey(e.subtract(Duration(days: i)))];
  }

  /// 每天各类练习的分钟数：{日期: {类别: 分钟}}。
  Map<String, Map<String, double>> minutesByDay(int n) {
    final ds = days(n);
    final out = {for (final d in ds) d: <String, double>{}};
    for (final r in db.select('SELECT day, kind, sum(seconds) AS s FROM practice WHERE day >= ? GROUP BY day, kind', [ds.first])) {
      final m = out[r['day'] as String];
      if (m == null) continue;
      final g = practiceGroupOf(r['kind'] as String);
      m[g] = (m[g] ?? 0) + (r['s'] as int) / 60;
    }
    return out;
  }

  /// 打卡日历：{日期: 分钟}。
  Map<String, double> calendar(int weeks) {
    final ds = days(weeks * 7);
    final out = {for (final d in ds) d: 0.0};
    for (final r in db.select('SELECT day, sum(seconds) AS s FROM practice WHERE day >= ? GROUP BY day', [ds.first])) {
      if (out.containsKey(r['day'])) out[r['day'] as String] = (r['s'] as int) / 60;
    }
    return out;
  }

  /// 卡片：总数、各类数量、已学过的、未来 7 天到期数。
  Map<String, dynamic> cards() {
    final byKind = {
      for (final r in db.select('SELECT kind, count(*) AS n FROM cards WHERE deleted = 0 GROUP BY kind')) r['kind'] as String: r['n'] as int,
    };
    final learned = db.select('SELECT count(*) AS n FROM card_state s JOIN cards c ON c.id = s.card_id '
        'WHERE c.deleted = 0 AND s.reps > 0').first['n'] as int;
    final now = clock.nowMs();
    final due = <int>[];
    for (var i = 0; i < 7; i++) {
      final until = now + (i + 1) * 86400000;
      final from = i == 0 ? 0 : now + i * 86400000;
      due.add(db.select('SELECT count(*) AS n FROM card_state s JOIN cards c ON c.id = s.card_id '
          'WHERE c.deleted = 0 AND s.reps > 0 AND s.due > ? AND s.due <= ?', [from, until]).first['n'] as int);
    }
    return {'total': byKind.values.fold<int>(0, (a, b) => a + b), 'byKind': byKind, 'learned': learned, 'due7': due};
  }

  /// 词汇（词汇卡 + 术语卡）随时间的累计数量。
  Map<String, int> vocabGrowth(int n) {
    final ds = days(n);
    final out = <String, int>{};
    var base = db.select("SELECT count(*) AS n FROM cards WHERE deleted = 0 AND kind IN ('word','term') AND created_ts < ?",
        [DateTime.parse(ds.first).millisecondsSinceEpoch]).first['n'] as int;
    final perDay = <String, int>{};
    for (final r in db.select("SELECT created_ts FROM cards WHERE deleted = 0 AND kind IN ('word','term') AND created_ts >= ?",
        [DateTime.parse(ds.first).millisecondsSinceEpoch])) {
      final d = dayKey(DateTime.fromMillisecondsSinceEpoch(r['created_ts'] as int));
      perDay[d] = (perDay[d] ?? 0) + 1;
    }
    for (final d in ds) {
      base += perDay[d] ?? 0;
      out[d] = base;
    }
    return out;
  }

  /// 每天的平均发音得分（0~100）。
  Map<String, double> pronByDay(int n) {
    final ds = days(n);
    final sums = <String, List<double>>{};
    for (final r in docs.records('pron', sinceMs: DateTime.parse(ds.first).millisecondsSinceEpoch)) {
      final s = asDouble(r['o']) ?? asDouble(r['a']);
      if (s == null) continue;
      sums.putIfAbsent(r['_day'] as String, () => []).add(s);
    }
    return {for (final e in sums.entries) e.key: e.value.reduce((a, b) => a + b) / e.value.length};
  }

  /// 每天的平均语速（词/分钟，来自口语日记、面试答案、汇报排练）。
  Map<String, double> wpmByDay(int n) {
    final ds = days(n);
    final sums = <String, List<double>>{};
    for (final r in docs.records('speech', sinceMs: DateTime.parse(ds.first).millisecondsSinceEpoch)) {
      final w = asDouble(r['wpm']);
      if (w == null || w <= 0) continue;
      sums.putIfAbsent(r['_day'] as String, () => []).add(w);
    }
    return {for (final e in sums.entries) e.key: e.value.reduce((a, b) => a + b) / e.value.length};
  }

  /// 某周（从 [start] 的周一开始）的汇总。
  WeekSummary week(DateTime start) {
    final s = DateTime(start.year, start.month, start.day);
    final e = s.add(const Duration(days: 7));
    final ds = [for (var i = 0; i < 7; i++) dayKey(s.add(Duration(days: i)))];
    final byGroup = <String, int>{};
    var seconds = 0;
    final active = <String>{};
    for (final r in db.select('SELECT day, kind, sum(seconds) AS s FROM practice WHERE day >= ? AND day <= ? GROUP BY day, kind',
        [ds.first, ds.last])) {
      final sec = r['s'] as int;
      seconds += sec;
      final g = practiceGroupOf(r['kind'] as String);
      byGroup[g] = (byGroup[g] ?? 0) + sec;
      if (sec > 0) active.add(r['day'] as String);
    }
    final reviews = db.select('SELECT count(*) AS n FROM reviews WHERE ts >= ? AND ts < ?',
        [s.millisecondsSinceEpoch, e.millisecondsSinceEpoch]).first['n'] as int;
    final newCards = db.select('SELECT count(*) AS n FROM cards WHERE deleted = 0 AND created_ts >= ? AND created_ts < ?',
        [s.millisecondsSinceEpoch, e.millisecondsSinceEpoch]).first['n'] as int;
    final pron = [
      for (final r in docs.records('pron', sinceMs: s.millisecondsSinceEpoch))
        if ((r['_ts'] as int) < e.millisecondsSinceEpoch) ?(asDouble(r['o']) ?? asDouble(r['a'])),
    ];
    final speech = [
      for (final r in docs.records('speech', sinceMs: s.millisecondsSinceEpoch))
        if ((r['_ts'] as int) < e.millisecondsSinceEpoch) r,
    ];
    final wpms = [for (final r in speech) ?asDouble(r['wpm'])].where((w) => w > 0).toList();
    final speakSec = speech.fold<double>(0, (a, r) => a + (asDouble(r['seconds']) ?? 0));
    return WeekSummary(
      start: s,
      minutes: (seconds / 60).round(),
      activeDays: active.length,
      byGroup: {for (final g in byGroup.entries) g.key: (g.value / 60).round()},
      reviews: reviews,
      newCards: newCards,
      pronAvg: pron.isEmpty ? null : pron.reduce((a, b) => a + b) / pron.length,
      pronCount: pron.length,
      wpmAvg: wpms.isEmpty ? null : wpms.reduce((a, b) => a + b) / wpms.length,
      speakingMinutes: (speakSec / 60).round(),
    );
  }

  /// 本周一。
  DateTime get thisMonday => today.subtract(Duration(days: today.weekday - 1));
}

// ---------- 发音弱点 ----------

/// 把国际音标拆成音素（双元音、塞擦音、r 化元音算一个）。
List<String> ipaPhonemes(String ipa) {
  const multi = ['aɪ', 'eɪ', 'oʊ', 'aʊ', 'ɔɪ', 'tʃ', 'dʒ', 'ɪr', 'ɛr', 'ʊr'];
  final s = ipa.replaceAll(RegExp(r'[ˈˌ./\s()ː]'), '');
  final out = <String>[];
  var i = 0;
  while (i < s.length) {
    final two = i + 2 <= s.length ? s.substring(i, i + 2) : '';
    if (multi.contains(two) && !two.endsWith('r')) {
      out.add(two);
      i += 2;
    } else {
      out.add(s[i]);
      i += 1;
    }
  }
  return out;
}

/// 某个音素的累计表现。
class PhonemeStat {
  PhonemeStat(this.phoneme);

  final String phoneme;
  int count = 0;
  double sum = 0;
  int low = 0;
  final Map<String, int> words = {};

  double get average => count == 0 ? 100 : sum / count;

  double get lowRate => count == 0 ? 0 : low / count;
}

/// 历次评测里的发音弱点：按音素汇总（有 Azure 音素分时直接用；只有单词得分时，按词典音标把单词的错分摊到它的音素上）。
class PronDiagnosis {
  PronDiagnosis(this.phonemes, this.words, this.records, this.omissionRate);

  final List<PhonemeStat> phonemes;

  /// 常读错的词：[(词, 读错次数, 出现次数)]。
  final List<(String, int, int)> words;
  final int records;
  final double omissionRate;

  /// 最弱的几个音（至少出现 [minCount] 次）。
  List<PhonemeStat> weakest({int n = 6, int minCount = 5}) {
    final l = phonemes.where((p) => p.count >= minCount).toList()..sort((a, b) => a.average.compareTo(b.average));
    return l.take(n).toList();
  }

  static PronDiagnosis from(List<Map<String, dynamic>> records, {String Function(String word)? ipaOf}) {
    final stats = <String, PhonemeStat>{};
    final wordSeen = <String, int>{}, wordBad = <String, int>{};
    var total = 0, omitted = 0;
    for (final r in records) {
      for (final w in asList(r['words']).map(asMap)) {
        final word = asStr(w['w']).toLowerCase().replaceAll(RegExp(r"[^a-z'-]"), '');
        if (word.isEmpty) continue;
        final score = asDouble(w['s']);
        final err = asStr(w['e']);
        if (err == 'insertion') continue;
        total++;
        if (err == 'omission') omitted++;
        wordSeen[word] = (wordSeen[word] ?? 0) + 1;
        final bad = err == 'omission' || err == 'mispronunciation' || (score != null && score < 60);
        if (bad) wordBad[word] = (wordBad[word] ?? 0) + 1;
        final ph = asList(w['p']);
        if (ph.isNotEmpty) {
          for (final p in ph) {
            final l = asList(p);
            if (l.isEmpty) continue;
            final sym = asStr(l.first);
            final s = l.length > 1 ? asDouble(l[1]) : null;
            if (sym.isEmpty || s == null) continue;
            final st = stats.putIfAbsent(sym, () => PhonemeStat(sym));
            st.count++;
            st.sum += s;
            if (s < 60) {
              st.low++;
              st.words[word] = (st.words[word] ?? 0) + 1;
            }
          }
        } else if (ipaOf != null && score != null) {
          final ipa = ipaOf(word);
          if (ipa.isEmpty) continue;
          for (final sym in ipaPhonemes(ipa).toSet()) {
            final st = stats.putIfAbsent(sym, () => PhonemeStat(sym));
            st.count++;
            st.sum += score;
            if (bad) {
              st.low++;
              st.words[word] = (st.words[word] ?? 0) + 1;
            }
          }
        }
      }
    }
    final words = [
      for (final e in wordBad.entries)
        if (e.value >= 2) (e.key, e.value, wordSeen[e.key] ?? e.value),
    ]..sort((a, b) => b.$2.compareTo(a.$2));
    return PronDiagnosis(stats.values.toList(), words.take(30).toList(), records.length, total == 0 ? 0 : omitted / total);
  }
}

/// 口语统计：词数、语速、口头禅。
class SpeechMetrics {
  SpeechMetrics(this.words, this.seconds, this.fillers);

  final int words;
  final double seconds;

  /// {口头禅: 次数}
  final Map<String, int> fillers;

  double get wpm => seconds <= 0 ? 0 : words / seconds * 60;

  int get fillerCount => fillers.values.fold(0, (a, b) => a + b);

  /// 每 100 词的口头禅数。
  double get fillerRate => words == 0 ? 0 : fillerCount * 100 / words;

  static const fillerPatterns = {
    'um': r'\bu+m+\b',
    'uh': r'\bu+h+\b',
    'er': r'\be+r+m*\b',
    'ah': r'\ba+h+\b',
    'you know': r'\byou know\b',
    'I mean': r'\bi mean\b',
    'kind of': r'\bkind of\b',
    'sort of': r'\bsort of\b',
    'like': r'(?:^|[,.] |\bis |\bwas |\bit\x27s )like\b',
    'basically': r'\bbasically\b',
    'actually': r'\bactually\b',
  };

  static SpeechMetrics of(String transcript, double seconds) {
    final t = transcript.toLowerCase();
    final words = RegExp(r"[a-z][a-z'-]*").allMatches(t).length;
    final fillers = <String, int>{};
    fillerPatterns.forEach((name, re) {
      final n = RegExp(re).allMatches(t).length;
      if (n > 0) fillers[name] = n;
    });
    return SpeechMetrics(words, max(0, seconds), fillers);
  }

  Map<String, dynamic> toJson() => {'words': words, 'seconds': seconds.round(), 'wpm': wpm.round(), 'fillers': fillers};

  /// 中文点评。
  String get comment {
    final parts = <String>[];
    if (wpm > 0) {
      parts.add(wpm < 100
          ? '语速 ${wpm.round()} 词/分，偏慢（汇报一般 130～160）'
          : wpm > 175
              ? '语速 ${wpm.round()} 词/分，偏快，听众跟不上'
              : '语速 ${wpm.round()} 词/分，合适');
    }
    if (fillerCount > 0) {
      final top = (fillers.entries.toList()..sort((a, b) => b.value.compareTo(a.value))).take(3).map((e) => '${e.key}×${e.value}').join('，');
      parts.add('口头禅 $fillerCount 次（$top）');
    }
    return parts.join('；');
  }
}

/// 把 JSON 编码的数据放进记录（统计用的简单封装）。
String compactJson(Object o) => jsonEncode(o);
