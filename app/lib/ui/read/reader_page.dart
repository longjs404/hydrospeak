import 'dart:async';
import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path_provider/path_provider.dart';

import '../../app_state.dart';
import '../../core/util.dart';
import '../common.dart';
import 'lookup_sheets.dart';
import 'papers_page.dart';
import 'retell_page.dart';

/// 读原文：长按选词查释义；点一下段落选句子拆解、收藏、跟读；读完口头复述。
class ReaderPage extends StatefulWidget {
  const ReaderPage({super.key, required this.paper});

  final Map<String, dynamic> paper;

  @override
  State<ReaderPage> createState() => _ReaderPageState();
}

class _ReaderPageState extends State<ReaderPage> with PracticeTimer {
  Map<String, dynamic>? detail;
  List<Map<String, dynamic>> paras = [];
  String? error;
  final ScrollController scroll = ScrollController();
  int furthest = 0;
  Timer? _saveTimer;
  double fontSize = 17;
  late final AppState app = appOf(context, listen: false);

  int get id => asInt(widget.paper['id']);

  String get key => paperKeyOf(widget.paper);

  String get title => asStr(detail?['title'] ?? widget.paper['title']);

  @override
  String get practiceKind => 'read';

  @override
  String get practiceRef => key;

  @override
  void initState() {
    super.initState();
    scroll.addListener(_onScroll);
    WidgetsBinding.instance.addPostFrameCallback((_) => _load());
  }

  @override
  void dispose() {
    _saveTimer?.cancel();
    _saveProgress();
    scroll.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    final hub = app.hub();
    if (hub == null) {
      setState(() => error = '还没有设置 Hub');
      return;
    }
    try {
      final results = await Future.wait([hub.paper(id), hub.paperText(id)]);
      final text = results[1];
      if (asStr(text['status']) != 'ok') {
        throw Exception(asStr(text['status']) == 'no_text_layer' ? '这个 PDF 是扫描件，没有文字层，无法逐段阅读。可以点右上角打开 PDF。' : 'PDF 读取失败：${asStr(text['error'])}');
      }
      if (!mounted) return;
      final p = asList(text['paras']).map(asMap).toList();
      final prog = app.study.readingProgress()[key];
      setState(() {
        detail = results[0];
        paras = p;
        furthest = ((prog?['para_index'] as int?) ?? 0).clamp(0, p.isEmpty ? 0 : p.length - 1);
      });
      if (furthest > 3) {
        WidgetsBinding.instance.addPostFrameCallback((_) {
          if (scroll.hasClients) scroll.jumpTo(scroll.position.maxScrollExtent * furthest / paras.length);
        });
      }
    } on Exception catch (e) {
      if (mounted) setState(() => error = e.toString().replaceFirst('Exception: ', ''));
    } finally {
      hub.close();
    }
  }

  void _onScroll() {
    if (!scroll.hasClients || paras.isEmpty || scroll.position.maxScrollExtent <= 0) return;
    final frac = (scroll.offset + scroll.position.viewportDimension * 0.6) / (scroll.position.maxScrollExtent + scroll.position.viewportDimension);
    final idx = (frac * paras.length).floor().clamp(0, paras.length - 1);
    if (idx > furthest) {
      furthest = idx;
      _saveTimer?.cancel();
      _saveTimer = Timer(const Duration(seconds: 20), _saveProgress);
    }
  }

  int _savedIndex = -1;

  void _saveProgress() {
    if (paras.isEmpty || furthest == _savedIndex) return;
    _savedIndex = furthest;
    final idx = furthest, total = paras.length, study = app.study, k = key, t = title;
    scheduleMicrotask(() => study.saveReadingProgress(k, id, t, idx, total));
  }

  Map<String, dynamic> _source(int i) => {'paper_key': key, 'hub_id': id, 'title': title, 'para': i, 'page': paras[i]['page']};

  String _sentenceAround(String para, String selection) {
    for (final s in splitSentences(para)) {
      if (s.contains(selection)) return s;
    }
    return para.length > 400 ? para.substring(0, 400) : para;
  }

  Future<void> _pickSentence(int i) async {
    final sentences = splitSentences(asStr(paras[i]['text']));
    final pick = await showModalBottomSheet<String>(
      context: context,
      showDragHandle: true,
      isScrollControlled: true,
      builder: (ctx) => SafeArea(
        child: ListView(shrinkWrap: true, padding: const EdgeInsets.fromLTRB(12, 0, 12, 12), children: [
          const Padding(padding: EdgeInsets.all(8), child: Text('选一句：拆解、收藏或跟读')),
          for (final s in sentences) Card(child: ListTile(title: Text(s), onTap: () => Navigator.pop(ctx, s))),
        ]),
      ),
    );
    if (pick != null && mounted) await showSentenceSheet(context, pick, source: _source(i));
  }

  Future<void> _showNotes() async {
    final notes = asList(detail?['notes']).map(asMap).toList();
    final abstract = asStr(detail?['abstract']);
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (ctx) => DraggableScrollableSheet(
        expand: false,
        initialChildSize: 0.7,
        builder: (ctx, sc) => ListView(controller: sc, padding: const EdgeInsets.fromLTRB(20, 0, 20, 20), children: [
          Text(title, style: Theme.of(ctx).textTheme.titleMedium),
          if (abstract.isNotEmpty) ...[
            const SectionTitle('Abstract（EndNote）'),
            SelectableText(abstract),
            Row(children: [SpeakButton(abstract)]),
          ],
          if (notes.isEmpty) const Padding(padding: EdgeInsets.only(top: 12), child: Text('这篇没有 markdown.md 要点笔记。')),
          for (final n in notes) ...[
            SectionTitle(asStr(n['name'])),
            SelectableText(asStr(n['text'])),
          ],
        ]),
      ),
    );
  }

  Future<void> _openPdf() async {
    final hub = app.hub();
    if (hub == null) return;
    showMessage(context, '正在取 PDF…');
    try {
      final dir = await getTemporaryDirectory();
      final f = await hub.downloadPdf(id, File('${dir.path}/hydrospeak_pdf/paper_$id.pdf'));
      final err = await openLocalFile(f.path, mime: 'application/pdf');
      if (err != null && mounted) showMessage(context, err);
    } on Exception catch (e) {
      if (mounted) showMessage(context, '$e');
    }
  }

  Widget _contextMenu(BuildContext context, EditableTextState state, int i) {
    final value = state.textEditingValue;
    final sel = value.selection.textInside(value.text).trim();
    final para = asStr(paras[i]['text']);
    final words = sel.split(RegExp(r'\s+')).where((w) => w.isNotEmpty).length;
    return AdaptiveTextSelectionToolbar.buttonItems(
      anchors: state.contextMenuAnchors,
      buttonItems: [
        if (sel.isNotEmpty && words <= 5)
          ContextMenuButtonItem(
              label: '查词',
              onPressed: () {
                ContextMenuController.removeAny();
                showWordSheet(this.context, sel, _sentenceAround(para, sel), source: _source(i));
              }),
        if (sel.isNotEmpty)
          ContextMenuButtonItem(
              label: words > 5 ? '拆解' : '整句',
              onPressed: () {
                ContextMenuController.removeAny();
                showSentenceSheet(this.context, words > 5 ? sel : _sentenceAround(para, sel), source: _source(i));
              }),
        if (sel.isNotEmpty)
          ContextMenuButtonItem(
              label: '朗读',
              onPressed: () {
                ContextMenuController.removeAny();
                guarded(this.context, () => app.speak(sel));
              }),
        ...state.contextMenuButtonItems,
      ],
    );
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    return Scaffold(
      appBar: AppBar(
        title: Text(title, maxLines: 1, overflow: TextOverflow.ellipsis),
        actions: [
          IconButton(tooltip: '字号', icon: const Icon(Icons.format_size), onPressed: () => setState(() => fontSize = fontSize >= 21 ? 15 : fontSize + 2)),
          IconButton(tooltip: '要点笔记', icon: const Icon(Icons.notes), onPressed: detail == null ? null : _showNotes),
          IconButton(tooltip: '打开 PDF', icon: const Icon(Icons.picture_as_pdf_outlined), onPressed: _openPdf),
          IconButton(
            tooltip: '口头复述',
            icon: const Icon(Icons.record_voice_over),
            onPressed: detail == null
                ? null
                : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RetellPage(paper: detail!, paperKey: key))),
          ),
        ],
      ),
      body: error != null
          ? EmptyHint(icon: Icons.error_outline, text: error!, action: FilledButton(onPressed: _openPdf, child: const Text('打开 PDF')))
          : paras.isEmpty
              ? const Center(child: CircularProgressIndicator())
              : Scrollbar(
                  controller: scroll,
                  child: ListView.builder(
                    controller: scroll,
                    padding: const EdgeInsets.fromLTRB(18, 8, 18, 80),
                    itemCount: paras.length + 1,
                    itemBuilder: (ctx, i) {
                      if (i == paras.length) {
                        return Padding(
                          padding: const EdgeInsets.symmetric(vertical: 24),
                          child: FilledButton.icon(
                            onPressed: detail == null
                                ? null
                                : () => Navigator.of(context).push(MaterialPageRoute(builder: (_) => RetellPage(paper: detail!, paperKey: key))),
                            icon: const Icon(Icons.record_voice_over),
                            label: const Text('读完了：用英语复述这篇论文'),
                          ),
                        );
                      }
                      final p = paras[i];
                      final heading = p['kind'] == 'h';
                      return Padding(
                        padding: EdgeInsets.only(top: heading ? 18 : 6, bottom: 6),
                        child: GestureDetector(
                          onTap: heading ? null : () => _pickSentence(i),
                          child: SelectableText(
                            asStr(p['text']),
                            style: heading
                                ? theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700)
                                : TextStyle(fontSize: fontSize, height: 1.55),
                            contextMenuBuilder: (c, state) => _contextMenu(c, state, i),
                          ),
                        ),
                      );
                    },
                  ),
                ),
    );
  }
}
