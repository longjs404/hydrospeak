import 'dart:math';
import 'dart:ui';

import 'package:uuid/uuid.dart';

import 'util.dart';

/// 在应用里给 PDF 做的标注。存在同步文档集合 [annotColl] 里：离线时先存本机，联网后同步，
/// Hub 收到后写进 EndNote 关联的 PDF 原文件（作者“HydroSpeak·标注”）。
///
/// 坐标按“显示出来的页面”归一化：0～1，左上角为原点。PDFium（应用）和 PyMuPDF（Hub）用同一套换算，
/// 旋转过的页面、裁剪框有偏移的页面都对得上。
const annotColl = 'pdf_annot';

/// 标注类型：高亮、下划线、删除线、波浪线、批注（选中文字加备注，或者页面上的便签）、手写。
const annotTypes = ['highlight', 'underline', 'strike', 'squiggly', 'note', 'ink'];

const annotTypeNames = {
  'highlight': '高亮',
  'underline': '下划线',
  'strike': '删除线',
  'squiggly': '波浪线',
  'note': '批注',
  'ink': '手写',
};

/// 可选的颜色：黄、绿、蓝、粉、红。
const annotColors = ['#FFD54F', '#81C784', '#64B5F6', '#F48FB1', '#E53935'];

Color annotColor(String hex) {
  final s = hex.replaceFirst('#', '');
  final v = int.tryParse(s.length == 6 ? 'FF$s' : s, radix: 16);
  return Color(v ?? 0xFFFFD54F);
}

double _r4(double v) => (v.clamp(0.0, 1.0) * 10000).roundToDouble() / 10000;

class PdfAnnot {
  PdfAnnot({
    required this.id,
    required this.rid,
    required this.page,
    required this.type,
    this.color = '#FFD54F',
    this.rects = const [],
    this.point,
    this.ink = const [],
    this.width = 0.003,
    this.text = '',
    this.note = '',
    this.ts = 0,
  });

  factory PdfAnnot.fromJson(String id, Map<String, dynamic> d) => PdfAnnot(
        id: id,
        rid: asInt(d['rid']),
        page: asInt(d['page'], 1),
        type: annotTypes.contains(d['type']) ? asStr(d['type']) : 'highlight',
        color: asStr(d['color'], '#FFD54F'),
        rects: [
          for (final r in asList(d['rects']))
            if (r is List && r.length == 4) Rect.fromLTRB(asDouble(r[0]) ?? 0, asDouble(r[1]) ?? 0, asDouble(r[2]) ?? 0, asDouble(r[3]) ?? 0),
        ],
        point: d['point'] is List && (d['point'] as List).length == 2
            ? Offset(asDouble((d['point'] as List)[0]) ?? 0, asDouble((d['point'] as List)[1]) ?? 0)
            : null,
        ink: [
          for (final s in asList(d['ink']))
            [
              for (final p in asList(s))
                if (p is List && p.length == 2) Offset(asDouble(p[0]) ?? 0, asDouble(p[1]) ?? 0),
            ],
        ],
        width: asDouble(d['width']) ?? 0.003,
        text: asStr(d['text']),
        note: asStr(d['note']),
        ts: asInt(d['ts']),
      );

  final String id;
  final int rid;

  /// 页码（从 1 开始）
  final int page;
  final String type;
  final String color;

  /// 文字类标注每行一个矩形（归一化）
  final List<Rect> rects;

  /// 便签的位置（归一化）
  final Offset? point;

  /// 手写的每一笔（归一化的点）
  final List<List<Offset>> ink;

  /// 手写笔画粗细（占页宽的比例）
  final double width;

  /// 选中的原文
  final String text;
  final String note;
  final int ts;

  Map<String, dynamic> toJson() => {
        'rid': rid,
        'page': page,
        'type': type,
        'color': color,
        if (rects.isNotEmpty) 'rects': [for (final r in rects) [_r4(r.left), _r4(r.top), _r4(r.right), _r4(r.bottom)]],
        if (point != null) 'point': [_r4(point!.dx), _r4(point!.dy)],
        if (ink.isNotEmpty) 'ink': [for (final s in ink) [for (final p in s) [_r4(p.dx), _r4(p.dy)]]],
        if (type == 'ink') 'width': width,
        if (text.isNotEmpty) 'text': text.length > 2000 ? text.substring(0, 2000) : text,
        if (note.isNotEmpty) 'note': note,
        'ts': ts,
      };

  PdfAnnot copyWith({String? type, String? color, String? note}) => PdfAnnot(
        id: id,
        rid: rid,
        page: page,
        type: type ?? this.type,
        color: color ?? this.color,
        rects: rects,
        point: point,
        ink: ink,
        width: width,
        text: text,
        note: note ?? this.note,
        ts: DateTime.now().millisecondsSinceEpoch,
      );

  /// 整条标注的外框（归一化）。
  Rect get bounds {
    final pts = [
      for (final r in rects) ...[r.topLeft, r.bottomRight],
      ?point,
      for (final s in ink) ...s,
    ];
    if (pts.isEmpty) return Rect.zero;
    var l = pts.first.dx, t = pts.first.dy, r = l, b = t;
    for (final p in pts) {
      l = min(l, p.dx);
      t = min(t, p.dy);
      r = max(r, p.dx);
      b = max(b, p.dy);
    }
    return Rect.fromLTRB(l, t, r, b);
  }

  /// 点（归一化坐标）有没有落在这条标注上。[slop] 是容差（占页面的比例）。
  bool hit(Offset p, {double slop = 0.012}) {
    for (final r in rects) {
      if (r.inflate(slop).contains(p)) return true;
    }
    if (point != null && (point! - p).distance <= slop * 2.5) return true;
    for (final s in ink) {
      for (var i = 0; i + 1 < s.length; i++) {
        if (_segDist(p, s[i], s[i + 1]) <= slop + width) return true;
      }
    }
    return false;
  }
}

double _segDist(Offset p, Offset a, Offset b) {
  final ab = b - a;
  final len2 = ab.dx * ab.dx + ab.dy * ab.dy;
  if (len2 == 0) return (p - a).distance;
  final t = (((p - a).dx * ab.dx + (p - a).dy * ab.dy) / len2).clamp(0.0, 1.0);
  return (p - (a + ab * t)).distance;
}

/// 把逐字（或逐段）的矩形合并成每行一个矩形：竖直方向重叠一半以上、水平方向挨着的算同一行。
/// 结果上下各留出行高的 [pad] 倍，高亮看起来盖住整行文字。
List<Rect> mergeLineRects(List<Rect> rects, {double pad = 0.12}) {
  final sorted = rects.where((r) => r.width > 0 && r.height > 0).toList()
    ..sort((a, b) => a.top.compareTo(b.top) != 0 ? a.top.compareTo(b.top) : a.left.compareTo(b.left));
  final lines = <Rect>[];
  for (final r in sorted) {
    final i = lines.lastIndexWhere((l) {
      final overlap = min(l.bottom, r.bottom) - max(l.top, r.top);
      final sameLine = overlap > 0.5 * min(l.height, r.height);
      final gap = r.left - l.right;
      return sameLine && gap < max(l.height, r.height) * 3 && r.right > l.left - l.height;
    });
    if (i >= 0) {
      lines[i] = lines[i].expandToInclude(r);
    } else {
      lines.add(r);
    }
  }
  return [for (final l in lines) Rect.fromLTRB(l.left, l.top - l.height * pad, l.right, l.bottom + l.height * pad)];
}

/// 页面上的矩形（显示坐标）→ 归一化。
Rect normalizeRect(Rect r, Size page) =>
    Rect.fromLTRB(r.left / page.width, r.top / page.height, r.right / page.width, r.bottom / page.height);

/// 归一化 → 画在 [pageRect]（页面在文档里的位置）上。
Rect denormalizeRect(Rect n, Rect pageRect) => Rect.fromLTRB(pageRect.left + n.left * pageRect.width,
    pageRect.top + n.top * pageRect.height, pageRect.left + n.right * pageRect.width, pageRect.top + n.bottom * pageRect.height);

Offset denormalizePoint(Offset n, Rect pageRect) => Offset(pageRect.left + n.dx * pageRect.width, pageRect.top + n.dy * pageRect.height);

/// 手写笔画抽稀：相邻两点至少隔 [minDist]（归一化），最多保留 [maxPoints] 个点（同步事件不能太大）。
List<Offset> simplifyStroke(List<Offset> pts, {double minDist = 0.002, int maxPoints = 600}) {
  if (pts.length <= 2) return pts;
  final out = <Offset>[pts.first];
  for (final p in pts.skip(1)) {
    if ((p - out.last).distance >= minDist) out.add(p);
  }
  if (out.last != pts.last) out.add(pts.last);
  if (out.length <= maxPoints) return out;
  final step = out.length / maxPoints;
  return [for (var i = 0; i < maxPoints - 1; i++) out[(i * step).floor()], out.last];
}

/// 新标注的 id（16 位，够用且短）。
String newAnnotId() => const Uuid().v4().replaceAll('-', '').substring(0, 16);

// ---------- 取选中文字所在的句子 ----------

const _abbr = {
  'al', 'fig', 'figs', 'eq', 'eqs', 'e.g', 'i.e', 'etc', 'vs', 'cf', 'sect', 'approx', 'no', 'ref', 'refs', 'tab', //
  'ca', 'resp', 'dr', 'prof', 'mr', 'ms', 'st', 'vol', 'pp', 'suppl', 'ext', 'eds', 'ed',
};

final _space = RegExp(r'\s');
final _sentenceStart = RegExp(r'[A-Z0-9"“(\[]');
final _wordChar = RegExp(r'[A-Za-z0-9.]');
final _initial = RegExp(r'^[A-Z]$');

/// [i] 处是不是句子结尾：.?! 后面跟空白再跟大写字母或数字（排除 et al.、Fig. 之类缩写和姓名首字母）。
bool _isBoundary(String t, int i) {
  final c = t[i];
  if (c != '.' && c != '?' && c != '!') return false;
  var j = i + 1;
  if (j >= t.length) return true;
  if (!_space.hasMatch(t[j])) return false;
  while (j < t.length && _space.hasMatch(t[j])) {
    j++;
  }
  if (j >= t.length) return true;
  if (!_sentenceStart.hasMatch(t[j])) return false;
  if (c == '.') {
    var k = i - 1;
    while (k >= 0 && _wordChar.hasMatch(t[k])) {
      k--;
    }
    final w = t.substring(k + 1, i);
    // 缩写（et al.、Fig. 3、e.g.）和姓名首字母（J. Smith）不是句末
    if (_abbr.contains(w.toLowerCase()) || _initial.hasMatch(w)) return false;
  }
  return true;
}

/// PDF 里抽出来的文字：断行连字符接回去，空白合并成一个空格。
String cleanPdfText(String s) => s
    .replaceAllMapped(RegExp(r'([a-z])-\s*[\r\n]+\s*([a-z])'), (m) => '${m[1]}${m[2]}')
    .replaceAll(RegExp(r'\s+'), ' ')
    .trim();

/// [text] 里 [start, end) 这段文字所在的整句（最多前后各 [maxLen] 个字符）。
String sentenceAround(String text, int start, int end, {int maxLen = 500}) {
  if (text.isEmpty) return '';
  start = start.clamp(0, text.length);
  end = end.clamp(start, text.length);
  var s = start;
  while (s > 0 && start - s < maxLen && !_isBoundary(text, s - 1)) {
    s--;
  }
  var e = end;
  while (e > start && _space.hasMatch(text[e - 1])) {
    e--;
  }
  // 选区本身以句号结尾：就到这里，不再往后吃一句
  if (!(e > start && _isBoundary(text, e - 1))) {
    while (e < text.length && e - end < maxLen) {
      if (_isBoundary(text, e)) {
        e++;
        break;
      }
      e++;
    }
  }
  return cleanPdfText(text.substring(s, e));
}
