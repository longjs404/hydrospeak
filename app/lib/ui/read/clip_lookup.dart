import '../../app_state.dart';
import '../../core/util.dart';

const _stopWords = {
  'a', 'an', 'the', 'of', 'and', 'or', 'in', 'on', 'at', 'to', 'for', 'from', 'by', 'with', 'as', 'is', 'are', 'was', //
  'were', 'be', 'been', 'this', 'that', 'these', 'those', 'it', 'its', 'we', 'our', 'their', 'not', 'no', 'but', 'if', //
  'than', 'then', 'so', 'such', 'into', 'over', 'under', 'between', 'within', 'via', 'per', 'can', 'may', 'will',
};

/// 词典释义的第一个义项（逐词显示时用）：“n. 径流(量)，决赛”→“n. 径流(量)”。
String firstSense(String zh) => zh.split(RegExp('[，；;]')).first.trim();

/// 复制即查词：查个人术语库、术语表和离线词典，返回通知的标题和正文。
/// 短语整体查不到时逐词给出（跳过 of、the 这类词）；首字母大写又查不到的词多半是人名地名，不打扰。
({String title, String body, String zh})? clipLookup(AppState app, String word) {
  final r = app.quickLookup(word);
  var zh = r.zh;
  var ipa = r.ipa;
  var source = r.source;
  if (zh.isEmpty && word.contains(' ')) {
    final parts = [
      for (final w in word.split(' '))
        if (!_stopWords.contains(w.toLowerCase()))
          if (app.quickLookup(w).zh case final z when z.isNotEmpty) '$w：${firstSense(z)}',
    ];
    if (parts.isEmpty) return null;
    zh = parts.take(3).join('；');
    ipa = '';
    source = '';
  }
  if (zh.isEmpty && (app.dictionary == null || word.contains(' ') || word != word.toLowerCase())) return null;
  final title = ipa.isEmpty ? word : '$word  /$ipa/';
  final short = zh.length > 140 ? '${zh.substring(0, 140)}…' : zh;
  final body = zh.isEmpty
      ? '离线词典里没有。点开可以让大模型解释。'
      : (source == '我的术语库' || source == '术语表' ? '$short（$source）' : short);
  return (title: title, body: body, zh: zh);
}

/// 最近复制查过的词，新的在前：[(词, 释义, 查过几次)]。已经在词汇本里或标为认识的不列。
List<(String, String, int)> recentLookups(AppState app, {int limit = 30, int days = 60}) {
  final since = DateTime.now().subtract(Duration(days: days)).millisecondsSinceEpoch;
  final saved = {for (final c in app.study.allCards(kinds: const ['word', 'term'], limit: 100000)) c.back.trim().toLowerCase()};
  final known = app.docs.knownWords();
  final order = <String>[];
  final info = <String, (String, String, int)>{};
  for (final r in app.docs.records('lookup', sinceMs: since, limit: 3000)) {
    final w = asStr(r['w']).trim();
    final k = w.toLowerCase();
    if (w.isEmpty || saved.contains(k) || known.contains(k)) continue;
    final prev = info[k];
    if (prev == null) {
      order.add(k);
      info[k] = (w, asStr(r['zh']), 1);
    } else {
      info[k] = (prev.$1, prev.$2, prev.$3 + 1);
    }
  }
  return [for (final k in order.take(limit)) info[k]!];
}
