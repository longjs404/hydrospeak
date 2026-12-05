// PDF 标注：数据格式、合并成行、命中、手写抽稀、取整句；用真实的 PDFium 核对选中文字的位置换算
// （旋转、裁剪过的页面也要和 Hub 用 PyMuPDF 算的一致，写进原文件才落在同一个词上）。
import 'dart:convert';
import 'dart:io';
import 'dart:math';
import 'dart:ui';

import 'package:flutter_test/flutter_test.dart';
import 'package:hydrospeak/core/pdf_annots.dart';
import 'package:hydrospeak/ui/read/pdf_annotator_page.dart';
import 'package:pdfrx/pdfrx.dart';

/// PyMuPDF 算出来的词位置（归一化、显示出来的页面、左上角为原点），由 Hub 端的生成脚本给出。
const expected = {
  'rot0': {
    'baseflow': [0.4247, 0.1628, 0.5043, 0.1824],
    'Rotated': [0.121, 0.1842, 0.1916, 0.2038],
    'column': [0.6073, 0.341, 0.6723, 0.3606],
  },
  'rot90': {
    'baseflow': [0.8176, 0.4247, 0.8372, 0.5043],
    'Rotated': [0.7962, 0.121, 0.8158, 0.1916],
    'column': [0.6394, 0.6073, 0.659, 0.6723],
  },
  'crop': {
    'baseflow': [0.4095, 0.1042, 0.5052, 0.1265],
    'Rotated': [0.0444, 0.1285, 0.1293, 0.1508],
    'column': [0.629, 0.3069, 0.7071, 0.3292],
  },
};

void main() {
  group('标注数据', () {
    test('存取一致，坐标保留 4 位小数，原文过长截断', () {
      final a = PdfAnnot(
        id: 'a1',
        rid: 7,
        page: 2,
        type: 'highlight',
        color: '#81C784',
        rects: [const Rect.fromLTRB(0.123456, 0.2, 0.3, 0.25)],
        text: 'x' * 2500,
        note: '基流',
        ts: 5,
      );
      final j = a.toJson();
      expect(j['rects'], [
        [0.1235, 0.2, 0.3, 0.25]
      ]);
      expect((j['text'] as String).length, 2000);
      expect(j.containsKey('width'), isFalse);
      final b = PdfAnnot.fromJson('a1', jsonDecode(jsonEncode(j)) as Map<String, dynamic>);
      expect([b.rid, b.page, b.type, b.color, b.note, b.ts], [7, 2, 'highlight', '#81C784', '基流', 5]);
      expect(b.rects.single.left, closeTo(0.1235, 1e-9));

      final ink = PdfAnnot(id: 'i', rid: 7, page: 1, type: 'ink', ink: [
        [const Offset(0.1, 0.1), const Offset(0.2, 0.2)]
      ]);
      final k = PdfAnnot.fromJson('i', ink.toJson());
      expect(k.ink.single, [const Offset(0.1, 0.1), const Offset(0.2, 0.2)]);
      expect(k.width, 0.003);
      expect(PdfAnnot.fromJson('z', {'type': 'bogus'}).type, 'highlight');
    });

    test('改颜色、样式、批注会更新时间戳', () {
      final a = PdfAnnot(id: 'a', rid: 1, page: 1, type: 'highlight', rects: [const Rect.fromLTRB(0, 0, 0.1, 0.1)], ts: 1);
      final b = a.copyWith(type: 'underline', color: '#E53935', note: 'n');
      expect([b.type, b.color, b.note, b.rects.length], ['underline', '#E53935', 'n', 1]);
      expect(b.ts, greaterThan(1));
    });

    test('颜色解析', () {
      expect(annotColor('#FFD54F'), const Color(0xFFFFD54F));
      expect(annotColor('80FF0000'), const Color(0x80FF0000));
      expect(annotColor('nonsense'), const Color(0xFFFFD54F));
    });
  });

  group('几何', () {
    test('逐字矩形合并成每行一个；两栏、两行分开', () {
      Rect ch(double x, double y) => Rect.fromLTWH(x, y, 6, 10);
      final rects = [
        for (var i = 0; i < 10; i++) ch(72.0 + i * 6, 100), // 第一行
        for (var i = 0; i < 5; i++) ch(72.0 + i * 6, 114), // 第二行
        for (var i = 0; i < 4; i++) ch(330.0 + i * 6, 100), // 右栏同一高度
      ];
      final lines = mergeLineRects(rects);
      expect(lines.length, 3);
      expect(lines[0].left, 72);
      expect(lines[0].right, 132);
      expect(lines[0].top, lessThan(100)); // 上下各留一点
      expect(lines[2].left, 72);
      expect(lines.any((l) => l.left == 330), isTrue);
      expect(mergeLineRects([Rect.zero]), isEmpty);
    });

    test('点中标注：文字矩形、便签、手写笔画', () {
      final hl = PdfAnnot(id: 'h', rid: 1, page: 1, type: 'highlight', rects: [const Rect.fromLTRB(0.2, 0.2, 0.4, 0.22)]);
      expect(hl.hit(const Offset(0.3, 0.21)), isTrue);
      expect(hl.hit(const Offset(0.3, 0.3)), isFalse);
      final note = PdfAnnot(id: 'n', rid: 1, page: 1, type: 'note', point: const Offset(0.5, 0.5));
      expect(note.hit(const Offset(0.51, 0.51)), isTrue);
      expect(note.hit(const Offset(0.6, 0.6)), isFalse);
      final ink = PdfAnnot(id: 'i', rid: 1, page: 1, type: 'ink', ink: [
        [const Offset(0.1, 0.1), const Offset(0.3, 0.1)]
      ]);
      expect(ink.hit(const Offset(0.2, 0.105)), isTrue);
      expect(ink.hit(const Offset(0.2, 0.2)), isFalse);
      expect(ink.bounds, const Rect.fromLTRB(0.1, 0.1, 0.3, 0.1));
    });

    test('手写抽稀：去掉挨得太近的点，最多 600 个点；一组 2500 点的手写同步事件不超过 64 KB', () {
      final dense = [for (var i = 0; i < 5000; i++) Offset(i / 5000, 0.5 + 0.1 * sin(i / 50))];
      final s = simplifyStroke(dense);
      expect(s.length, lessThanOrEqualTo(600));
      expect(s.first, dense.first);
      expect(s.last, dense.last);
      expect(simplifyStroke([const Offset(0, 0), const Offset(0.0001, 0), const Offset(0.5, 0)]).length, 2);

      final rnd = Random(1);
      final strokes = [
        for (var k = 0; k < 5; k++) [for (var i = 0; i < 500; i++) Offset(rnd.nextDouble(), rnd.nextDouble())]
      ];
      final ink = PdfAnnot(id: 'abcdefabcdef0123', rid: 12345, page: 10, type: 'ink', ink: strokes, ts: 1790000000000);
      final event = jsonEncode({'coll': annotColl, 'id': ink.id, 'data': ink.toJson()});
      expect(utf8.encode(event).length, lessThan(64 * 1024));
    });
  });

  group('取整句', () {
    const text = 'Snow cover is shrinking (Smith et al. 2020). Permafrost thaw increases winter baseflow, '
        'as shown in Fig. 3 and Eq. 2. Runoff peaks shift earlier! Is that new? Yes.';

    test('跳过 et al.、Fig.、Eq. 之类缩写', () {
      final i = text.indexOf('baseflow');
      expect(sentenceAround(text, i, i + 8), 'Permafrost thaw increases winter baseflow, as shown in Fig. 3 and Eq. 2.');
      final j = text.indexOf('Snow');
      expect(sentenceAround(text, j, j + 4), 'Snow cover is shrinking (Smith et al. 2020).');
    });

    test('选区正好以句号结尾时不再往后多取一句；问号、感叹号也算句末', () {
      final i = text.indexOf('Runoff');
      final e = text.indexOf('earlier!') + 'earlier!'.length;
      expect(sentenceAround(text, i, e), 'Runoff peaks shift earlier!');
      final q = text.indexOf('new');
      expect(sentenceAround(text, q, q + 3), 'Is that new?');
    });

    test('断行的连字符接回去，空白合并', () {
      expect(cleanPdfText('precipi-\r\ntation  over\nthe   Plateau'), 'precipitation over the Plateau');
      expect(sentenceAround('A b.\r\nThe snow-\r\nmelt peak is early. C d.', 9, 13), 'The snowmelt peak is early.');
      expect(sentenceAround('', 0, 0), '');
    });

    test('id 是 16 位、不重复', () {
      final ids = {for (var i = 0; i < 200; i++) newAnnotId()};
      expect(ids.length, 200);
      expect(ids.every((s) => RegExp(r'^[0-9a-f]{16}$').hasMatch(s)), isTrue);
    });
  });

  group('用真实 PDFium 选中文字（和 Hub 的 PyMuPDF 对得上）', () {
    setUpAll(() async {
      await pdfrxInitialize(tmpPath: '${Directory.systemTemp.path}/hydrospeak_pdfrx_test');
    });

    for (final name in expected.keys) {
      test('$name：选中的词换算成归一化坐标', () async {
        final doc = await PdfDocument.openFile('test/fixtures/pdf/$name.pdf');
        addTearDown(doc.dispose);
        final page = doc.pages[0];
        final text = await page.loadStructuredText();
        for (final word in expected[name]!.keys) {
          final i = text.fullText.indexOf(word);
          expect(i, greaterThanOrEqualTo(0), reason: word);
          final pieces = selectionPieces([PdfPageTextRange(pageText: text, start: i, end: i + word.length)], doc.pages);
          expect(pieces.length, 1);
          final p = pieces.single;
          expect(p.page, 1);
          expect(p.text, word);
          expect(p.rects.length, 1, reason: '一个词就是一行');
          final r = p.rects.single;
          final e = expected[name]![word]!;
          final got = [r.left, r.top, r.right, r.bottom];
          for (var k = 0; k < 4; k++) {
            expect((got[k] - e[k]).abs(), lessThan(0.012), reason: '$name $word $k: $got vs $e');
          }
        }
        // 跨两行选中：两行各一个矩形（旋转的页面 PDFium 按显示顺序给文字，两行的先后可能反过来）
        final a = text.fullText.indexOf('baseflow'), b = text.fullText.indexOf('Rotated');
        final s = min(a, b), t = max(a + 'baseflow'.length, b + 'Rotated'.length);
        final two = selectionPieces([PdfPageTextRange(pageText: text, start: s, end: t)], doc.pages).single;
        expect(two.rects.length, 2, reason: '$name ${two.rects}');
        expect(two.text, allOf(contains('baseflow'), contains('Rotated')));
        expect(two.sentence, contains('baseflow'));
      });
    }
  });
}
