import 'dart:async';

import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../../app_state.dart';
import '../../core/numbers.dart';
import '../../core/util.dart';
import '../common.dart';
import '../listen/dictation_pages.dart';
import '../listen/podcast_page.dart';
import '../speak/phrasebank_page.dart';
import 'lookup_sheets.dart';
import 'papers_page.dart';
import 'pdf_annotator_page.dart';
import 'retell_page.dart';
import 'vocab.dart';
import '../write/summary_page.dart';

/// 读原文：生词高亮（悬停显示中文、点开详解）；长按选词查释义；段落右侧按钮选句子拆解、收藏、跟读；
/// 生词可以一键写进 EndNote 关联的 PDF 原文件；读完口头复述。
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
  VocabSet? vocab;
  String vocabError = '';
  late bool showVocab = app.settings.local('reader_vocab', true);
  final Map<int, (List<InlineSpan>, List<TapGestureRecognizer>)> _spanCache = {};
  OverlayEntry? _tip;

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
    _hideTip();
    _clearSpans();
    scroll.dispose();
    super.dispose();
  }

  // ---------- 生词高亮 ----------
  void _setVocab(List<Map<String, dynamic>> items) {
    if (!mounted) return;
    setState(() {
      vocab = VocabSet(items, known: app.docs.knownWords());
      vocabError = '';
      _clearSpans();
    });
  }

  Future<void> _initVocab() async {
    try {
      final cached = await loadVocab(app, id);
      if (cached.isNotEmpty) _setVocab(cached);
    } on Exception {
      // 没有缓存，等 Hub
    }
    refreshVocabLater(app, id, _setVocab, (e) {
      if (mounted && vocab == null) setState(() => vocabError = '$e');
    });
  }

  void _clearSpans() {
    for (final (_, recognizers) in _spanCache.values) {
      for (final r in recognizers) {
        r.dispose();
      }
    }
    _spanCache.clear();
  }

  void _showTip(Offset pos, Map<String, dynamic> item) {
    _hideTip();
    final size = MediaQuery.sizeOf(context);
    _tip = OverlayEntry(
      builder: (_) => Positioned(
        left: (pos.dx + 12).clamp(8.0, (size.width - 330).clamp(8.0, double.infinity)),
        top: pos.dy + 110 > size.height ? pos.dy - 86 : pos.dy + 18,
        child: IgnorePointer(child: VocabTip(item: item)),
      ),
    );
    Overlay.of(context).insert(_tip!);
  }

  void _hideTip() {
    _tip?.remove();
    _tip = null;
  }

  void _openWord(Map<String, dynamic> item, String surface, int i) {
    _hideTip();
    showWordSheet(context, surface, _sentenceAround(asStr(paras[i]['text']), surface),
        source: _source(i), item: item, onKnown: (_) => _setVocab(vocab?.items ?? []));
  }

  List<InlineSpan> _spansFor(int i) {
    final hit = _spanCache[i];
    if (hit != null) return hit.$1;
    final text = asStr(paras[i]['text']);
    final v = vocab;
    if (!showVocab || v == null) return [TextSpan(text: text)];
    final spans = <InlineSpan>[];
    final recognizers = <TapGestureRecognizer>[];
    var last = 0;
    for (final (start, end, item) in v.find(text)) {
      if (start < last) continue;
      if (start > last) spans.add(TextSpan(text: text.substring(last, start)));
      final surface = text.substring(start, end);
      final r = TapGestureRecognizer()..onTap = () => _openWord(item, surface, i);
      recognizers.add(r);
      spans.add(TextSpan(
        text: surface,
        style: TextStyle(backgroundColor: item['kind'] == 'term' ? termColor : wordColor),
        recognizer: r,
        mouseCursor: SystemMouseCursors.click,
        onEnter: (e) => _showTip(e.position, item),
        onExit: (_) => _hideTip(),
      ));
      last = end;
    }
    if (last < text.length) spans.add(TextSpan(text: text.substring(last)));
    _spanCache[i] = (spans, recognizers);
    return spans;
  }

  Future<void> _openVocabPanel() async {
    final v = vocab;
    if (v == null) {
      showMessage(context, vocabError.isNotEmpty ? vocabError : '生词还在从 Hub 读取…');
      return;
    }
    await showModalBottomSheet(
      context: context,
      isScrollControlled: true,
      showDragHandle: true,
      builder: (_) => VocabPanel(
        paperId: id,
        vocab: v,
        source: {'paper_key': key, 'hub_id': id, 'title': title},
        onChanged: () => _setVocab(v.items),
      ),
    );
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
        throw Exception(asStr(text['status']) == 'no_text_layer' ? '这个 PDF 是扫描件，没有文字层，无法逐段阅读。可以打开 PDF 原文，用手写和便签做标注。' : 'PDF 读取失败：${asStr(text['error'])}');
      }
      if (!mounted) return;
      final p = asList(text['paras']).map(asMap).toList();
      final prog = app.study.readingProgress()[key];
      setState(() {
        detail = results[0];
        paras = p;
        furthest = ((prog?['para_index'] as int?) ?? 0).clamp(0, p.isEmpty ? 0 : p.length - 1);
      });
      unawaited(_initVocab());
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

  /// 在应用里打开 PDF：可以高亮、划线、批注、手写，标注同步后写进 PDF 原文件。
  Future<void> _openPdf() => Navigator.push(
      context, MaterialPageRoute<void>(builder: (_) => PdfAnnotatorPage(paper: {...widget.paper, 'title': title})));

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
          IconButton(
            tooltip: '本篇生词：写入 PDF、加入词汇本',
            icon: Badge(
              isLabelVisible: (vocab?.items.length ?? 0) > 0,
              label: Text('${vocab?.items.length ?? 0}'),
              child: const Icon(Icons.spellcheck),
            ),
            onPressed: _openVocabPanel,
          ),
          IconButton(tooltip: 'PDF 原文（可高亮、批注、手写）', icon: const Icon(Icons.picture_as_pdf_outlined), onPressed: _openPdf),
          PopupMenuButton<String>(
            onSelected: (v) {
              switch (v) {
                case 'hl':
                  setState(() {
                    showVocab = !showVocab;
                    _clearSpans();
                  });
                  app.settings.setLocal('reader_vocab', showVocab);
                case 'font':
                  setState(() {
                    fontSize = fontSize >= 21 ? 15 : fontSize + 2;
                  });
                case 'notes':
                  if (detail != null) _showNotes();
                case 'retell':
                  if (detail != null) {
                    Navigator.of(context).push(MaterialPageRoute(builder: (_) => RetellPage(paper: detail!, paperKey: key)));
                  }
                case 'patterns':
                  Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => PaperPatternsPage(paperKey: key, title: title, paras: [for (final p in paras) asStr(p['text'])])));
                case 'dictation':
                  Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => SentenceDictationPage(
                          title: '本篇句子听写', sentences: dictationSentences([for (final p in paras) asStr(p['text'])]))));
                case 'podcast':
                  Navigator.of(context).push(MaterialPageRoute(
                      builder: (_) => PodcastPage(paperKey: key, title: title, paras: [for (final p in paras) asStr(p['text'])])));
                case 'litdesk':
                  final link = app.linkhub.litDeskLink(widget.paper);
                  if (link != null) unawaited(openExternal(context, link));
                case 'summary':
                  final abs = asStr(detail?['abstract']).trim();
                  final text = abs.isNotEmpty ? abs : paras.take(3).map((p) => asStr(p['text'])).join('\n\n');
                  Navigator.of(context).push(MaterialPageRoute(builder: (_) => SummaryPage(title: title, text: text, ref: key)));
              }
            },
            itemBuilder: (_) => [
              CheckedPopupMenuItem(value: 'hl', checked: showVocab, child: const Text('高亮生词')),
              const PopupMenuItem(value: 'font', child: ListTile(leading: Icon(Icons.format_size), title: Text('字号'))),
              const PopupMenuItem(value: 'notes', child: ListTile(leading: Icon(Icons.notes), title: Text('要点笔记'))),
              const PopupMenuItem(value: 'retell', child: ListTile(leading: Icon(Icons.record_voice_over), title: Text('口头复述'))),
              const PopupMenuItem(value: 'podcast', child: ListTile(leading: Icon(Icons.podcasts), title: Text('论文播客'))),
              const PopupMenuItem(value: 'patterns', child: ListTile(leading: Icon(Icons.format_quote), title: Text('本篇句型'))),
              const PopupMenuItem(value: 'dictation', child: ListTile(leading: Icon(Icons.edit_note), title: Text('本篇句子听写'))),
              const PopupMenuItem(value: 'summary', child: ListTile(leading: Icon(Icons.summarize_outlined), title: Text('写本篇摘要'))),
              if (app.linkhub.litDeskLink(widget.paper) != null)
                const PopupMenuItem(value: 'litdesk', child: ListTile(leading: Icon(Icons.compare_outlined), title: Text('在 LitDesk 打开'))),
            ],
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
                      if (heading) {
                        return Padding(
                          padding: const EdgeInsets.only(top: 18, bottom: 6),
                          child: SelectableText(asStr(p['text']),
                              style: theme.textTheme.titleMedium?.copyWith(fontWeight: FontWeight.w700),
                              contextMenuBuilder: (c, state) => _contextMenu(c, state, i)),
                        );
                      }
                      return Padding(
                        padding: const EdgeInsets.symmetric(vertical: 6),
                        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
                          Expanded(
                            child: SelectableText.rich(
                              TextSpan(children: _spansFor(i)),
                              style: TextStyle(fontSize: fontSize, height: 1.55),
                              contextMenuBuilder: (c, state) => _contextMenu(c, state, i),
                            ),
                          ),
                          IconButton(
                            tooltip: '选一句：拆解、收藏、跟读',
                            visualDensity: VisualDensity.compact,
                            iconSize: 18,
                            color: theme.colorScheme.outline,
                            icon: const Icon(Icons.format_list_bulleted),
                            onPressed: () => _pickSentence(i),
                          ),
                        ]),
                      );
                    },
                  ),
                ),
    );
  }
}
