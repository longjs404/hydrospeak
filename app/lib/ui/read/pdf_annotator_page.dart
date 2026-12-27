import 'dart:async';
import 'dart:io';
import 'dart:math';

import 'package:flutter/gestures.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';
import '../../services/storage.dart';
import 'package:pdfrx/pdfrx.dart';

import '../../app_state.dart';
import '../../core/pdf_annots.dart';
import '../../core/util.dart';
import '../../services/pdf_cache.dart';
import '../common.dart';
import 'lookup_sheets.dart';
import 'papers_page.dart' show paperKeyOf;

/// 工具：选文字（高亮、下划线、删除线、波浪线、批注、查词）、手写、便签。
enum PdfTool { select, ink, note }

/// 手写笔画粗细（占页宽的比例）：细、中、粗。
const inkWidths = [0.002, 0.0035, 0.006];

/// 选中的文字在一页上的部分。
class SelectionPiece {
  SelectionPiece({required this.page, required this.rects, required this.text, required this.sentence});

  final int page;

  /// 每行一个矩形（归一化）
  final List<Rect> rects;
  final String text;

  /// 所在的整句
  final String sentence;
}

/// 选中的文字 → 每页一段：逐字的位置合并成每行一个矩形，再按显示出来的页面归一化。
///
/// 合并在 PDF 自己的坐标里做（页面没转之前，文字是横着排的），合并好再转成显示出来的方向，
/// 旋转过的页面也是一行一个矩形。
List<SelectionPiece> selectionPieces(List<PdfPageTextRange> ranges, List<PdfPage> pages) {
  final out = <SelectionPiece>[];
  for (final r in ranges) {
    if (r.pageNumber < 1 || r.pageNumber > pages.length) continue;
    final page = pages[r.pageNumber - 1];
    final full = r.pageText.fullText;
    final chars = r.pageText.charRects;
    // PDF 坐标 y 向上；取负号变成 y 向下再合并
    final raw = <Rect>[
      for (var i = max(0, r.start); i < r.end && i < chars.length && i < full.length; i++)
        if (full[i].trim().isNotEmpty) Rect.fromLTRB(chars[i].left, -chars[i].top, chars[i].right, -chars[i].bottom),
    ];
    final lines = mergeLineRects(raw);
    if (lines.isEmpty) continue;
    final size = Size(page.width, page.height);
    out.add(SelectionPiece(
      page: r.pageNumber,
      rects: [for (final l in lines) normalizeRect(PdfRect(l.left, -l.top, l.right, -l.bottom).toRect(page: page), size)],
      text: cleanPdfText(r.text),
      sentence: sentenceAround(full, r.start, r.end),
    ));
  }
  return out;
}

/// 画一条标注。[pageRect] 是页面在画布上的位置（归一化坐标乘上它）。
void paintAnnot(Canvas canvas, Rect pageRect, PdfAnnot a, {bool selected = false}) {
  final color = annotColor(a.color);
  Rect box(Rect n) => denormalizeRect(n, pageRect);
  void fill(Rect r, double alpha) => canvas.drawRect(
      r,
      Paint()
        ..color = color.withValues(alpha: alpha)
        ..blendMode = BlendMode.multiply);
  void line(Offset p1, Offset p2, double w) => canvas.drawLine(
      p1,
      p2,
      Paint()
        ..color = color
        ..strokeWidth = w
        ..strokeCap = StrokeCap.round);

  switch (a.type) {
    case 'highlight':
      for (final n in a.rects) {
        fill(box(n), 0.42);
      }
    case 'underline':
      for (final n in a.rects) {
        final r = box(n);
        final w = max(0.8, r.height * 0.09);
        line(Offset(r.left, r.bottom - w), Offset(r.right, r.bottom - w), w);
      }
    case 'strike':
      for (final n in a.rects) {
        final r = box(n);
        line(Offset(r.left, r.center.dy), Offset(r.right, r.center.dy), max(0.8, r.height * 0.08));
      }
    case 'squiggly':
      for (final n in a.rects) {
        final r = box(n);
        final amp = max(0.7, r.height * 0.07), step = max(1.5, r.height * 0.18);
        final path = Path()..moveTo(r.left, r.bottom - amp);
        var x = r.left;
        var up = true;
        while (x < r.right) {
          x = min(r.right, x + step);
          path.lineTo(x, r.bottom - (up ? amp * 2 : amp * 0.2));
          up = !up;
        }
        canvas.drawPath(
            path,
            Paint()
              ..color = color
              ..style = PaintingStyle.stroke
              ..strokeWidth = max(0.7, r.height * 0.08));
      }
    case 'note':
      for (final n in a.rects) {
        fill(box(n), 0.3);
      }
      final at = a.point != null
          ? denormalizePoint(a.point!, pageRect)
          : a.rects.isNotEmpty
              ? box(a.rects.last).topRight
              : null;
      if (at != null) _paintNoteIcon(canvas, at, pageRect.width * (a.point != null ? 0.03 : 0.018), color);
    case 'ink':
      final paint = Paint()
        ..color = color
        ..style = PaintingStyle.stroke
        ..strokeWidth = max(0.5, a.width * pageRect.width)
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round;
      for (final s in a.ink) {
        if (s.isEmpty) continue;
        final path = Path();
        final p0 = denormalizePoint(s.first, pageRect);
        path.moveTo(p0.dx, p0.dy);
        if (s.length == 1) path.lineTo(p0.dx + 0.01, p0.dy);
        for (final p in s.skip(1)) {
          final q = denormalizePoint(p, pageRect);
          path.lineTo(q.dx, q.dy);
        }
        canvas.drawPath(path, paint);
      }
  }
  if (selected) {
    final b = denormalizeRect(a.bounds, pageRect).inflate(pageRect.width * 0.006);
    canvas.drawRRect(
        RRect.fromRectAndRadius(b, Radius.circular(pageRect.width * 0.004)),
        Paint()
          ..color = const Color(0xFF1E88E5)
          ..style = PaintingStyle.stroke
          ..strokeWidth = max(0.6, pageRect.width * 0.0025));
  }
}

/// 便签图标：带折角的小方块，[at] 是左上角。
void _paintNoteIcon(Canvas canvas, Offset at, double size, Color color) {
  final r = Rect.fromLTWH(at.dx, at.dy - (size * 0.2), size, size);
  final fold = size * 0.3;
  final body = Path()
    ..moveTo(r.left, r.top)
    ..lineTo(r.right, r.top)
    ..lineTo(r.right, r.bottom - fold)
    ..lineTo(r.right - fold, r.bottom)
    ..lineTo(r.left, r.bottom)
    ..close();
  canvas.drawPath(body, Paint()..color = color);
  canvas.drawPath(
      body,
      Paint()
        ..color = const Color(0x99000000)
        ..style = PaintingStyle.stroke
        ..strokeWidth = size * 0.05);
  final lines = Paint()
    ..color = const Color(0xAA000000)
    ..strokeWidth = size * 0.06;
  for (final k in [0.3, 0.5, 0.7]) {
    canvas.drawLine(Offset(r.left + size * 0.18, r.top + size * k), Offset(r.right - size * 0.25, r.top + size * k), lines);
  }
}

/// 在应用里看 PDF、做标注（电脑和手机都行）。标注先存在本机，联网后同步，Hub 写进 EndNote 关联的 PDF 原文件。
///
/// 显示的是 Hub 给的“去掉应用标注的副本”，应用自己画这些标注，所以不会画两遍；改了、删了也马上看得到。
class PdfAnnotatorPage extends StatefulWidget {
  const PdfAnnotatorPage({super.key, required this.paper, this.file, this.initialPage});

  /// 文献（至少有 id、title）
  final Map<String, dynamic> paper;

  /// 打开到哪一页（从论文原句跳过来时）；不给就回到上次看到的地方。
  final int? initialPage;

  /// 直接打开本机文件（测试用）；不给就经 Hub 取。
  final File? file;

  @override
  State<PdfAnnotatorPage> createState() => PdfAnnotatorPageState();
}

class PdfAnnotatorPageState extends State<PdfAnnotatorPage> with PracticeTimer {
  late final AppState app = appOf(context, listen: false);
  final controller = PdfViewerController();

  int get rid => asInt(widget.paper['id']);
  String get title => asStr(widget.paper['title'], 'PDF');
  Map<String, dynamic> get source => {'paper_key': paperKeyOf(widget.paper), 'hub_id': rid, 'title': title};

  @override
  String get practiceKind => 'read';

  @override
  String get practiceRef => paperKeyOf(widget.paper);

  File? file;
  bool loading = true;
  bool offline = false;
  String? error;
  bool ready = false;
  int page = 1;

  PdfTool tool = PdfTool.select;
  late String color = app.settings.local('pdf_color', annotColors.first);
  late String inkColor = app.settings.local('pdf_ink_color', annotColors.last);
  late double inkWidth = app.settings.local('pdf_ink_width', inkWidths[1]);
  bool hasSelection = false;

  List<PdfAnnot> annots = [];
  Map<int, List<PdfAnnot>> byPage = {};
  String? selectedId;
  String _signature = '';

  /// 撤销：(id, 改之前的数据；null 表示原来没有)
  final List<(String, Map<String, dynamic>?)> _undo = [];

  // 手写：正在画的这一笔（屏幕坐标和归一化坐标），这一组还没存的笔画
  final List<Offset> _live = [];
  final List<Offset> _liveNorm = [];
  int? _livePage;
  PdfAnnot? _session;
  Timer? _sessionTimer;
  final Map<int, Offset> _pointers = {};
  Offset? _focal;
  double? _span;

  // 同步状态
  int _lastChange = 0;
  int _seenSync = 0;
  Map<String, dynamic> hubStatus = {};
  bool syncing = false;

  @override
  void initState() {
    super.initState();
    _reload();
    app.addListener(_onApp);
    unawaited(_load());
  }

  @override
  void dispose() {
    _sessionTimer?.cancel();
    app.removeListener(_onApp);
    // 还没存的手写、看到第几页：推迟到当前帧结束再存（dispose 期间组件树锁定，存了会触发别的页面重建）
    final s = _session;
    _session = null;
    final r = rid, p = page, wasReady = ready;
    final docs = app.docs, settings = app.settings;
    scheduleMicrotask(() {
      if (s != null && s.ink.isNotEmpty) {
        docs.put(annotColl, s.id, PdfAnnot(
            id: s.id, rid: s.rid, page: s.page, type: 'ink', color: s.color, ink: s.ink, width: s.width,
            ts: DateTime.now().millisecondsSinceEpoch).toJson());
      }
      if (wasReady) settings.setLocal('pdf_page_$r', p);
    });
    super.dispose();
  }

  Future<void> _load() async {
    setState(() {
      loading = true;
      error = null;
    });
    try {
      if (widget.file != null) {
        file = widget.file;
      } else {
        final dir = Directory('${(await studyDirectory()).path}/pdf');
        final r = await PdfCache(dir).fetch(app.hub(), rid);
        file = r.file;
        offline = r.offline;
        if (r.warning != null && mounted) showMessage(context, '用的是本机存的 PDF：${r.warning}');
        unawaited(_refreshStatus());
      }
    } on Exception catch (e) {
      error = '$e';
    }
    if (mounted) setState(() => loading = false);
  }

  // ---------- 标注数据 ----------

  void _onApp() {
    _reload();
    if (app.sync.lastOk != _seenSync) {
      _seenSync = app.sync.lastOk;
      unawaited(_refreshStatus());
    }
  }

  void _reload() {
    final list = [
      for (final (id, d, _) in app.docs.all(annotColl))
        if (asInt(d['rid']) == rid) PdfAnnot.fromJson(id, d),
    ]..sort((a, b) => a.page != b.page ? a.page.compareTo(b.page) : a.bounds.top.compareTo(b.bounds.top));
    final sig = [for (final a in list) '${a.id}:${a.ts}:${a.type}:${a.color}:${a.note.hashCode}'].join(',');
    if (sig == _signature) return;
    _signature = sig;
    annots = list;
    byPage = {};
    for (final a in list) {
      byPage.putIfAbsent(a.page, () => []).add(a);
    }
    if (selectedId != null && !list.any((a) => a.id == selectedId)) selectedId = null;
    if (mounted) setState(() {});
    if (ready) controller.invalidate();
  }

  void _put(PdfAnnot a, {bool undoable = true}) {
    if (undoable) _undo.add((a.id, app.docs.get(annotColl, a.id)));
    app.docs.put(annotColl, a.id, a.toJson());
    _lastChange = DateTime.now().millisecondsSinceEpoch;
    practiceItems++;
    _reload();
  }

  void _delete(String id) {
    final before = app.docs.get(annotColl, id);
    if (before == null) return;
    _undo.add((id, before));
    app.docs.delete(annotColl, id);
    _lastChange = DateTime.now().millisecondsSinceEpoch;
    if (selectedId == id) selectedId = null;
    _reload();
  }

  void undo() {
    if (_session != null && _session!.ink.isNotEmpty) {
      // 还没存的手写：去掉最后一笔
      final s = _session!;
      _session = s.ink.length == 1
          ? null
          : PdfAnnot(id: s.id, rid: s.rid, page: s.page, type: 'ink', color: s.color, ink: s.ink.sublist(0, s.ink.length - 1), width: s.width);
      controller.invalidate();
      setState(() {});
      return;
    }
    if (_undo.isEmpty) {
      showMessage(context, '没有可以撤销的操作');
      return;
    }
    final (id, before) = _undo.removeLast();
    if (before == null) {
      app.docs.delete(annotColl, id);
    } else {
      app.docs.put(annotColl, id, before);
    }
    _lastChange = DateTime.now().millisecondsSinceEpoch;
    _reload();
  }

  // ---------- 坐标 ----------

  /// 页面上一个归一化的点在屏幕上的位置（测试用）。
  @visibleForTesting
  Offset? globalOf(int pageNumber, Offset norm) {
    final r = _pageRect(pageNumber);
    return r == null ? null : controller.documentToGlobal(denormalizePoint(norm, r));
  }

  @visibleForTesting
  PdfViewerController get viewerController => controller;

  /// 文档坐标落在哪一页：(页码, 页面矩形)。
  (int, Rect)? _pageAt(Offset doc) {
    if (!controller.isReady) return null;
    final layouts = controller.layout.pageLayouts;
    for (var i = 0; i < layouts.length; i++) {
      if (layouts[i].contains(doc)) return (i + 1, layouts[i]);
    }
    return null;
  }

  Rect? _pageRect(int pageNumber) {
    if (!controller.isReady) return null;
    final layouts = controller.layout.pageLayouts;
    return pageNumber >= 1 && pageNumber <= layouts.length ? layouts[pageNumber - 1] : null;
  }

  static Offset _norm(Offset doc, Rect pageRect) => Offset(
        ((doc.dx - pageRect.left) / pageRect.width).clamp(0.0, 1.0),
        ((doc.dy - pageRect.top) / pageRect.height).clamp(0.0, 1.0),
      );

  // ---------- 画出来 ----------

  void _paintAnnots(Canvas canvas, Rect pageRect, PdfPage p) {
    for (final a in byPage[p.pageNumber] ?? const <PdfAnnot>[]) {
      paintAnnot(canvas, pageRect, a, selected: a.id == selectedId);
    }
    final s = _session;
    if (s != null && s.page == p.pageNumber) paintAnnot(canvas, pageRect, s);
  }

  // ---------- 点按 ----------

  bool _onTap(BuildContext context, PdfViewerController c, PdfViewerGeneralTapHandlerDetails d) {
    if (d.type != PdfViewerGeneralTapType.tap && d.type != PdfViewerGeneralTapType.secondaryTap) return false;
    final hit = _pageAt(d.documentPosition);
    if (hit == null) return false;
    final (pageNumber, rect) = hit;
    final p = _norm(d.documentPosition, rect);
    if (tool == PdfTool.note) {
      unawaited(_addStickyNote(pageNumber, p));
      return true;
    }
    if (tool != PdfTool.select || d.tapOn == PdfViewerPart.selectedText) return false;
    final list = byPage[pageNumber] ?? const <PdfAnnot>[];
    for (final a in list.reversed) {
      if (a.hit(p)) {
        setState(() => selectedId = a.id);
        controller.invalidate();
        unawaited(_editAnnot(a));
        return true;
      }
    }
    if (selectedId != null) {
      setState(() => selectedId = null);
      controller.invalidate();
    }
    return false;
  }

  Future<void> _addStickyNote(int pageNumber, Offset p) async {
    final text = await _askNote('');
    if (text == null || !mounted) return;
    _put(PdfAnnot(
        id: newAnnotId(), rid: rid, page: pageNumber, type: 'note', color: color, point: p, note: text, ts: DateTime.now().millisecondsSinceEpoch));
    setState(() => tool = PdfTool.select);
  }

  Future<String?> _askNote(String initial) async {
    final c = TextEditingController(text: initial);
    final r = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('批注'),
        content: TextField(
          controller: c,
          autofocus: true,
          minLines: 2,
          maxLines: 6,
          decoration: const InputDecoration(hintText: '写点什么（中英文都行）', border: OutlineInputBorder()),
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('取消')),
          FilledButton(onPressed: () => Navigator.pop(ctx, c.text.trim()), child: const Text('保存')),
        ],
      ),
    );
    return r;
  }

  // ---------- 选中文字 ----------

  Future<List<SelectionPiece>> _selection() async {
    final ranges = await controller.textSelectionDelegate.getSelectedTextRanges();
    return selectionPieces(ranges, controller.pages);
  }

  Future<void> annotateSelection(String type, {String? withColor, bool askNote = false}) async {
    final pieces = await _selection();
    if (!mounted) return;
    if (pieces.isEmpty) {
      showMessage(context, '取不到这段文字的位置（可能是扫描件）。可以用手写或便签。');
      return;
    }
    var note = '';
    if (askNote) {
      final n = await _askNote('');
      if (n == null || !mounted) return;
      note = n;
    }
    if (withColor != null && withColor != color) {
      color = withColor;
      app.settings.setLocal('pdf_color', withColor);
    }
    final now = DateTime.now().millisecondsSinceEpoch;
    for (final p in pieces) {
      _put(PdfAnnot(
          id: newAnnotId(), rid: rid, page: p.page, type: type, color: withColor ?? color, rects: p.rects, text: p.text, note: note, ts: now));
    }
    await controller.textSelectionDelegate.clearTextSelection();
  }

  Future<void> _lookupSelection() async {
    final pieces = await _selection();
    if (!mounted || pieces.isEmpty) return;
    final text = pieces.map((p) => p.text).join(' ').trim();
    final words = text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    if (words <= 3 && text.length <= 40) {
      final word = text.replaceAll(RegExp(r'^[^A-Za-z]+|[^A-Za-z]+$'), '');
      await showWordSheet(context, word.isEmpty ? text : word, pieces.first.sentence, source: {...source, 'page': pieces.first.page});
    } else {
      await showSentenceSheet(context, words > 6 ? text : pieces.first.sentence, source: {...source, 'page': pieces.first.page});
    }
  }

  Future<void> _speakSelection() async {
    final text = cleanPdfText(await controller.textSelectionDelegate.getSelectedText());
    if (text.isNotEmpty) await app.speak(text.length > 1200 ? text.substring(0, 1200) : text);
  }

  Future<void> _copySelection() async {
    final ok = await controller.textSelectionDelegate.copyTextSelection();
    if (mounted) showMessage(context, ok ? '已复制' : '这个 PDF 不允许复制文字');
  }

  // ---------- 编辑一条标注 ----------

  Future<void> _editAnnot(PdfAnnot a) async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => _AnnotSheet(
        annot: a,
        onChange: (next) => _put(next),
        onDelete: () {
          _delete(a.id);
          Navigator.pop(ctx);
        },
        onEditNote: () async {
          final n = await _askNote(a.note);
          if (n == null) return null;
          final next = (annots.where((x) => x.id == a.id).firstOrNull ?? a).copyWith(note: n);
          _put(next);
          return next;
        },
        onLookup: a.text.isEmpty
            ? null
            : () {
                Navigator.pop(ctx);
                final words = a.text.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
                final src = {...source, 'page': a.page};
                if (words <= 3 && a.text.length <= 40) {
                  showWordSheet(context, a.text.replaceAll(RegExp(r'^[^A-Za-z]+|[^A-Za-z]+$'), ''), a.text, source: src);
                } else {
                  showSentenceSheet(context, a.text, source: src);
                }
              },
        onSpeak: a.text.isEmpty && a.note.isEmpty ? null : () => app.speak(a.text.isNotEmpty ? a.text : a.note),
      ),
    );
    if (mounted && selectedId == a.id) {
      setState(() => selectedId = null);
      controller.invalidate();
    }
  }

  // ---------- 手写 ----------

  void _setTool(PdfTool t) {
    _commitInk();
    if (t != PdfTool.select && hasSelection) unawaited(controller.textSelectionDelegate.clearTextSelection());
    setState(() {
      tool = t;
      selectedId = null;
    });
    if (ready) controller.invalidate();
  }

  void _inkDown(PointerDownEvent e) {
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length == 1) {
      _live.clear();
      _liveNorm.clear();
      _livePage = null;
      _addLivePoint(e);
    } else {
      // 两根手指：取消这一笔，改成移动、缩放
      _live.clear();
      _liveNorm.clear();
      _focal = _focalPoint();
      _span = _spanOf();
      setState(() {});
    }
  }

  void _inkMove(PointerMoveEvent e) {
    if (!_pointers.containsKey(e.pointer)) return;
    _pointers[e.pointer] = e.localPosition;
    if (_pointers.length >= 2) {
      final f1 = _focalPoint(), s1 = _spanOf();
      final f0 = _focal ?? f1, s0 = _span ?? s1;
      final scale = s0 > 0 && s1 > 0 ? (s1 / s0).clamp(0.5, 2.0) : 1.0;
      controller.value = (Matrix4.identity()
            ..translateByDouble(f1.dx, f1.dy, 0, 1)
            ..scaleByDouble(scale, scale, 1, 1)
            ..translateByDouble(-f0.dx, -f0.dy, 0, 1))
          .multiplied(controller.value);
      _focal = f1;
      _span = s1;
      return;
    }
    _addLivePoint(e);
  }

  void _inkUp(PointerEvent e) {
    final wasDrawing = _pointers.length == 1 && _liveNorm.isNotEmpty;
    _pointers.remove(e.pointer);
    if (_pointers.length < 2) {
      _focal = null;
      _span = null;
    }
    if (wasDrawing && e is PointerUpEvent) _finishStroke();
    if (_pointers.isEmpty) {
      _live.clear();
      _liveNorm.clear();
      setState(() {});
    }
  }

  void _inkScroll(PointerSignalEvent e) {
    if (e is PointerScrollEvent) {
      controller.value = Matrix4.translationValues(-e.scrollDelta.dx, -e.scrollDelta.dy, 0).multiplied(controller.value);
    }
  }

  Offset _focalPoint() {
    var x = 0.0, y = 0.0;
    for (final p in _pointers.values) {
      x += p.dx;
      y += p.dy;
    }
    return Offset(x / _pointers.length, y / _pointers.length);
  }

  double _spanOf() {
    final f = _focalPoint();
    var d = 0.0;
    for (final p in _pointers.values) {
      d += (p - f).distance;
    }
    return d / _pointers.length;
  }

  void _addLivePoint(PointerEvent e) {
    final doc = controller.globalToDocument(e.position);
    if (doc == null) return;
    if (_livePage == null) {
      final hit = _pageAt(doc);
      if (hit == null) return; // 从页面外开始画的不算
      _livePage = hit.$1;
    }
    final rect = _pageRect(_livePage!);
    if (rect == null) return;
    _live.add(e.localPosition);
    _liveNorm.add(_norm(doc, rect));
    setState(() {});
  }

  void _finishStroke() {
    final pageNumber = _livePage;
    if (pageNumber == null || _liveNorm.isEmpty) return;
    final stroke = simplifyStroke(List.of(_liveNorm));
    final s = _session;
    final points = s == null ? 0 : s.ink.fold<int>(0, (n, x) => n + x.length);
    if (s != null && s.page == pageNumber && s.color == inkColor && s.width == inkWidth && points + stroke.length <= 2500) {
      _session = PdfAnnot(id: s.id, rid: rid, page: s.page, type: 'ink', color: s.color, ink: [...s.ink, stroke], width: s.width);
    } else {
      _commitInk();
      _session = PdfAnnot(id: newAnnotId(), rid: rid, page: pageNumber, type: 'ink', color: inkColor, ink: [stroke], width: inkWidth);
    }
    _sessionTimer?.cancel();
    _sessionTimer = Timer(const Duration(seconds: 3), _commitInk);
    controller.invalidate();
  }

  /// 把这一组手写存下来（停笔 3 秒、换工具、离开页面时）。
  void _commitInk() {
    _sessionTimer?.cancel();
    final s = _session;
    _session = null;
    if (s == null || s.ink.isEmpty) return;
    final saved = PdfAnnot(
        id: s.id, rid: s.rid, page: s.page, type: 'ink', color: s.color, ink: s.ink, width: s.width, ts: DateTime.now().millisecondsSinceEpoch);
    _undo.add((saved.id, null));
    app.docs.put(annotColl, saved.id, saved.toJson());
    _lastChange = DateTime.now().millisecondsSinceEpoch;
    practiceItems++;
    if (mounted) _reload();
  }

  // ---------- 同步 ----------

  bool get unsynced => _lastChange > app.sync.lastOk || _session != null;

  Future<void> _refreshStatus() async {
    final hub = app.hub();
    if (hub == null || widget.file != null) return;
    try {
      final s = await hub.paperAnnotStatus(rid);
      if (mounted) setState(() => hubStatus = s);
    } on Exception {
      // 状态取不到不要紧
    }
  }

  Future<void> syncNow() async {
    _commitInk();
    if (!app.sync.configured) {
      showMessage(context, '还没设置 Hub：标注先存在本机，设置好后会自动同步。');
      return;
    }
    setState(() => syncing = true);
    final ok = await app.sync.syncNow();
    if (ok) {
      try {
        await app.hub()?.applyAnnots();
      } on Exception {
        // 写不进去的原因在状态里
      }
    }
    await _refreshStatus();
    if (!mounted) return;
    setState(() => syncing = false);
    final err = asStr(hubStatus['error']);
    showMessage(
        context,
        !ok
            ? '同步没成功：${app.sync.message}'
            : err.isNotEmpty
                ? '已同步，但还没写进 PDF 原文件：$err'
                : asInt(hubStatus['pending']) > 0
                    ? '已同步，Hub 稍后写进 PDF 原文件'
                    : '已同步，标注都已写进 PDF 原文件');
  }

  Future<void> _openExternal() async {
    _commitInk();
    final hub = app.hub();
    await guarded(context, () async {
      var f = file;
      if (hub != null) {
        final dir = await getTemporaryDirectory();
        f = await hub.downloadPdf(rid, File('${dir.path}/hydrospeak_pdf/paper_$rid.pdf'));
      }
      if (f == null) return;
      final err = await openLocalFile(f.path, mime: 'application/pdf');
      if (err != null && mounted) showMessage(context, err);
    });
  }

  // ---------- 列表 ----------

  Future<void> _showList() async {
    _commitInk();
    final picked = await showModalBottomSheet<PdfAnnot>(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.6,
        maxChildSize: 0.92,
        builder: (ctx, scroll) => annots.isEmpty
            ? const EmptyHint(icon: Icons.bookmark_border, text: '这篇还没有标注。选中文字就能高亮、划线、写批注；也可以手写和贴便签。')
            : ListView(controller: scroll, children: [
                Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 8),
                  child: Text('本篇标注 ${annots.length} 条', style: Theme.of(ctx).textTheme.titleMedium),
                ),
                for (final a in annots)
                  ListTile(
                    leading: CircleAvatar(
                      radius: 14,
                      backgroundColor: annotColor(a.color),
                      child: Icon(_typeIcon(a.type), size: 16, color: Colors.black87),
                    ),
                    title: Text(
                      a.text.isNotEmpty ? a.text : (a.note.isNotEmpty ? a.note : annotTypeNames[a.type] ?? ''),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                    subtitle: Text([
                      '第 ${a.page} 页 · ${annotTypeNames[a.type] ?? a.type}',
                      if (a.note.isNotEmpty && a.text.isNotEmpty) a.note,
                    ].join(' · '), maxLines: 2, overflow: TextOverflow.ellipsis),
                    onTap: () => Navigator.pop(ctx, a),
                    trailing: IconButton(
                      tooltip: '删除',
                      icon: const Icon(Icons.delete_outline),
                      onPressed: () {
                        _delete(a.id);
                        Navigator.pop(ctx);
                      },
                    ),
                  ),
              ]),
      ),
    );
    if (picked != null && mounted) {
      setState(() => selectedId = picked.id);
      await controller.goToPage(pageNumber: picked.page, anchor: PdfPageAnchor.top);
      controller.invalidate();
    }
  }

  static IconData _typeIcon(String t) => switch (t) {
        'highlight' => Icons.border_color,
        'underline' => Icons.format_underlined,
        'strike' => Icons.format_strikethrough,
        'squiggly' => Icons.waves,
        'note' => Icons.sticky_note_2_outlined,
        _ => Icons.draw_outlined,
      };

  // ---------- 界面 ----------

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final pending = asInt(hubStatus['pending']);
    final hubError = asStr(hubStatus['error']);
    return CallbackShortcuts(
      bindings: {
        const SingleActivator(LogicalKeyboardKey.keyZ, control: true): undo,
        const SingleActivator(LogicalKeyboardKey.escape): () => _setTool(PdfTool.select),
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          appBar: AppBar(
            title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
            actions: [
              IconButton(
                tooltip: unsynced ? '有标注还没同步：点这里立即同步' : '同步标注',
                onPressed: syncing ? null : syncNow,
                icon: syncing
                    ? const SizedBox(width: 20, height: 20, child: CircularProgressIndicator(strokeWidth: 2))
                    : Icon(
                        hubError.isNotEmpty
                            ? Icons.sync_problem
                            : unsynced || pending > 0
                                ? Icons.cloud_upload_outlined
                                : Icons.cloud_done_outlined,
                        color: hubError.isNotEmpty ? scheme.error : null,
                      ),
              ),
              IconButton(
                tooltip: '本篇标注',
                onPressed: _showList,
                icon: Badge(
                  isLabelVisible: annots.isNotEmpty,
                  label: Text('${annots.length}'),
                  child: const Icon(Icons.list_alt),
                ),
              ),
              PopupMenuButton<String>(
                onSelected: (v) {
                  if (v == 'open') unawaited(_openExternal());
                },
                itemBuilder: (_) => const [
                  PopupMenuItem(value: 'open', child: Text('用其它应用打开（含已写入的标注）')),
                ],
              ),
            ],
          ),
          body: Column(children: [
            if (!loading && error == null) _statusBar(context, pending, hubError),
            Expanded(child: _body(context)),
            if (!loading && error == null) SafeArea(top: false, child: hasSelection && tool == PdfTool.select ? _selectionBar(context) : _toolBar(context)),
          ]),
        ),
      ),
    );
  }

  Widget _statusBar(BuildContext context, int pending, String hubError) {
    final scheme = Theme.of(context).colorScheme;
    String? text;
    var isError = false;
    if (hubError.isNotEmpty) {
      text = '标注还没写进 PDF 原文件：$hubError';
      isError = true;
    } else if (offline) {
      text = '离线：用的是本机存的 PDF。标注先存在本机，联网后同步。';
    } else if (!app.sync.configured) {
      text = '还没设置 Hub：标注先存在本机，设置好后同步、写进 PDF 原文件。';
    } else if (pending > 0) {
      text = '$pending 条标注等 Hub 写进 PDF 原文件';
    }
    if (text == null) return const SizedBox.shrink();
    return Material(
      color: isError ? scheme.errorContainer : scheme.secondaryContainer,
      child: InkWell(
        onTap: syncing ? null : syncNow,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
          child: Row(children: [
            Icon(isError ? Icons.info_outline : Icons.cloud_queue, size: 18),
            const SizedBox(width: 8),
            Expanded(child: Text(text, style: Theme.of(context).textTheme.bodySmall, maxLines: 3, overflow: TextOverflow.ellipsis)),
            if (isError || pending > 0) const Text('重试', style: TextStyle(fontWeight: FontWeight.w600)),
          ]),
        ),
      ),
    );
  }

  Widget _body(BuildContext context) {
    if (loading) return const Center(child: CircularProgressIndicator());
    if (error != null || file == null) {
      return EmptyHint(
        icon: Icons.error_outline,
        text: error ?? '没取到 PDF',
        action: FilledButton(onPressed: _load, child: const Text('重试')),
      );
    }
    final viewer = PdfViewer.file(
      file!.path,
      controller: controller,
      initialPageNumber: widget.initialPage ?? app.settings.local('pdf_page_$rid', 1),
      params: PdfViewerParams(
        backgroundColor: Theme.of(context).colorScheme.surfaceContainerHighest,
        textSelectionParams: PdfTextSelectionParams(
          enabled: tool == PdfTool.select,
          onTextSelectionChange: (sel) {
            if (sel.hasSelectedText != hasSelection && mounted) setState(() => hasSelection = sel.hasSelectedText);
          },
        ),
        buildContextMenu: (_, _) => null, // 用下面的工具条
        pagePaintCallbacks: [_paintAnnots],
        onGeneralTap: _onTap,
        onViewerReady: (_, _) {
          if (mounted) setState(() => ready = true);
        },
        onPageChanged: (n) {
          if (n != null && n != page && mounted) setState(() => page = n);
        },
      ),
    );
    if (tool != PdfTool.ink) return viewer;
    final zoomedWidth = (_pageRect(_livePage ?? page)?.width ?? 600) * (ready ? controller.currentZoom : 1);
    return Stack(children: [
      Positioned.fill(child: viewer),
      Positioned.fill(
        child: Listener(
          behavior: HitTestBehavior.opaque,
          onPointerDown: _inkDown,
          onPointerMove: _inkMove,
          onPointerUp: _inkUp,
          onPointerCancel: _inkUp,
          onPointerSignal: _inkScroll,
          child: CustomPaint(
            painter: _LiveInkPainter(List.of(_live), annotColor(inkColor), max(1.0, inkWidth * zoomedWidth)),
          ),
        ),
      ),
    ]);
  }

  Widget _colorDot(String c, {required bool selected, required VoidCallback onTap, String? tooltip}) => Tooltip(
        message: tooltip ?? '',
        child: InkWell(
          customBorder: const CircleBorder(),
          onTap: onTap,
          child: Padding(
            padding: const EdgeInsets.all(5),
            child: Container(
              width: 26,
              height: 26,
              decoration: BoxDecoration(
                color: annotColor(c),
                shape: BoxShape.circle,
                border: Border.all(
                    color: selected ? Theme.of(context).colorScheme.onSurface : Colors.black26, width: selected ? 3 : 1),
              ),
            ),
          ),
        ),
      );

  /// 选中文字后：颜色（直接高亮）、划线、批注、查词、朗读、复制。
  Widget _selectionBar(BuildContext context) => Material(
        elevation: 6,
        color: Theme.of(context).colorScheme.surfaceContainer,
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
          child: Wrap(
            alignment: WrapAlignment.center,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              for (final c in annotColors)
                _colorDot(c, selected: c == color, tooltip: '高亮', onTap: () => annotateSelection('highlight', withColor: c)),
              IconButton(tooltip: '下划线', icon: const Icon(Icons.format_underlined), onPressed: () => annotateSelection('underline')),
              IconButton(tooltip: '删除线', icon: const Icon(Icons.format_strikethrough), onPressed: () => annotateSelection('strike')),
              IconButton(tooltip: '波浪线', icon: const Icon(Icons.waves), onPressed: () => annotateSelection('squiggly')),
              IconButton(
                  tooltip: '批注', icon: const Icon(Icons.rate_review_outlined), onPressed: () => annotateSelection('note', askNote: true)),
              IconButton(tooltip: '查词 / 析句', icon: const Icon(Icons.translate), onPressed: _lookupSelection),
              IconButton(tooltip: '朗读', icon: const Icon(Icons.volume_up_outlined), onPressed: _speakSelection),
              IconButton(tooltip: '复制', icon: const Icon(Icons.copy), onPressed: _copySelection),
            ],
          ),
        ),
      );

  /// 没选中文字时：工具（选文字、手写、便签）、颜色、粗细、撤销、页码。
  Widget _toolBar(BuildContext context) {
    final isInk = tool == PdfTool.ink;
    final current = isInk ? inkColor : color;
    final total = ready ? controller.pages.length : 0;
    return Material(
      elevation: 3,
      color: Theme.of(context).colorScheme.surfaceContainer,
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
        child: Wrap(
          alignment: WrapAlignment.center,
          crossAxisAlignment: WrapCrossAlignment.center,
          spacing: 4,
          children: [
            SegmentedButton<PdfTool>(
              showSelectedIcon: false,
              segments: const [
                ButtonSegment(value: PdfTool.select, icon: Icon(Icons.text_fields), tooltip: '选文字：高亮、划线、批注、查词'),
                ButtonSegment(value: PdfTool.ink, icon: Icon(Icons.draw_outlined), tooltip: '手写（两指移动、缩放）'),
                ButtonSegment(value: PdfTool.note, icon: Icon(Icons.sticky_note_2_outlined), tooltip: '便签：点页面上要贴的位置'),
              ],
              selected: {tool},
              onSelectionChanged: (s) => _setTool(s.first),
            ),
            if (tool != PdfTool.select)
              for (final c in annotColors)
                _colorDot(c, selected: c == current, onTap: () {
                  setState(() => isInk ? inkColor = c : color = c);
                  app.settings.setLocal(isInk ? 'pdf_ink_color' : 'pdf_color', c);
                }),
            if (isInk)
              for (final (i, w) in inkWidths.indexed)
                IconButton(
                  tooltip: ['细', '中', '粗'][i],
                  isSelected: w == inkWidth,
                  onPressed: () {
                    _commitInk();
                    setState(() => inkWidth = w);
                    app.settings.setLocal('pdf_ink_width', w);
                  },
                  icon: Icon(Icons.circle, size: 8.0 + i * 5),
                ),
            IconButton(tooltip: '撤销（Ctrl+Z）', icon: const Icon(Icons.undo), onPressed: undo),
            if (total > 0) Text('$page / $total', style: Theme.of(context).textTheme.labelMedium),
          ],
        ),
      ),
    );
  }
}

class _LiveInkPainter extends CustomPainter {
  _LiveInkPainter(this.points, this.color, this.width);

  final List<Offset> points;
  final Color color;
  final double width;

  @override
  void paint(Canvas canvas, Size size) {
    if (points.isEmpty) return;
    final path = Path()..moveTo(points.first.dx, points.first.dy);
    for (final p in points.skip(1)) {
      path.lineTo(p.dx, p.dy);
    }
    canvas.drawPath(
        path,
        Paint()
          ..color = color
          ..style = PaintingStyle.stroke
          ..strokeWidth = width
          ..strokeCap = StrokeCap.round
          ..strokeJoin = StrokeJoin.round);
  }

  @override
  bool shouldRepaint(_LiveInkPainter old) => old.points.length != points.length || old.color != color || old.width != width;
}

/// 点开一条标注：换颜色、换样式、改批注、删除、查词、朗读。
class _AnnotSheet extends StatefulWidget {
  const _AnnotSheet({
    required this.annot,
    required this.onChange,
    required this.onDelete,
    required this.onEditNote,
    this.onLookup,
    this.onSpeak,
  });

  final PdfAnnot annot;
  final void Function(PdfAnnot) onChange;
  final VoidCallback onDelete;
  final Future<PdfAnnot?> Function() onEditNote;
  final VoidCallback? onLookup;
  final VoidCallback? onSpeak;

  @override
  State<_AnnotSheet> createState() => _AnnotSheetState();
}

class _AnnotSheetState extends State<_AnnotSheet> {
  late PdfAnnot a = widget.annot;

  void _change(PdfAnnot next) {
    widget.onChange(next);
    setState(() => a = next);
  }

  @override
  Widget build(BuildContext context) {
    final textual = a.rects.isNotEmpty;
    return SafeArea(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
        child: Column(mainAxisSize: MainAxisSize.min, crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('第 ${a.page} 页 · ${annotTypeNames[a.type] ?? a.type}', style: Theme.of(context).textTheme.titleMedium),
          if (a.text.isNotEmpty) ...[
            const SizedBox(height: 8),
            Text('“${a.text}”', maxLines: 6, overflow: TextOverflow.ellipsis),
          ],
          if (a.note.isNotEmpty) ...[
            const SizedBox(height: 8),
            Container(
              width: double.infinity,
              padding: const EdgeInsets.all(10),
              decoration: BoxDecoration(color: annotColor(a.color).withValues(alpha: 0.25), borderRadius: BorderRadius.circular(8)),
              child: SelectableText(a.note),
            ),
          ],
          const SizedBox(height: 12),
          Wrap(spacing: 4, children: [
            for (final c in annotColors)
              InkWell(
                customBorder: const CircleBorder(),
                onTap: () => _change(a.copyWith(color: c)),
                child: Padding(
                  padding: const EdgeInsets.all(4),
                  child: CircleAvatar(
                    radius: 14,
                    backgroundColor: annotColor(c),
                    child: c == a.color ? const Icon(Icons.check, size: 16, color: Colors.black87) : null,
                  ),
                ),
              ),
          ]),
          if (textual) ...[
            const SizedBox(height: 8),
            Wrap(spacing: 6, runSpacing: 6, children: [
              for (final t in const ['highlight', 'underline', 'strike', 'squiggly', 'note'])
                ChoiceChip(
                  label: Text(annotTypeNames[t]!),
                  selected: a.type == t,
                  onSelected: (_) => _change(a.copyWith(type: t)),
                ),
            ]),
          ],
          const SizedBox(height: 8),
          Wrap(spacing: 4, runSpacing: 4, children: [
            if (a.type != 'ink')
              TextButton.icon(
                icon: const Icon(Icons.edit_note),
                label: Text(a.note.isEmpty ? '写批注' : '改批注'),
                onPressed: () async {
                  final next = await widget.onEditNote();
                  if (next != null && mounted) setState(() => a = next);
                },
              ),
            if (widget.onLookup != null) TextButton.icon(icon: const Icon(Icons.translate), label: const Text('查词 / 析句'), onPressed: widget.onLookup),
            if (widget.onSpeak != null)
              TextButton.icon(icon: const Icon(Icons.volume_up_outlined), label: const Text('朗读'), onPressed: widget.onSpeak),
            TextButton.icon(
              icon: Icon(Icons.delete_outline, color: Theme.of(context).colorScheme.error),
              label: Text('删除', style: TextStyle(color: Theme.of(context).colorScheme.error)),
              onPressed: widget.onDelete,
            ),
          ]),
        ]),
      ),
    );
  }
}
