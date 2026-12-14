import 'dart:convert';
import 'dart:math';

import 'db.dart';
import 'docs.dart';
import 'settings.dart';
import 'study.dart';
import 'util.dart';

/// 单词本。内置几本（水文气象核心词汇、科研写作与汇报、AI 与数据科学、出国生活），
/// 另有 LitDesk 从论文里挑出来发来的生词表，以及从自己论文的高频词生成的词表（这两种随同步到每台设备）。
///
/// 学习进度按词记，不按本记：标“认识”存在已认识的词里（Hub 标生词时也会跳过），学过的词是一张复习卡片（FSRS）。
/// 同一个词出现在几本里，进度是同一份。
const wordbookColl = 'wordbook';
const wordbookWordColl = 'wordbook_word';

/// 学新词、标认识的记录（每日计数、活动记录用）：{book, w, act: learn | known}。
const wordbookRecord = 'wb';

/// 测验记录：{book, n, right, modes}。
const quizRecord = 'wb_quiz';

const defaultBookId = 'hydromet-core';

/// 比较用的词形：小写、空白合并成一个空格、连字符两边不留空。
String wordKey(String w) => w.trim().toLowerCase().replaceAll(RegExp(r'\s+'), ' ').replaceAll(RegExp(r'\s*-\s*'), '-');

/// 一个英文词的常见变形（与 tools/build_wordbooks.py 的 inflections 一致）。
Set<String> wordForms(String word) {
  final w = word.toLowerCase();
  final out = {w, '${w}s', '${w}es', '${w}ed', '${w}d', '${w}ing', ...?_irregular[w]};
  const vowels = 'aeiou';
  if (w.length > 2 && w.endsWith('y') && !vowels.contains(w[w.length - 2])) {
    out.addAll(['${w.substring(0, w.length - 1)}ies', '${w.substring(0, w.length - 1)}ied']);
  }
  if (w.endsWith('e')) out.addAll(['${w.substring(0, w.length - 1)}ing', '${w.substring(0, w.length - 1)}ed']);
  if (w.length >= 3 &&
      !'aeiouwxy'.contains(w[w.length - 1]) &&
      vowels.contains(w[w.length - 2]) &&
      !vowels.contains(w[w.length - 3])) {
    out.addAll(['$w${w[w.length - 1]}ed', '$w${w[w.length - 1]}ing']);
  }
  return out;
}

const _irregular = <String, List<String>>{
  'drive': ['drove', 'driven'], 'rise': ['rose', 'risen'], 'fall': ['fell', 'fallen'], 'show': ['showed', 'shown'],
  'grow': ['grew', 'grown'], 'take': ['took', 'taken'], 'give': ['gave', 'given'], 'bring': ['brought'],
  'lead': ['led'], 'find': ['found'], 'hold': ['held'], 'run': ['ran'], 'begin': ['began', 'begun'],
  'freeze': ['froze', 'frozen'], 'write': ['wrote', 'written'], 'make': ['made'], 'keep': ['kept'],
  'leave': ['left'], 'see': ['saw', 'seen'], 'become': ['became'], 'choose': ['chose', 'chosen'],
  'undergo': ['underwent', 'undergone'], 'outweigh': ['outweighed'], 'shed': ['shed'], 'set': ['set'],
  'spread': ['spread'], 'split': ['split'], 'feed': ['fed'], 'meet': ['met'], 'build': ['built'],
};

/// 在句子里找出这个词（或词组）出现的位置：[(起点, 终点)]，词组中间插了宾语时分成几段（attribute A to B）。
/// [forms] 是论文里实际出现过的写法（LitDesk 发来的），优先用。找不到返回空列表。
List<(int, int)> findWordSpans(String sentence, String headword, {List<String> forms = const []}) {
  final text = sentence.toLowerCase();
  RegExpMatch? first(String pattern) => RegExp(pattern).firstMatch(text);
  String b(String s) => '(?<![a-z])$s(?![a-z])';
  final candidates = <String>{for (final f in forms) f.trim().toLowerCase(), headword.trim().toLowerCase()}..remove('');
  // 先找整体出现（含论文里的写法和规则变形）
  for (final c in candidates) {
    final words = c.split(RegExp(r'\s+'));
    final firsts = wordForms(words.first), lasts = wordForms(words.last);
    final mid = words.length > 2 ? words.sublist(1, words.length - 1).map(RegExp.escape).toList() : <String>[];
    final variants = words.length == 1
        ? [for (final f in firsts) RegExp.escape(f)]
        : [
            for (final a in firsts)
              for (final z in lasts) [RegExp.escape(a), ...mid, RegExp.escape(z)].join(r'[\s\-]+'),
          ];
    variants.sort((x, y) => y.length.compareTo(x.length));
    for (final v in variants) {
      final m = first(b(v));
      if (m != null) return [(m.start, m.end)];
    }
  }
  // 词组中间插了别的词：按顺序分别找
  final words = headword.trim().toLowerCase().split(RegExp(r'\s+'));
  if (words.length < 2) return const [];
  final out = <(int, int)>[];
  var from = 0;
  for (var i = 0; i < words.length; i++) {
    final alts = (i == 0 || i == words.length - 1) ? wordForms(words[i]).toList() : [words[i]];
    alts.sort((x, y) => y.length.compareTo(x.length));
    RegExpMatch? hit;
    for (final a in alts) {
      final m = RegExp(b(RegExp.escape(a))).allMatches(text, from).firstOrNull;
      if (m != null && (hit == null || m.start < hit.start)) hit = m;
    }
    if (hit == null) return const [];
    out.add((hit.start, hit.end));
    from = hit.end;
  }
  return out;
}

/// 例句挖空：把这个词换成下划线（例句填空用）。找不到这个词时返回 null。
String? clozeOf(String sentence, String headword, {List<String> forms = const []}) {
  final spans = findWordSpans(sentence, headword, forms: forms);
  if (spans.isEmpty) return null;
  final sb = StringBuffer();
  var last = 0;
  for (final (a, z) in spans) {
    sb
      ..write(sentence.substring(last, a))
      ..write('_' * max(4, min(10, z - a)));
    last = z;
  }
  sb.write(sentence.substring(last));
  return sb.toString();
}

/// 释义里的第一个意思（去掉 n. v. 这类词性标记），选择题选项和卡片提示用。
String shortZh(String zh, {int maxLen = 24}) {
  var t = zh.replaceAll(r'\n', '\n').split('\n').first.trim();
  t = t.replaceFirst(RegExp(r'^(?:(?:n|v|vt|vi|a|adj|adv|prep|conj|abbr|pron|num|art|int|phr)\.\s*)+'), '');
  t = t.split(RegExp(r'[；;]')).first.trim();
  if (t.length > maxLen) t = '${t.substring(0, maxLen)}…';
  return t;
}

/// 拼写题判对：不分大小写，连字符和空格当成一样，忽略首尾标点；也接受论文里出现过的写法。
bool spellingMatches(String answer, BookWord w) {
  String n(String s) => s.toLowerCase().replaceAll(RegExp(r'[\-‐–]'), ' ').replaceAll(RegExp(r"[^a-z0-9ñ' ]"), '').replaceAll(RegExp(r'\s+'), ' ').trim();
  final a = n(answer);
  if (a.isEmpty) return false;
  return a == n(w.w) || a == n(w.key) || w.forms.any((f) => n(f) == a);
}

/// 一句例句。
class BookExample {
  const BookExample(this.en, {this.zh = '', this.page = 0, this.paper = const {}});

  final String en;
  final String zh;
  final int page;

  /// 出处（LitDesk 发来的 PaperRef）。
  final Map<String, dynamic> paper;

  String get citation {
    final a = asStr(paper['first_author']), y = asStr(paper['year']);
    final cite = [a, y].where((s) => s.isNotEmpty).join(' ');
    return [if (cite.isNotEmpty) cite else asStr(paper['title']), if (page > 0) '第 $page 页'].where((s) => s.isNotEmpty).join(' · ');
  }
}

/// 单词本里的一个词。
class BookWord {
  BookWord({
    required this.w,
    String key = '',
    this.pos = '',
    this.zh = '',
    this.ipa = '',
    this.ex = '',
    this.exZh = '',
    this.note = '',
    this.col = const [],
    this.unit = 0,
    this.kind = '',
    this.forms = const [],
    this.examples = const [],
    this.count = 0,
    this.rank = 0,
    this.page = 0,
    this.paper = const {},
    this.order = 0,
  }) : key = key.isEmpty ? wordKey(w) : wordKey(key);

  /// 显示的写法（词头）。
  final String w;

  /// 小写原形：判断认识没有、去重都用它。
  final String key;
  final String pos, zh, ipa, ex, exZh, note;
  final List<String> col;
  final int unit;

  /// term 术语、word 单词、phrase 词组（LitDesk 发来的）；内置的为空，按单词本决定。
  final String kind;

  /// 论文里出现过的写法（LitDesk 发来的）。
  final List<String> forms;
  final List<BookExample> examples;
  final int count, rank, page, order;
  final Map<String, dynamic> paper;

  bool get isPhrase => w.trim().contains(' ');

  /// 用词典补上空着的释义和音标（LitDesk 发来的词可能没带）。
  BookWord withLookup({String zh = '', String ipa = ''}) {
    final z = this.zh.isEmpty ? zh : this.zh, i = this.ipa.isEmpty ? ipa : this.ipa;
    if (z == this.zh && i == this.ipa) return this;
    return BookWord(
      w: w,
      key: key,
      pos: pos,
      zh: z,
      ipa: i,
      ex: ex,
      exZh: exZh,
      note: note,
      col: col,
      unit: unit,
      kind: kind,
      forms: forms,
      examples: examples,
      count: count,
      rank: rank,
      page: page,
      paper: paper,
      order: order,
    );
  }

  /// 主例句在前，再是其它例句。
  List<BookExample> get allExamples => [
        if (ex.isNotEmpty) BookExample(ex, zh: exZh, page: page, paper: paper),
        ...examples.where((e) => e.en != ex),
      ];

  factory BookWord.fromBuiltin(Map<String, dynamic> j) => BookWord(
        w: asStr(j['w']),
        pos: asStr(j['pos']),
        zh: asStr(j['zh']),
        ipa: asStr(j['ipa']),
        ex: asStr(j['ex']),
        exZh: asStr(j['exZh']),
        note: asStr(j['note']),
        col: asList(j['col']).map(asStr).toList(),
        unit: asInt(j['u']),
      );

  /// 同步文档（LitDesk 导入、论文高频词生成）→ 词。
  factory BookWord.fromDoc(Map<String, dynamic> d) => BookWord(
        w: asStr(d['w'], asStr(d['key'])),
        key: asStr(d['key']),
        pos: asStr(d['pos']),
        zh: asStr(d['zh']),
        ipa: asStr(d['ipa']),
        ex: asStr(d['ex']),
        exZh: asStr(d['exZh']),
        note: asStr(d['note']),
        col: asList(d['col']).map(asStr).toList(),
        kind: asStr(d['kind']),
        forms: asList(d['forms']).map(asStr).toList(),
        examples: [
          for (final e in asList(d['examples']).map(asMap))
            if (asStr(e['text']).isNotEmpty)
              BookExample(asStr(e['text']), zh: asStr(e['zh']), page: asInt(e['page']), paper: asMap(e['paper'])),
        ],
        count: asInt(d['count']),
        rank: asInt(d['rank']),
        page: asInt(d['page']),
        paper: asMap(d['paper']),
        order: asInt(d['o']),
      );
}

/// 一本单词本。
class WordBook {
  WordBook({
    required this.id,
    required this.title,
    required this.source,
    required this.words,
    this.en = '',
    this.desc = '',
    this.units = const [],
    this.refs = const [],
    this.link = '',
    this.level = 0,
    this.created = '',
    this.updated = '',
    this.cardKind = 'word',
    this.isDefault = false,
  });

  final String id;
  final String title;

  /// builtin 内置、litdesk 从 LitDesk 发来、corpus 我的论文高频词。
  final String source;
  final List<BookWord> words;
  final String en, desc;
  final List<String> units;

  /// 来自哪些论文（PaperRef）。
  final List<Map<String, dynamic>> refs;

  /// 在 LitDesk 里打开（litdesk://paper?enl=12）。
  final String link;
  final int level;
  final String created, updated;

  /// 学这本的词时建的卡片类型（术语、词汇）。
  final String cardKind;
  final bool isDefault;

  bool get builtin => source == 'builtin';

  String get sourceLabel => switch (source) {
        'builtin' => '内置',
        'litdesk' => '来自 LitDesk',
        'corpus' => '我的论文高频词',
        _ => source,
      };

  /// 某个单元的词（单元从 0 数）。
  List<BookWord> unitWords(int u) => words.where((w) => w.unit == u).toList();
}

enum WordStatus { fresh, learning, mastered, known }

const wordStatusNames = {
  WordStatus.fresh: '未学',
  WordStatus.learning: '在学',
  WordStatus.mastered: '掌握',
  WordStatus.known: '认识',
};

/// 一张复习卡片的状态（按英文内容对应到词）。
class CardInfo {
  const CardInfo(this.id, this.state, this.stability, this.reps, this.lapses);

  final String id;
  final int state;
  final double stability;
  final int reps, lapses;

  /// 复习间隔到了三周以上（FSRS 稳定性 ≥ 21 天）算掌握。
  bool get mastered => state == 2 && stability >= 21;
}

/// 当前的学习状态快照：哪些词认识、哪些词有复习卡片。界面每次重建取一次。
class WordState {
  WordState(this.known, this.cards);

  final Set<String> known;
  final Map<String, CardInfo> cards;

  CardInfo? cardOf(BookWord w) => cards[w.key] ?? cards[w.w.trim().toLowerCase()];

  WordStatus of(BookWord w) {
    final c = cardOf(w);
    if (c != null) return c.mastered ? WordStatus.mastered : WordStatus.learning;
    if (known.contains(w.key) || known.contains(w.w.trim().toLowerCase())) return WordStatus.known;
    return WordStatus.fresh;
  }
}

/// 一本的进度。
class BookProgress {
  BookProgress(this.total, this.counts);

  final int total;
  final Map<WordStatus, int> counts;

  int count(WordStatus s) => counts[s] ?? 0;

  int get fresh => count(WordStatus.fresh);

  /// 学过（在学、掌握）和认识的。
  int get done => total - fresh;

  double get ratio => total == 0 ? 0 : done / total;
}

/// 内置单词本：assets/content/wordbooks.json，加上用生活词汇（life_vocab.json）编成的一本。
List<WordBook> parseBuiltinBooks(String? wordbooksJson, String? lifeVocabJson) {
  final out = <WordBook>[];
  if (wordbooksJson != null && wordbooksJson.isNotEmpty) {
    for (final b in asList(asMap(jsonDecode(wordbooksJson))['books']).map(asMap)) {
      final id = asStr(b['id']);
      out.add(WordBook(
        id: id,
        title: asStr(b['title']),
        en: asStr(b['en']),
        desc: asStr(b['desc']),
        source: 'builtin',
        units: asList(b['units']).map(asStr).toList(),
        words: [for (final w in asList(b['words']).map(asMap)) BookWord.fromBuiltin(w)],
        cardKind: id == 'academic-writing' ? 'word' : 'term',
        isDefault: b['default'] == true,
      ));
    }
  }
  if (lifeVocabJson != null && lifeVocabJson.isNotEmpty) {
    final scenes = asList(asMap(jsonDecode(lifeVocabJson))['scenes']).map(asMap).toList();
    final words = <BookWord>[];
    final seen = <String>{};
    for (var u = 0; u < scenes.length; u++) {
      for (final w in asList(scenes[u]['words']).map(asMap)) {
        final ex = asList(w['ex']).map(asMap).toList();
        final bw = BookWord(
          w: asStr(w['w']),
          zh: asStr(w['zh']),
          ex: ex.isEmpty ? '' : asStr(ex.first['en']),
          exZh: ex.isEmpty ? '' : asStr(ex.first['zh']),
          examples: [for (final e in ex.skip(1)) BookExample(asStr(e['en']), zh: asStr(e['zh']))],
          unit: u,
        );
        if (seen.add(bw.key)) words.add(bw);
      }
    }
    if (words.isNotEmpty) {
      out.add(WordBook(
        id: 'life-abroad',
        title: '出国生活词汇',
        en: 'Life abroad',
        desc: '租房、银行、看病、报销、交通等 ${scenes.length} 个出国工作生活场景里最常用的词，每个词配在这个场景里会说的话',
        source: 'builtin',
        units: [for (final s in scenes) asStr(s['title'])],
        words: words,
        cardKind: 'word',
      ));
    }
  }
  return out;
}

String _canonical(Object? v) {
  if (v is Map) {
    final keys = v.keys.map((k) => '$k').toList()..sort();
    return '{${keys.map((k) => '${jsonEncode(k)}:${_canonical(v[k])}').join(',')}}';
  }
  if (v is List) return '[${v.map(_canonical).join(',')}]';
  return jsonEncode(v);
}

/// 两份 JSON 数据是否相同（不管键的顺序）。
bool sameJson(Object? a, Object? b) => _canonical(a) == _canonical(b);

String _cleanDoi(String doi) =>
    doi.trim().toLowerCase().replaceFirst(RegExp(r'^(https?://(dx\.)?doi\.org/|doi:\s*)'), '').trim();

/// 文献去重用的键：DOI，没有就用 EndNote 记录号，再没有就用规整后的标题。
String paperKey(Map<String, dynamic> r) {
  final doi = _cleanDoi(asStr(r['doi']));
  if (doi.isNotEmpty) return 'doi:$doi';
  final enl = asInt(r['enl_id']);
  if (enl > 0) return 'enl:$enl';
  return 'title:${asStr(r['title']).toLowerCase().replaceAll(RegExp(r'[^a-z0-9一-鿿]+'), '')}';
}

/// 带时区的 ISO 时间 → 毫秒；解析不了时为 0。
int isoMillis(String s) => DateTime.tryParse(s.trim())?.millisecondsSinceEpoch ?? 0;

/// LitDesk 发来的生词表（收件箱 kind=vocab，协议见 docs/LINKAGE.md 第 8 节）→ 要写的同步文档 [(coll, id, data)]。
/// [existing] 取已有的文档（合并用）。HydroSpeak Hub 的 linkhub.py 里 vocab_docs 必须得到同样的结果：
/// 电脑版和 Hub 谁先看到谁导入，id 只由 from、list_id、key 决定。
List<(String, String, Map<String, dynamic>)> vocabDocs(Map<String, dynamic> item,
    Map<String, dynamic>? Function(String coll, String id) existing) {
  final extra = asMap(item['extra']);
  final from = asStr(item['from']).trim().isEmpty ? 'linkhub' : asStr(item['from']).trim();
  final listName = asStr(extra['list']).trim();
  final title = asStr(item['title']).trim();
  var listId = asStr(extra['list_id']).trim();
  if (listId.isEmpty) {
    final name = listName.isNotEmpty ? listName : title;
    listId = name.isNotEmpty ? 'list-${shortHash(name).substring(0, 12)}' : 'item-${asStr(item['id'])}';
  }
  final bookId = '$from:$listId';
  final created = asStr(item['created']);
  final refs = [for (final r in asList(item['refs'])) asMap(r)];
  Map<String, dynamic> refAt(Object? i) => i is num && i >= 0 && i < refs.length ? refs[i.toInt()] : <String, dynamic>{};

  final oldBook = existing(wordbookColl, bookId);
  final mergedRefs = <Map<String, dynamic>>[];
  final seenRefs = <String>{};
  for (final r in [...asList(oldBook?['refs']).map(asMap), ...refs]) {
    if (r.isNotEmpty && mergedRefs.length < 100 && seenRefs.add(paperKey(r))) mergedRefs.add(r);
  }
  final book = <String, dynamic>{
    'title': listName.isNotEmpty ? listName : (title.isNotEmpty ? title : asStr(oldBook?['title'], listId)),
    'source': from,
    'list_id': listId,
    'level': asInt(extra['level']) > 0 ? asInt(extra['level']) : asInt(oldBook?['level']),
    'link': asStr(item['link']).isNotEmpty ? asStr(item['link']) : asStr(oldBook?['link']),
    'desc': asStr(item['text']).trim().isNotEmpty ? asStr(item['text']).trim() : asStr(oldBook?['desc']),
    'refs': mergedRefs,
    'created': asStr(oldBook?['created']).isNotEmpty ? asStr(oldBook?['created']) : created,
    'updated': created,
  };
  final out = <(String, String, Map<String, dynamic>)>[(wordbookColl, bookId, book)];
  final base = isoMillis(created) * 1000;
  final items = asList(extra['items']).map(asMap).toList();
  final done = <String>{};
  for (var i = 0; i < items.length && i < 1000; i++) {
    final it = items[i];
    final key = wordKey(asStr(it['key']).isNotEmpty ? asStr(it['key']) : asStr(it['text']));
    if (key.isEmpty || key.contains('|') || !done.add(key)) continue;
    final id = '$bookId|$key';
    final ex = asStr(it['example']).trim();
    final examples = <Map<String, dynamic>>[
      for (final e in asList(it['examples']).map(asMap))
        if (asStr(e['text']).trim().isNotEmpty && asStr(e['text']).trim() != ex)
          {'text': asStr(e['text']).trim(), 'page': asInt(e['page']), 'paper': refAt(e['ref'])},
    ];
    final word = <String, dynamic>{
      'w': (asStr(it['text']).trim().isNotEmpty ? asStr(it['text']) : asStr(it['key'])).trim(),
      'key': key,
      'kind': asStr(it['kind']).isEmpty ? 'word' : asStr(it['kind']),
      'zh': asStr(it['zh']).trim(),
      'ipa': asStr(it['ipa']).trim(),
      'ex': ex,
      'page': asInt(it['page']),
      'paper': refAt(it['ref']),
      'forms': [
        for (final f in asList(it['forms']).map(asStr).map((s) => s.trim()).where((s) => s.isNotEmpty).toSet().take(8)) f,
      ],
      'count': asInt(it['count']),
      'rank': asInt(it['rank']),
      'note': asStr(it['note']).trim(),
      'examples': examples,
      'o': base + i,
    };
    final old = existing(wordbookWordColl, id);
    final more = <Map<String, dynamic>>[...examples];
    if (old != null) {
      for (final f in ['w', 'kind', 'zh', 'ipa', 'note']) {
        if (asStr(word[f]).isEmpty) word[f] = asStr(old[f]);
      }
      final oldEx = asStr(old['ex']);
      if (ex.isEmpty) {
        word['ex'] = oldEx;
        word['page'] = asInt(old['page']);
        word['paper'] = asMap(old['paper']);
      } else if (oldEx.isNotEmpty && oldEx != ex) {
        more.add({'text': oldEx, 'page': asInt(old['page']), 'paper': asMap(old['paper'])});
      }
      for (final e in asList(old['examples']).map(asMap)) {
        more.add({'text': asStr(e['text']), 'page': asInt(e['page']), 'paper': asMap(e['paper'])});
      }
      word['forms'] = <String>{...asList(old['forms']).map(asStr), ...(word['forms'] as List).cast<String>()}.take(8).toList();
      if (asInt(word['count']) == 0) word['count'] = asInt(old['count']);
      if (asInt(word['rank']) == 0) word['rank'] = asInt(old['rank']);
      if (old['o'] is num) word['o'] = asInt(old['o']);
    }
    final seenEx = <String>{asStr(word['ex'])};
    word['examples'] = [
      for (final e in more)
        if (asStr(e['text']).isNotEmpty && seenEx.add(asStr(e['text']))) e,
    ].take(5).toList();
    out.add((wordbookWordColl, id, word));
  }
  return out;
}

/// 单词本的查询和写入（写入都通过同步事件）。
class WordBooks {
  WordBooks({
    required this.db,
    required this.docs,
    required this.study,
    required this.settings,
    required this.builtins,
    this.clock = const Clock(),
  });

  final AppDatabase db;
  final Docs docs;
  final Study study;
  final Settings settings;
  final List<WordBook> builtins;
  final Clock clock;

  /// 导入的单词本（LitDesk、论文高频词），最近更新的在前。
  List<WordBook> imported() {
    final metas = docs.all(wordbookColl);
    if (metas.isEmpty) return const [];
    final byBook = <String, List<BookWord>>{};
    for (final r in db.select('SELECT id, data FROM docs WHERE coll = ? AND deleted = 0', [wordbookWordColl])) {
      final id = r['id'] as String;
      final cut = id.lastIndexOf('|');
      if (cut <= 0) continue;
      byBook.putIfAbsent(id.substring(0, cut), () => []).add(BookWord.fromDoc(asMap(jsonDecode(r['data'] as String))));
    }
    return [for (final (id, m, _) in metas) _importedBook(id, m, byBook[id] ?? [])];
  }

  WordBook _importedBook(String id, Map<String, dynamic> m, List<BookWord> words) => WordBook(
        id: id,
        title: asStr(m['title'], id),
        source: asStr(m['source'], 'litdesk'),
        desc: asStr(m['desc']),
        refs: asList(m['refs']).map(asMap).toList(),
        link: asStr(m['link']),
        level: asInt(m['level']),
        created: asStr(m['created']),
        updated: asStr(m['updated']),
        cardKind: 'word',
        words: words..sort((a, b) => a.order != b.order ? a.order.compareTo(b.order) : a.key.compareTo(b.key)),
      );

  /// 某本导入单词本的词文档：id 都以“单词本 id|”开头（'|' 的下一个字符是 '}'，按范围查，不用 LIKE 免得 _ % 当通配符）。
  List<(String, Map<String, dynamic>)> _wordDocs(String bookId) => [
        for (final r in db.select('SELECT id, data FROM docs WHERE coll = ? AND deleted = 0 AND id >= ? AND id < ?',
            [wordbookWordColl, '$bookId|', '$bookId}']))
          (r['id'] as String, asMap(jsonDecode(r['data'] as String))),
      ];

  /// 全部单词本：内置的在前（默认那本最前），再是导入的。
  List<WordBook> all() => [...builtins.where((b) => b.isDefault), ...builtins.where((b) => !b.isDefault), ...imported()];

  WordBook? book(String id) {
    for (final b in builtins) {
      if (b.id == id) return b;
    }
    final m = docs.get(wordbookColl, id);
    if (m == null) return null;
    return _importedBook(id, m, [for (final (_, d) in _wordDocs(id)) BookWord.fromDoc(d)]);
  }

  // ---------- 正在学的那本、每日新词数（同步设置，几台设备一致） ----------

  String get currentId => settings.synced<String>('wordbook_current', '');

  WordBook? get current {
    final id = currentId;
    final b = id.isEmpty ? null : book(id);
    if (b != null) return b;
    return builtins.where((b) => b.isDefault).firstOrNull ?? builtins.firstOrNull;
  }

  void setCurrent(String id) => settings.setSynced('wordbook_current', id);

  int get dailyNew => settings.synced<int>('wordbook_daily_new', 10);

  void setDailyNew(int n) => settings.setSynced('wordbook_daily_new', n.clamp(1, 100));

  // ---------- 状态 ----------

  WordState state() {
    final cards = <String, CardInfo>{};
    for (final r in db.select(
        'SELECT c.id, lower(c.back) AS b, coalesce(s.state, 1) AS st, coalesce(s.stability, 0) AS stab, '
        'coalesce(s.reps, 0) AS reps, coalesce(s.lapses, 0) AS lapses FROM cards c '
        'LEFT JOIN card_state s ON s.card_id = c.id WHERE c.deleted = 0')) {
      cards[wordKey(r['b'] as String)] = CardInfo(r['id'] as String, asInt(r['st']), (r['stab'] as num).toDouble(),
          asInt(r['reps']), asInt(r['lapses']));
    }
    return WordState(docs.knownWords(), cards);
  }

  BookProgress progress(WordBook b, [WordState? st]) {
    final s = st ?? state();
    final counts = <WordStatus, int>{};
    for (final w in b.words) {
      final k = s.of(w);
      counts[k] = (counts[k] ?? 0) + 1;
    }
    return BookProgress(b.words.length, counts);
  }

  int _startOfToday() {
    final n = clock.now();
    return DateTime(n.year, n.month, n.day).millisecondsSinceEpoch;
  }

  /// 今天学了几个新词（加入复习和标认识都算），几台设备合计。
  int learnedToday() => docs.records(wordbookRecord, sinceMs: _startOfToday()).length;

  /// 今天还可以学几个新词。
  int leftToday() => max(0, dailyNew - learnedToday());

  /// 这本里接下来要学的新词（按单元、词表顺序）。
  List<BookWord> nextNew(WordBook b, int n, [WordState? st]) {
    final s = st ?? state();
    return b.words.where((w) => s.of(w) == WordStatus.fresh).take(n).toList();
  }

  /// 卡片正面（看中文说英文）：释义 + 词性。
  static String promptOf(BookWord w, {String fallbackZh = ''}) {
    final zh = w.zh.isNotEmpty ? w.zh : fallbackZh;
    final short = zh.length > 40 ? shortZh(zh, maxLen: 40) : zh.replaceAll(r'\n', '；');
    return [if (short.isNotEmpty) short else '（${w.w.length} 个字母，想想怎么说）', if (w.pos.isNotEmpty) '（${w.pos}）'].join();
  }

  static String noteOf(BookWord w, {String fallbackIpa = ''}) {
    final ipa = w.ipa.isNotEmpty ? w.ipa : fallbackIpa;
    return [
      if (ipa.isNotEmpty) '/$ipa/',
      if (w.col.isNotEmpty) w.col.join('；'),
      if (w.ex.isNotEmpty) w.ex,
      if (w.exZh.isNotEmpty) w.exZh,
      if (w.note.isNotEmpty) w.note,
    ].join('\n');
  }

  String cardKindOf(WordBook b, BookWord w) {
    if (w.kind == 'term' || w.kind == 'word' || w.kind == 'phrase') return w.kind;
    if (b.cardKind == 'term') return 'term';
    return w.isPhrase ? 'phrase' : 'word';
  }

  /// 学这个词：建一张复习卡片（已经有同样英文的卡片就用那张），记一笔“学新词”。
  String learn(WordBook b, BookWord w, {String fallbackZh = '', String fallbackIpa = ''}) {
    final id = study.addCard(
      kind: cardKindOf(b, w),
      front: promptOf(w, fallbackZh: fallbackZh),
      back: w.w,
      note: noteOf(w, fallbackIpa: fallbackIpa),
      source: {'from': 'wordbook', 'book': b.id, 'book_title': b.title, if (w.paper.isNotEmpty) 'paper': w.paper},
      tags: b.title,
    );
    docs.record(wordbookRecord, {'book': b.id, 'title': b.title, 'w': w.key, 'act': 'learn'});
    return id;
  }

  /// 标为认识（以后不出现在新词里，Hub 标生词、LitDesk 挑生词也会跳过）；[known] 为 false 时取消。
  void markKnown(WordBook b, BookWord w, {bool known = true}) {
    docs.setKnown(w.key, known);
    if (known) docs.record(wordbookRecord, {'book': b.id, 'title': b.title, 'w': w.key, 'act': 'known'});
  }

  /// 测验答错：这个词已经在复习里时记一次“忘了”，让它尽快回来。返回是否记了。
  bool missed(BookWord w, [WordState? st]) {
    final c = (st ?? state()).cardOf(w);
    if (c == null) return false;
    study.review(c.id, 1, mode: 'quiz');
    return true;
  }

  void recordQuiz(String bookId, int n, int right, List<String> modes) =>
      docs.record(quizRecord, {'book': bookId, 'n': n, 'right': right, 'modes': modes});

  // ---------- 导入、生成、删除 ----------

  /// 导入 LitDesk 的生词表，返回单词本 id。没变化的词不重复写。
  String importVocab(Map<String, dynamic> item) {
    final out = vocabDocs(item, (coll, id) => docs.get(coll, id));
    final changed = [
      for (final (coll, id, data) in out)
        if (!sameJson(docs.get(coll, id), data)) (coll, id, data),
    ];
    docs.putMany(changed);
    return out.first.$2;
  }

  /// 用一组词生成单词本（比如论文高频词），返回 id。
  String createBook({required String title, required String source, required List<BookWord> words, String desc = ''}) {
    final now = clock.now();
    final id = '$source:${now.millisecondsSinceEpoch}';
    final iso = now.toIso8601String();
    final seen = <String>{};
    words = [
      for (final w in words)
        if (w.key.isNotEmpty && !w.key.contains('|') && seen.add(w.key)) w,
    ];
    docs.putMany([
      (wordbookColl, id, {'title': title, 'source': source, 'desc': desc, 'refs': <Object>[], 'created': iso, 'updated': iso}),
      for (var i = 0; i < words.length; i++)
        (
          wordbookWordColl,
          '$id|${words[i].key}',
          {
            'w': words[i].w,
            'key': words[i].key,
            'kind': words[i].kind,
            'zh': words[i].zh,
            'ipa': words[i].ipa,
            'ex': words[i].ex,
            'exZh': words[i].exZh,
            'count': words[i].count,
            'o': i,
          }
        ),
    ]);
    return id;
  }

  /// 删除导入的单词本（学过的卡片和认识的词保留）。
  void deleteBook(String id) {
    docs.deleteMany([
      (wordbookColl, id),
      for (final (wid, _) in _wordDocs(id)) (wordbookWordColl, wid),
    ]);
    if (currentId == id) setCurrent(defaultBookId);
  }

  /// 给 LitDesk 的词汇状态（hydrospeak/words.json）：认识的词、在复习里的词和词组。
  ({List<String> known, List<String> learning}) wordStatus() {
    final known = docs.knownWords().toList()..sort();
    final learning = [
      for (final r in db.select(
          "SELECT DISTINCT lower(back) AS b FROM cards WHERE deleted = 0 AND kind IN ('word', 'term', 'phrase') ORDER BY b"))
        wordKey(r['b'] as String),
    ];
    return (known: known, learning: learning);
  }
}
