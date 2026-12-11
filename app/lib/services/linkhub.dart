import 'dart:async';
import 'dart:convert';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:path/path.dart' as p;

import '../core/db.dart';
import '../core/settings.dart';
import '../core/study.dart';
import '../core/util.dart';

/// 和 LitDesk、ResearchNote、ReviewMe 联动：同一台电脑上通过联动目录交换 JSON，再用链接互相打开。
/// 协议见 docs/LINKAGE.md。HydroSpeak 一侧：
/// - 登记 apps/hydrospeak.json，接收 LitDesk 发来的原句（kind=sentence），放进句子本；
/// - 每月活动记录 activity/hydrospeak/（练习时长、句子本新增、复习卡片），ReviewMe 复盘汇总用；
/// - 处理 hydrospeak://paper（精读这篇）和 hydrospeak://sentences（句子本）链接。
const linkAppId = 'hydrospeak';
const hydroSpeakAccepts = ['sentence'];

/// 练习类型的中文名（活动记录的 detail）。
const practiceNames = {
  'review': '复习',
  'speak': '口语',
  'read': '精读',
  'listen': '听力',
  'roleplay': '情景对话',
  'shadow': '影子跟读',
  'drill': '专项练习',
  'interview': '面试问答',
  'retell': '复述',
  'write': '写作',
  'talk': '对话',
  'pron': '发音',
};

String defaultLinkHubDir() {
  final env = Platform.environment;
  final home = env['USERPROFILE'] ?? env['HOME'] ?? Directory.systemTemp.path;
  return p.join(home, 'Documents', 'LinkHub');
}

String _two(int v) => v.toString().padLeft(2, '0');

/// 带时区的本地时间：2026-12-11T12:06:00+08:00。
String isoLocal(DateTime t) {
  final d = t.toLocal();
  final off = d.timeZoneOffset;
  final m = off.inMinutes.abs();
  return '${dayKey(d)}T${_two(d.hour)}:${_two(d.minute)}:${_two(d.second)}${off.isNegative ? '-' : '+'}${_two(m ~/ 60)}:${_two(m % 60)}';
}

String cleanDoi(String doi) =>
    doi.trim().toLowerCase().replaceFirst(RegExp(r'^(https?://(dx\.)?doi\.org/|doi:\s*)'), '').trim();

/// 链接要打开的东西：精读某篇（enl 为 EndNote 记录号）或句子本。
class LinkTarget {
  const LinkTarget(this.kind, {this.enlId, this.doi = '', this.title = ''});

  final String kind;
  final int? enlId;
  final String doi, title;

  @override
  bool operator ==(Object other) =>
      other is LinkTarget && other.kind == kind && other.enlId == enlId && other.doi == doi && other.title == title;

  @override
  int get hashCode => Object.hash(kind, enlId, doi, title);

  @override
  String toString() => 'LinkTarget($kind, enl=$enlId, doi=$doi)';
}

class LinkHubService extends ChangeNotifier {
  LinkHubService({required this.db, required this.settings, required this.study, this.appVersion = ''});

  final AppDatabase db;
  final Settings settings;
  final Study study;
  final String appVersion;

  final _opens = StreamController<LinkTarget>.broadcast();

  /// 收到链接后要打开的页面（外壳监听）。
  Stream<LinkTarget> get opens => _opens.stream;

  /// 给没带中文的原句补译文（有大模型时由 AppState 设置）；返回 null 表示这次不翻。
  Future<String?> Function(String english)? translate;

  Timer? _timer, _debounce;
  bool _dirty = true;
  Set<String> _apps = {};
  final _lastActivity = <String, String>{};
  String lastError = '';
  DateTime? lastWrite;
  int imported = 0;

  bool get enabled => settings.local<bool>('linkage_enabled', Platform.isWindows);
  set enabled(bool v) {
    settings.setLocal('linkage_enabled', v);
    if (v) start();
    notifyListeners();
  }

  String get dir {
    final d = settings.local<String>('linkage_dir', '').trim();
    return d.isEmpty ? defaultLinkHubDir() : d;
  }

  set dir(String v) {
    settings.setLocal('linkage_dir', v.trim());
    _lastActivity.clear();
    _dirty = true;
    tick();
  }

  bool get registerLinks => settings.local<bool>('linkage_register_links', true);
  set registerLinks(bool v) => settings.setLocal('linkage_register_links', v);

  // ───────────────────────── 文件 ─────────────────────────

  String _path(String rel) => p.joinAll([dir, ...rel.split('/')]);

  /// 先写 .tmp 再改名（协议第 1 节）。
  void writeJson(String rel, Object data) {
    final f = File(_path(rel));
    f.parent.createSync(recursive: true);
    final tmp = File('${f.path}.tmp');
    tmp.writeAsStringSync(const JsonEncoder.withIndent('  ').convert(data));
    if (f.existsSync()) f.deleteSync();
    tmp.renameSync(f.path);
  }

  Map<String, dynamic>? readJson(String rel) {
    final f = File(_path(rel));
    if (!f.existsSync()) return null;
    try {
      var s = f.readAsStringSync();
      if (s.startsWith('﻿')) s = s.substring(1);
      return asMap(jsonDecode(s));
    } catch (_) {
      return null;
    }
  }

  String _registeredDir = '';
  DateTime? _registeredAt;

  /// 写 apps/hydrospeak.json。定时检查时只在换了目录、文件不见了或过了一小时才重写。
  void register({bool force = true}) {
    final now = DateTime.now();
    if (!force &&
        _registeredDir == dir &&
        _registeredAt != null &&
        now.difference(_registeredAt!) < const Duration(hours: 1) &&
        File(_path('apps/$linkAppId.json')).existsSync()) {
      return;
    }
    writeJson('apps/$linkAppId.json', {
      'format': 'linkhub-app',
      'version': 1,
      'app': linkAppId,
      'name': 'HydroSpeak',
      'app_version': appVersion,
      'scheme': 'hydrospeak',
      'updated': isoLocal(now),
      'accepts': hydroSpeakAccepts,
    });
    _registeredDir = dir;
    _registeredAt = now;
  }

  /// 某个软件登记过没有（每分钟刷新一次，界面上用）。
  bool hasApp(String app) => enabled && _apps.contains(app);

  /// 这篇在 LitDesk 里打开的链接；LitDesk 没登记时为 null。[paper] 是 Hub 给的 EndNote 文献。
  String? litDeskLink(Map<String, dynamic> paper) {
    if (!hasApp('litdesk')) return null;
    final enl = asInt(paper['id']);
    final doi = cleanDoi(asStr(paper['doi']));
    final q = [if (enl > 0) 'enl=$enl', if (doi.isNotEmpty) 'doi=${Uri.encodeQueryComponent(doi)}'];
    return q.isEmpty ? null : 'litdesk://paper?${q.join('&')}';
  }

  /// 已登记的软件（apps/*.json）。
  Map<String, Map<String, dynamic>> apps() {
    final d = Directory(_path('apps'));
    if (!d.existsSync()) return {};
    final out = <String, Map<String, dynamic>>{};
    for (final f in d.listSync().whereType<File>().where((f) => f.path.endsWith('.json'))) {
      final m = readJson('apps/${p.basename(f.path)}');
      if (m != null && m['format'] == 'linkhub-app') out[asStr(m['app'])] = m;
    }
    return out;
  }

  // ───────────────────────── 活动记录 ─────────────────────────

  /// 某月的活动：每天每类练习一条（时长），句子本新增和复习卡片各一条（数量）。按 id 合并，重写不会重复。
  Map<String, List<Map<String, Object?>>> activityOf(DateTime month) {
    final from = DateTime(month.year, month.month), to = DateTime(month.year, month.month + 1);
    final days = <String, List<Map<String, Object?>>>{};
    void add(String day, int ts, Map<String, Object?> item) =>
        days.putIfAbsent(day, () => []).add({'time': isoLocal(DateTime.fromMillisecondsSinceEpoch(ts)), ...item});
    for (final r in db.select(
        'SELECT day, kind, sum(seconds) AS s, sum(items) AS n, max(ts) AS t FROM practice WHERE day >= ? AND day < ? '
        'GROUP BY day, kind ORDER BY day, t',
        [dayKey(from), dayKey(to)])) {
      final kind = asStr(r['kind']);
      final minutes = ((asInt(r['s'])) / 60).round();
      if (minutes <= 0 && asInt(r['n']) <= 0) continue;
      final name = practiceNames[kind] ?? kind;
      add(asStr(r['day']), asInt(r['t']), {
        'id': 'practice-${r['day']}-$kind',
        'kind': 'practice',
        'title': '$name练习',
        'detail': name,
        'minutes': minutes,
        'count': asInt(r['n']),
      });
    }
    int ms(DateTime d) => d.millisecondsSinceEpoch;
    final cards = <String, (int, int)>{};
    for (final r in db.select(
        "SELECT created_ts AS t FROM cards WHERE deleted = 0 AND kind IN ('sentence', 'phrase', 'correction') AND created_ts >= ? AND created_ts < ?",
        [ms(from), ms(to)])) {
      final t = asInt(r['t']);
      final day = dayKey(DateTime.fromMillisecondsSinceEpoch(t));
      final old = cards[day];
      cards[day] = (old == null ? 1 : old.$1 + 1, old == null || t > old.$2 ? t : old.$2);
    }
    for (final e in cards.entries) {
      add(e.key, e.value.$2, {
        'id': 'sentence-${e.key}',
        'kind': 'sentence',
        'title': '句子本新增 ${e.value.$1} 句',
        'count': e.value.$1,
        'link': 'hydrospeak://sentences',
      });
    }
    final reviews = <String, (int, int)>{};
    for (final r in db.select('SELECT ts FROM reviews WHERE ts >= ? AND ts < ?', [ms(from), ms(to)])) {
      final t = asInt(r['ts']);
      final day = dayKey(DateTime.fromMillisecondsSinceEpoch(t));
      final old = reviews[day];
      reviews[day] = (old == null ? 1 : old.$1 + 1, old == null || t > old.$2 ? t : old.$2);
    }
    for (final e in reviews.entries) {
      add(e.key, e.value.$2, {'id': 'review-${e.key}', 'kind': 'review', 'title': '复习卡片 ${e.value.$1} 张', 'count': e.value.$1});
    }
    for (final list in days.values) {
      list.sort((a, b) => asStr(a['time']).compareTo(asStr(b['time'])));
    }
    return days;
  }

  /// 重写本月（每月头几天也重写上个月）的活动文件，内容没变就不写，返回写了几个文件。
  int writeActivity({DateTime? now}) {
    final t = now ?? DateTime.now();
    final months = [DateTime(t.year, t.month), if (t.day <= 3) DateTime(t.year, t.month - 1)];
    var n = 0;
    for (final m in months) {
      final key = '${m.year}-${_two(m.month)}';
      final days = activityOf(m);
      final body = jsonEncode(days);
      final rel = 'activity/$linkAppId/$key.json';
      final exists = File(_path(rel)).existsSync();
      if (_lastActivity[key] == body && exists) continue;
      _lastActivity[key] = body;
      if (days.isEmpty && !exists) continue;
      writeJson(rel, {'format': 'linkhub-activity', 'version': 1, 'app': linkAppId, 'month': key, 'updated': isoLocal(t), 'days': days});
      n++;
    }
    return n;
  }

  // ───────────────────────── 收件箱 ─────────────────────────

  /// 导入 inbox/hydrospeak 里的原句：进句子本（英文相同的不重复加）；处理完移到 done/，不认识的移到 failed/。
  int importInbox() {
    final d = Directory(_path('inbox/$linkAppId'));
    if (!d.existsSync()) return 0;
    final files = d.listSync().whereType<File>().where((f) => f.path.endsWith('.json')).toList()
      ..sort((a, b) => a.path.compareTo(b.path));
    var n = 0;
    final untranslated = <String>[];
    for (final f in files) {
      String? error;
      try {
        var s = f.readAsStringSync();
        if (s.startsWith('﻿')) s = s.substring(1);
        final m = asMap(jsonDecode(s));
        if (m['format'] != 'linkhub-item' || m['version'] != 1) {
          error = '不认识的格式：${m['format']} ${m['version']}';
        } else if (!hydroSpeakAccepts.contains(asStr(m['kind']))) {
          error = 'HydroSpeak 不接收 ${m['kind']}';
        } else if (asStr(m['text']).trim().isEmpty) {
          error = '原句是空的';
        } else {
          final id = importSentence(m);
          if (asStr(asMap(m['extra'])['translation']).trim().isEmpty) untranslated.add(id);
          n++;
        }
      } catch (e) {
        error = '$e';
      }
      _moveAway(f, error);
    }
    _cleanDone();
    if (n > 0) {
      imported += n;
      notifyListeners();
    }
    if (untranslated.isNotEmpty) unawaited(fillTranslations(untranslated));
    return n;
  }

  /// 一句一句补中文（复习时看中文想英文）；已经有中文的跳过，翻译失败的留空，以后在句子本里可以自己填。
  Future<int> fillTranslations(List<String> ids) async {
    final tr = translate;
    if (tr == null) return 0;
    var n = 0;
    for (final id in ids) {
      final c = study.card(id);
      if (c == null || c.front.trim().isNotEmpty) continue;
      try {
        final zh = (await tr(c.back))?.trim() ?? '';
        if (zh.isEmpty) continue;
        if (study.card(id)?.front.trim().isEmpty ?? false) {
          study.editCard(id, {'front': zh});
          n++;
        }
      } catch (_) {
        // 大模型暂时不可用：这句先不翻
      }
    }
    return n;
  }

  /// 一条原句进句子本，返回卡片 id。出处写进备注（作者 年份 · 章节 · 自己的备注）。
  String importSentence(Map<String, dynamic> m) {
    final extra = asMap(m['extra']);
    final refs = m['refs'] is List ? (m['refs'] as List).map(asMap).toList() : const <Map<String, dynamic>>[];
    final ref = refs.firstOrNull ?? const <String, dynamic>{};
    final cite = [asStr(ref['first_author']), if (ref['year'] != null) '${ref['year']}'].where((x) => x.isNotEmpty).join(' ');
    final from = asStr(m['from']);
    final note = [
      if (cite.isNotEmpty) cite else if (asStr(ref['title']).isNotEmpty) asStr(ref['title']),
      if (asStr(extra['section']).isNotEmpty) asStr(extra['section']),
      if (asStr(extra['note']).isNotEmpty) asStr(extra['note']),
    ].join(' · ');
    return study.addCard(
      kind: 'sentence',
      front: asStr(extra['translation']),
      back: asStr(m['text']).trim(),
      note: note,
      source: {
        'from': from.isEmpty ? 'linkhub' : from,
        if (ref.isNotEmpty) 'paper': ref,
        if (asStr(m['link']).isNotEmpty) 'link': asStr(m['link']),
      },
      tags: const {'litdesk': 'LitDesk', 'researchnote': 'ResearchNote', 'reviewme': 'ReviewMe'}[from] ?? '',
    );
  }

  void _moveAway(File f, String? error) {
    final dest = Directory(p.join(f.parent.path, error == null ? 'done' : 'failed'))..createSync(recursive: true);
    final target = p.join(dest.path, p.basename(f.path));
    try {
      if (File(target).existsSync()) File(target).deleteSync();
      f.renameSync(target);
      if (error != null) File(p.setExtension(target, '.error.txt')).writeAsStringSync(error);
    } catch (_) {
      try {
        f.deleteSync();
      } catch (_) {}
    }
  }

  void _cleanDone() {
    final d = Directory(_path('inbox/$linkAppId/done'));
    if (!d.existsSync()) return;
    final cutoff = DateTime.now().subtract(const Duration(days: 30));
    for (final f in d.listSync().whereType<File>()) {
      try {
        if (f.lastModifiedSync().isBefore(cutoff)) f.deleteSync();
      } catch (_) {}
    }
  }

  // ───────────────────────── 链接 ─────────────────────────

  /// hydrospeak://paper?enl=…&doi=…&title=…、hydrospeak://sentences
  static LinkTarget? parseLink(String url) {
    final u = Uri.tryParse(url.trim());
    if (u == null || u.scheme.toLowerCase() != 'hydrospeak') return null;
    final action = (u.host.isNotEmpty ? u.host : u.pathSegments.firstOrNull ?? '').toLowerCase();
    final q = u.queryParameters;
    switch (action) {
      case 'paper':
        final enl = int.tryParse(q['enl'] ?? '');
        final doi = cleanDoi(q['doi'] ?? '');
        if (enl == null && doi.isEmpty && (q['title'] ?? '').isEmpty) return null;
        return LinkTarget('paper', enlId: enl, doi: doi, title: q['title'] ?? '');
      case 'sentences':
        return const LinkTarget('sentences');
    }
    return null;
  }

  /// 外壳还没开始监听时收到的链接（软件是被链接启动的），外壳启动后用 [takePending] 取走。
  LinkTarget? _pending;

  LinkTarget? takePending() {
    final t = _pending;
    _pending = null;
    return t;
  }

  void handleLink(String url) {
    final t = parseLink(url);
    if (t == null) return;
    if (_opens.hasListener) {
      _opens.add(t);
    } else {
      _pending = t;
    }
  }

  /// 在 Hub 给的 EndNote 文献列表里找链接指的那篇：先比记录号，再比 DOI、标题。
  static Map<String, dynamic>? pickPaper(List<Map<String, dynamic>> papers, LinkTarget t) {
    String key(String s) => s.toLowerCase().replaceAll(RegExp(r'[^a-z0-9一-鿿]+'), '');
    if (t.enlId != null) {
      final hit = papers.where((x) => asInt(x['id']) == t.enlId).firstOrNull;
      if (hit != null) return hit;
    }
    if (t.doi.isNotEmpty) {
      final hit = papers.where((x) => cleanDoi(asStr(x['doi'])) == t.doi).firstOrNull;
      if (hit != null) return hit;
    }
    final k = key(t.title);
    if (k.length >= 8) return papers.where((x) => key(asStr(x['title'])) == k).firstOrNull;
    return null;
  }

  // ───────────────────────── 定时 ─────────────────────────

  /// 练习或卡片有变化：过几秒写一次活动。
  void markDirty() {
    _dirty = true;
    if (!enabled || _timer == null) return;
    _debounce?.cancel();
    _debounce = Timer(const Duration(seconds: 10), tick);
  }

  void start() {
    if (!enabled) return;
    _timer ??= Timer.periodic(const Duration(seconds: 60), (_) => tick());
    tick();
  }

  /// 登记、导入收件箱、需要时写活动。出错不影响别的功能，只记下错误。
  void tick() {
    if (!enabled) return;
    try {
      register(force: false);
      _apps = apps().keys.toSet();
      importInbox();
      if (_dirty) {
        _dirty = false;
        writeActivity();
      }
      lastWrite = DateTime.now();
      lastError = '';
    } catch (e) {
      lastError = '$e';
    }
    notifyListeners();
  }

  @override
  void dispose() {
    _timer?.cancel();
    _debounce?.cancel();
    _opens.close();
    super.dispose();
  }
}
