import 'dart:convert';

import 'util.dart';
import 'wordbooks.dart';

class GlossaryEntry {
  GlossaryEntry(this.en, this.zh, this.note);

  final String en;
  final String zh;
  final String note;
}

/// 内置水文气象术语表：划词时先查这里，保证 basin=流域、discharge=流量 这类领域含义。
class Glossary {
  Glossary(Iterable<GlossaryEntry> entries) {
    for (final e in entries) {
      _byKey[e.en.toLowerCase()] = e;
      if (e.en.contains(' ')) _maxWords = _maxWords < e.en.split(' ').length ? e.en.split(' ').length : _maxWords;
    }
  }

  /// 标了 rel 的条目只是某个主题的相关说法（例如 evaporation 归在“蒸散发”主题下），不是译名，不收录。
  factory Glossary.fromJson(String text) {
    final terms = asList(asMap(jsonDecode(text))['terms']).map(asMap).where((t) => t['rel'] != true);
    return Glossary(terms.map((t) => GlossaryEntry(asStr(t['en']), asStr(t['zh']), asStr(t['note']))));
  }

  final Map<String, GlossaryEntry> _byKey = {};
  int _maxWords = 1;

  int get length => _byKey.length;

  /// 全部词条（每日一词等用）。
  List<GlossaryEntry> get entries => _byKey.values.toList();

  static String _singular(String w) {
    if (w.length > 4 && w.endsWith('ies')) return '${w.substring(0, w.length - 3)}y';
    if (w.length > 4 && w.endsWith('es') && (w.endsWith('ches') || w.endsWith('shes') || w.endsWith('xes'))) {
      return w.substring(0, w.length - 2);
    }
    if (w.length > 3 && w.endsWith('s') && !w.endsWith('ss') && !w.endsWith('us') && !w.endsWith('is')) {
      return w.substring(0, w.length - 1);
    }
    return w;
  }

  GlossaryEntry? lookup(String text) {
    final t = text.trim().toLowerCase().replaceAll(RegExp(r'''^[^a-z0-9]+|[^a-z0-9]+$'''), '');
    if (t.isEmpty) return null;
    final hit = _byKey[t];
    if (hit != null) return hit;
    final words = t.split(RegExp(r'\s+'));
    words[words.length - 1] = _singular(words.last);
    return _byKey[words.join(' ')];
  }

  /// 在一句话里找出所有术语（最长匹配优先），用于给识别服务提供上下文、给句子标注术语。
  List<GlossaryEntry> findIn(String sentence) {
    final words = RegExp(r"[A-Za-z][A-Za-z\-']*").allMatches(sentence).map((m) => m[0]!).toList();
    final out = <GlossaryEntry>[];
    var i = 0;
    while (i < words.length) {
      var matched = 0;
      for (var n = _maxWords; n >= 1; n--) {
        if (i + n > words.length) continue;
        final e = lookup(words.sublist(i, i + n).join(' '));
        if (e != null) {
          out.add(e);
          matched = n;
          break;
        }
      }
      i += matched == 0 ? 1 : matched;
    }
    return out;
  }
}

class Scenario {
  Scenario(this.raw);

  final Map<String, dynamic> raw;

  String get id => asStr(raw['id']);

  String get group => asStr(raw['group']);

  String get title => asStr(raw['title']);

  String get desc => asStr(raw['desc']);

  String get role => asStr(raw['role']);

  String get userRole => asStr(raw['user_role']);

  String get goal => asStr(raw['goal']);

  String get opening => asStr(raw['opening']);

  bool get male => asStr(raw['voice']) == 'male';

  bool get allowExtra => raw['allow_extra'] == true;

  List<Map<String, dynamic>> get tips => asList(raw['tips']).map(asMap).toList();

  bool get isInterview => group == 'interview';

  static Scenario custom(String situation, {bool male = false}) => Scenario({
        'id': 'custom',
        'group': 'custom',
        'title': '自定义情境',
        'desc': situation,
        'role': 'The other person in this situation described by the learner (in Chinese or English): $situation. '
            'Infer a realistic role for yourself and play it.',
        'user_role': 'The learner, as described in the situation.',
        'goal': 'Rehearse this real upcoming situation so the learner feels prepared.',
        'opening': '',
        'voice': male ? 'male' : 'female',
        'tips': <Map<String, dynamic>>[],
      });
}

class ScenarioGroup {
  ScenarioGroup(this.id, this.title, this.desc, this.icon);

  final String id;
  final String title;
  final String desc;
  final String icon;
}

class DrillItem {
  DrillItem(this.raw);

  final Map<String, dynamic> raw;

  /// 评测用的参考文本（数字类条目是读法）
  String get text => asStr(raw['text']);

  /// 屏幕上显示的写法
  String get display => asStr(raw['display'], text);

  String get ipa => asStr(raw['ipa']);

  String get stress => asStr(raw['stress']);

  String get zh => asStr(raw['zh']);

  String get tip => asStr(raw['tip']);

  String get focus => asStr(raw['focus']);

  String get us => asStr(raw['us']);

  String get uk => asStr(raw['uk']);
}

class DrillSection {
  DrillSection(this.id, this.title, this.desc, this.items);

  final String id;
  final String title;
  final String desc;
  final List<DrillItem> items;
}

class Content {
  Content(
      {required this.glossary,
      required this.groups,
      required this.scenarios,
      required this.drills,
      this.wordbooks = const []});

  /// [wordbooks] 是 assets/content/wordbooks.json，[lifeVocab] 是 life_vocab.json（编成“出国生活词汇”一本）。
  factory Content.fromJson(
      {required String glossary,
      required String scenarios,
      required String drills,
      String? wordbooks,
      String? lifeVocab}) {
    final s = asMap(jsonDecode(scenarios));
    final d = asMap(jsonDecode(drills));
    return Content(
      wordbooks: parseBuiltinBooks(wordbooks, lifeVocab),
      glossary: Glossary.fromJson(glossary),
      groups: [
        for (final g in asList(s['groups']).map(asMap))
          ScenarioGroup(asStr(g['id']), asStr(g['title']), asStr(g['desc']), asStr(g['icon'])),
      ],
      scenarios: asList(s['scenarios']).map((e) => Scenario(asMap(e))).toList(),
      drills: [
        for (final sec in asList(d['sections']).map(asMap))
          DrillSection(asStr(sec['id']), asStr(sec['title']), asStr(sec['desc']),
              asList(sec['items']).map((e) => DrillItem(asMap(e))).toList()),
      ],
    );
  }

  final Glossary glossary;
  final List<ScenarioGroup> groups;
  final List<Scenario> scenarios;
  final List<DrillSection> drills;

  /// 内置单词本（默认那本在前）。
  final List<WordBook> wordbooks;

  List<Scenario> inGroup(String id) => scenarios.where((s) => s.group == id).toList();
}
