import 'dart:math';

import 'package:fl_chart/fl_chart.dart';
import 'package:material_ui/material_ui.dart';
import 'package:provider/provider.dart';

import '../app_state.dart';
import '../core/stats.dart';
import '../core/util.dart';
import 'common.dart';

/// 类别色：按固定顺序取（参考调色板第 1~6 位，已用色盲模拟校验相邻对的区分度）。
const groupColors = <String, Color>{
  'review': Color(0xFF257DE0),
  'read': Color(0xFFF47230),
  'talk': Color(0xFF00B894),
  'speak': Color(0xFFF2A600),
  'pron': Color(0xFFEE7FAC),
  'listen': Color(0xFF008A17),
  'write': Color(0xFF8B5CD6),
};

/// 单序列图（发音分、语速、词汇量）的颜色：类别色第 1 位。
const seriesBlue = Color(0xFF257DE0);

/// 打卡日历：蓝色单色阶，越深练得越多。
const calendarSteps = [Color(0xFFEFEFEF), Color(0xFFB6D5F8), Color(0xFF6AABF1), Color(0xFF2370CD), Color(0xFF0F4A96)];

/// 进度面板：每周报告、每日练习、打卡日历、发音和语速趋势、词汇量、复习安排。
class ProgressPage extends StatefulWidget {
  const ProgressPage({super.key});

  @override
  State<ProgressPage> createState() => _ProgressPageState();
}

class _ProgressPageState extends State<ProgressPage> {
  int weekOffset = 0;
  bool table = false;

  @override
  Widget build(BuildContext context) {
    final app = context.watch<AppState>();
    final stats = Stats(app.db, app.docs);
    final monday = stats.thisMonday.subtract(Duration(days: 7 * weekOffset));
    final week = stats.week(monday);
    final prev = stats.week(monday.subtract(const Duration(days: 7)));
    final byDay = stats.minutesByDay(30);
    final cards = stats.cards();
    return Scaffold(
      appBar: AppBar(title: const Text('进度')),
      body: ListView(padding: const EdgeInsets.fromLTRB(16, 4, 16, 32), children: [
        _WeeklyReport(
          week: week,
          prev: prev,
          app: app,
          offset: weekOffset,
          onPrev: () => setState(() => weekOffset++),
          onNext: weekOffset == 0 ? null : () => setState(() => weekOffset--),
        ),
        const SectionTitle('近 30 天每天练了多少（分钟）'),
        Card(
          child: Padding(
            padding: const EdgeInsets.fromLTRB(12, 16, 16, 8),
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
              Row(children: [
                Expanded(child: _Legend(groups: groupColors.keys.toList())),
                TextButton(onPressed: () => setState(() => table = !table), child: Text(table ? '看图' : '看表格')),
              ]),
              const SizedBox(height: 8),
              table ? _DailyTable(byDay: byDay) : SizedBox(height: 200, child: _DailyBars(byDay: byDay, target: app.settings.dailyMinutes)),
            ]),
          ),
        ),
        const SectionTitle('打卡日历（近 16 周）'),
        Card(child: Padding(padding: const EdgeInsets.all(12), child: _Calendar(cal: stats.calendar(16), target: app.settings.dailyMinutes))),
        const SectionTitle('发音得分（每天平均，0～100）'),
        _TrendCard(data: stats.pronByDay(30), days: stats.days(30), unit: '分', empty: '还没有发音评测记录。跟读、复习时点麦克风说一遍就会记下来。', min: 0, max: 100),
        const SectionTitle('说话语速（词/分钟）'),
        _TrendCard(
            data: stats.wpmByDay(30),
            days: stats.days(30),
            unit: '词/分',
            empty: '还没有语速记录。口语日记、面试答案和汇报排练会自动统计语速。',
            band: (130, 160)),
        const SectionTitle('词汇量（词汇本 + 术语）'),
        _GrowthCard(data: stats.vocabGrowth(60)),
        const SectionTitle('卡片与复习安排'),
        _CardsCard(cards: cards),
      ]),
    );
  }
}

String _short(String day) => '${int.parse(day.substring(5, 7))}/${int.parse(day.substring(8, 10))}';

class _Legend extends StatelessWidget {
  const _Legend({required this.groups});

  final List<String> groups;

  @override
  Widget build(BuildContext context) => Wrap(spacing: 10, runSpacing: 4, children: [
        for (final g in groups)
          Row(mainAxisSize: MainAxisSize.min, children: [
            Container(width: 10, height: 10, decoration: BoxDecoration(color: groupColors[g], borderRadius: BorderRadius.circular(2))),
            const SizedBox(width: 4),
            Text(practiceGroups[g]!, style: Theme.of(context).textTheme.bodySmall),
          ]),
      ]);
}

class _DailyBars extends StatelessWidget {
  const _DailyBars({required this.byDay, required this.target});

  final Map<String, Map<String, double>> byDay;
  final int target;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final days = byDay.keys.toList();
    final totals = [for (final d in days) byDay[d]!.values.fold<double>(0, (a, b) => a + b)];
    final top = max(target.toDouble(), totals.fold<double>(0, max)) * 1.15;
    final surface = theme.colorScheme.surfaceContainerLow;
    return BarChart(BarChartData(
      maxY: top <= 0 ? 10 : top,
      alignment: BarChartAlignment.spaceBetween,
      barGroups: [
        for (var i = 0; i < days.length; i++)
          BarChartGroupData(x: i, barRods: [
            BarChartRodData(
              toY: totals[i],
              width: 6,
              borderRadius: const BorderRadius.vertical(top: Radius.circular(3)),
              color: Colors.transparent,
              rodStackItems: () {
                var y = 0.0;
                return [
                  for (final g in groupColors.keys)
                    if ((byDay[days[i]]![g] ?? 0) > 0)
                      BarChartRodStackItem(y, y += byDay[days[i]]![g]!, groupColors[g]!, borderSide: BorderSide(color: surface, width: 1)),
                ];
              }(),
            ),
          ]),
      ],
      extraLinesData: ExtraLinesData(horizontalLines: [
        HorizontalLine(
          y: target.toDouble(),
          color: theme.colorScheme.outline,
          strokeWidth: 1,
          dashArray: [4, 4],
          label: HorizontalLineLabel(show: true, alignment: Alignment.topRight, style: theme.textTheme.labelSmall, labelResolver: (_) => '目标 $target'),
        ),
      ]),
      gridData: FlGridData(show: true, drawVerticalLine: false, getDrawingHorizontalLine: (_) => FlLine(color: theme.colorScheme.outlineVariant, strokeWidth: 0.5)),
      borderData: FlBorderData(show: false),
      titlesData: FlTitlesData(
        topTitles: const AxisTitles(),
        rightTitles: const AxisTitles(),
        leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 30, getTitlesWidget: (v, m) => Text(v.toInt().toString(), style: theme.textTheme.labelSmall))),
        bottomTitles: AxisTitles(
          sideTitles: SideTitles(
            showTitles: true,
            reservedSize: 22,
            interval: 1,
            getTitlesWidget: (v, m) {
              final i = v.toInt();
              if (i < 0 || i >= days.length || (days.length - 1 - i) % 7 != 0) return const SizedBox.shrink();
              return Padding(padding: const EdgeInsets.only(top: 4), child: Text(_short(days[i]), style: theme.textTheme.labelSmall));
            },
          ),
        ),
      ),
      barTouchData: BarTouchData(
        touchTooltipData: BarTouchTooltipData(
          getTooltipItem: (group, gi, rod, ri) {
            final d = days[group.x];
            final parts = [
              for (final g in groupColors.keys)
                if ((byDay[d]![g] ?? 0) >= 0.5) '${practiceGroups[g]} ${byDay[d]![g]!.round()}',
            ];
            return BarTooltipItem('${_short(d)}  共 ${totals[group.x].round()} 分钟\n${parts.join('  ')}',
                TextStyle(color: theme.colorScheme.onInverseSurface, fontSize: 12));
          },
        ),
      ),
    ));
  }
}

class _DailyTable extends StatelessWidget {
  const _DailyTable({required this.byDay});

  final Map<String, Map<String, double>> byDay;

  @override
  Widget build(BuildContext context) {
    final rows = byDay.entries.where((e) => e.value.isNotEmpty).toList().reversed.toList();
    if (rows.isEmpty) return const Text('近 30 天还没有练习记录');
    return SingleChildScrollView(
      scrollDirection: Axis.horizontal,
      child: DataTable(
        columnSpacing: 16,
        headingRowHeight: 32,
        dataRowMinHeight: 28,
        dataRowMaxHeight: 32,
        columns: [
          const DataColumn(label: Text('日期')),
          for (final g in groupColors.keys) DataColumn(label: Text(practiceGroups[g]!), numeric: true),
          const DataColumn(label: Text('合计'), numeric: true),
        ],
        rows: [
          for (final e in rows)
            DataRow(cells: [
              DataCell(Text(_short(e.key))),
              for (final g in groupColors.keys) DataCell(Text((e.value[g] ?? 0) >= 0.5 ? '${e.value[g]!.round()}' : '')),
              DataCell(Text('${e.value.values.fold<double>(0, (a, b) => a + b).round()}')),
            ]),
        ],
      ),
    );
  }
}

class _Calendar extends StatelessWidget {
  const _Calendar({required this.cal, required this.target});

  final Map<String, double> cal;
  final int target;

  Color _color(double m) {
    if (m <= 0) return calendarSteps[0];
    if (m < target / 2) return calendarSteps[1];
    if (m < target) return calendarSteps[2];
    if (m < target * 2) return calendarSteps[3];
    return calendarSteps[4];
  }

  @override
  Widget build(BuildContext context) {
    final days = cal.keys.toList();
    final first = DateTime.parse(days.first);
    final lead = first.weekday - 1;
    final cells = [...List<String?>.filled(lead, null), ...days];
    final weeks = (cells.length / 7).ceil();
    final theme = Theme.of(context);
    return Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
      SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        reverse: true,
        child: Row(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Column(children: [for (final w in ['一', '', '三', '', '五', '', '日']) SizedBox(height: 16, child: Text(w, style: theme.textTheme.labelSmall))]),
          const SizedBox(width: 4),
          for (var w = 0; w < weeks; w++)
            Column(children: [
              for (var d = 0; d < 7; d++)
                () {
                  final i = w * 7 + d;
                  final day = i < cells.length ? cells[i] : null;
                  if (day == null) return const SizedBox(width: 16, height: 16);
                  final m = cal[day] ?? 0;
                  return Tooltip(
                    message: '${_short(day)}：${m.round()} 分钟',
                    child: Container(
                      width: 13,
                      height: 13,
                      margin: const EdgeInsets.all(1.5),
                      decoration: BoxDecoration(color: _color(m), borderRadius: BorderRadius.circular(2)),
                    ),
                  );
                }(),
            ]),
        ]),
      ),
      const SizedBox(height: 6),
      Row(children: [
        Text('少', style: theme.textTheme.labelSmall),
        for (final c in calendarSteps)
          Container(width: 11, height: 11, margin: const EdgeInsets.symmetric(horizontal: 1.5), decoration: BoxDecoration(color: c, borderRadius: BorderRadius.circular(2))),
        Text('多（深色＝超过每日目标）', style: theme.textTheme.labelSmall),
      ]),
    ]);
  }
}

class _TrendCard extends StatelessWidget {
  const _TrendCard({required this.data, required this.days, required this.unit, required this.empty, this.min, this.max, this.band});

  final Map<String, double> data;
  final List<String> days;
  final String unit;
  final String empty;
  final double? min;
  final double? max;
  final (double, double)? band;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    if (data.isEmpty) return Card(child: Padding(padding: const EdgeInsets.all(16), child: Text(empty)));
    final spots = [for (var i = 0; i < days.length; i++) if (data[days[i]] != null) FlSpot(i.toDouble(), data[days[i]]!)];
    final values = data.values.toList();
    final lo = min ?? (values.reduce((a, b) => a < b ? a : b) * 0.85).floorToDouble();
    final hi = max ?? (values.reduce((a, b) => a > b ? a : b) * 1.15).ceilToDouble();
    final latest = spots.last.y;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 14, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('最近一次 ${latest.round()} $unit · 30 天平均 ${(values.reduce((a, b) => a + b) / values.length).round()} $unit',
              style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          SizedBox(
            height: 150,
            child: LineChart(LineChartData(
              minX: 0,
              maxX: (days.length - 1).toDouble(),
              minY: band == null ? lo : [lo, band!.$1 - 10].reduce((a, b) => a < b ? a : b),
              maxY: band == null ? hi : [hi, band!.$2 + 10].reduce((a, b) => a > b ? a : b),
              lineBarsData: [
                LineChartBarData(
                  spots: spots,
                  color: seriesBlue,
                  barWidth: 2,
                  isCurved: false,
                  dotData: FlDotData(
                      show: true,
                      getDotPainter: (s, p, b, i) => FlDotCirclePainter(radius: 4, color: seriesBlue, strokeWidth: 2, strokeColor: theme.colorScheme.surface)),
                ),
              ],
              rangeAnnotations: band == null
                  ? const RangeAnnotations()
                  : RangeAnnotations(horizontalRangeAnnotations: [
                      HorizontalRangeAnnotation(y1: band!.$1, y2: band!.$2, color: theme.colorScheme.secondaryContainer.withValues(alpha: 0.5)),
                    ]),
              gridData: FlGridData(show: true, drawVerticalLine: false, getDrawingHorizontalLine: (_) => FlLine(color: theme.colorScheme.outlineVariant, strokeWidth: 0.5)),
              borderData: FlBorderData(show: false),
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(),
                rightTitles: const AxisTitles(),
                leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 32, getTitlesWidget: (v, m) => Text(v.toInt().toString(), style: theme.textTheme.labelSmall))),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 22,
                    interval: 1,
                    getTitlesWidget: (v, m) {
                      final i = v.toInt();
                      if (i < 0 || i >= days.length || (days.length - 1 - i) % 7 != 0) return const SizedBox.shrink();
                      return Padding(padding: const EdgeInsets.only(top: 4), child: Text(_short(days[i]), style: theme.textTheme.labelSmall));
                    },
                  ),
                ),
              ),
              lineTouchData: LineTouchData(
                touchTooltipData: LineTouchTooltipData(
                  getTooltipItems: (ss) => [
                    for (final s in ss)
                      LineTooltipItem('${_short(days[s.x.toInt()])}  ${s.y.round()} $unit', TextStyle(color: theme.colorScheme.onInverseSurface, fontSize: 12)),
                  ],
                ),
              ),
            )),
          ),
          if (band != null)
            Text('浅色带：汇报的合适语速 ${band!.$1.round()}～${band!.$2.round()} $unit', style: theme.textTheme.labelSmall),
        ]),
      ),
    );
  }
}

class _GrowthCard extends StatelessWidget {
  const _GrowthCard({required this.data});

  final Map<String, int> data;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final days = data.keys.toList();
    final values = data.values.toList();
    if (values.isEmpty || values.last == 0) {
      return const Card(child: Padding(padding: EdgeInsets.all(16), child: Text('词汇本还是空的。精读时把生词加入词汇本，这里会画出增长曲线。')));
    }
    final grew = values.last - values.first;
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 14, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('现在 ${values.last} 个，近 60 天新增 $grew 个', style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          SizedBox(
            height: 130,
            child: LineChart(LineChartData(
              minY: 0,
              lineBarsData: [
                LineChartBarData(
                  spots: [for (var i = 0; i < values.length; i++) FlSpot(i.toDouble(), values[i].toDouble())],
                  color: seriesBlue,
                  barWidth: 2,
                  dotData: const FlDotData(show: false),
                  belowBarData: BarAreaData(show: true, color: seriesBlue.withValues(alpha: 0.12)),
                ),
              ],
              gridData: FlGridData(show: true, drawVerticalLine: false, getDrawingHorizontalLine: (_) => FlLine(color: theme.colorScheme.outlineVariant, strokeWidth: 0.5)),
              borderData: FlBorderData(show: false),
              titlesData: FlTitlesData(
                topTitles: const AxisTitles(),
                rightTitles: const AxisTitles(),
                leftTitles: AxisTitles(sideTitles: SideTitles(showTitles: true, reservedSize: 32, getTitlesWidget: (v, m) => Text(v.toInt().toString(), style: theme.textTheme.labelSmall))),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 22,
                    interval: 1,
                    getTitlesWidget: (v, m) {
                      final i = v.toInt();
                      if (i < 0 || i >= days.length || (days.length - 1 - i) % 14 != 0) return const SizedBox.shrink();
                      return Padding(padding: const EdgeInsets.only(top: 4), child: Text(_short(days[i]), style: theme.textTheme.labelSmall));
                    },
                  ),
                ),
              ),
              lineTouchData: LineTouchData(
                touchTooltipData: LineTouchTooltipData(
                  getTooltipItems: (ss) => [
                    for (final s in ss)
                      LineTooltipItem('${_short(days[s.x.toInt()])}  ${s.y.round()} 个', TextStyle(color: theme.colorScheme.onInverseSurface, fontSize: 12)),
                  ],
                ),
              ),
            )),
          ),
        ]),
      ),
    );
  }
}

class _CardsCard extends StatelessWidget {
  const _CardsCard({required this.cards});

  final Map<String, dynamic> cards;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final due = asList(cards['due7']).map((e) => asInt(e)).toList();
    final names = ['今天', '明天', '后天', '+3', '+4', '+5', '+6'];
    final byKind = asMap(cards['byKind']);
    const kindNames = {'word': '词汇', 'term': '术语', 'sentence': '句子', 'phrase': '搭配', 'correction': '纠错'};
    return Card(
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 14, 16, 8),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Text('共 ${cards['total']} 张，学过 ${cards['learned']} 张：'
              '${byKind.entries.map((e) => '${kindNames[e.key] ?? e.key} ${e.value}').join('、')}',
              style: theme.textTheme.bodySmall),
          const SizedBox(height: 4),
          Text('未来 7 天要复习的卡片', style: theme.textTheme.bodySmall),
          const SizedBox(height: 8),
          SizedBox(
            height: 120,
            child: BarChart(BarChartData(
              barGroups: [
                for (var i = 0; i < 7; i++)
                  BarChartGroupData(x: i, barRods: [
                    BarChartRodData(toY: due[i].toDouble(), color: seriesBlue, width: 14, borderRadius: const BorderRadius.vertical(top: Radius.circular(4))),
                  ]),
              ],
              gridData: const FlGridData(show: false),
              borderData: FlBorderData(show: false),
              titlesData: FlTitlesData(
                topTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 18,
                    getTitlesWidget: (v, m) => Text('${due[v.toInt()]}', style: theme.textTheme.labelSmall),
                  ),
                ),
                rightTitles: const AxisTitles(),
                leftTitles: const AxisTitles(),
                bottomTitles: AxisTitles(
                  sideTitles: SideTitles(
                    showTitles: true,
                    reservedSize: 22,
                    getTitlesWidget: (v, m) => Padding(padding: const EdgeInsets.only(top: 4), child: Text(names[v.toInt()], style: theme.textTheme.labelSmall)),
                  ),
                ),
              ),
              barTouchData: BarTouchData(enabled: false),
            )),
          ),
        ]),
      ),
    );
  }
}

/// 每周报告：本周与上周对比，加上下周建议。
class _WeeklyReport extends StatelessWidget {
  const _WeeklyReport({required this.week, required this.prev, required this.app, required this.offset, required this.onPrev, this.onNext});

  final WeekSummary week;
  final WeekSummary prev;
  final AppState app;
  final int offset;
  final VoidCallback onPrev;
  final VoidCallback? onNext;

  String _delta(num now, num before, String unit) {
    final d = now - before;
    if (d == 0) return '与上周持平';
    return '比上周${d > 0 ? '多' : '少'} ${d.abs().round()}$unit';
  }

  List<String> _advice() {
    final out = <String>[];
    final target = app.settings.dailyMinutes * 7;
    if (week.minutes < target * 0.6) {
      out.add('练习时间不到目标的六成。先保证每天打开一次，哪怕只做 3 分钟迷你练习，不断档比练得多更重要。');
    }
    final speaking = (week.byGroup['talk'] ?? 0) + (week.byGroup['speak'] ?? 0);
    if (week.minutes > 0 && speaking < week.minutes * 0.3) {
      out.add('开口时间只占 ${(speaking * 100 / week.minutes).round()}%。每天加一段口语日记或一道面试题，口语才会真的进步。');
    }
    final diag = PronDiagnosis.from(app.docs.records('pron', limit: 400), ipaOf: (w) => app.dictionary?.lookup(w)?.ipa ?? '');
    final weak = diag.weakest(n: 2);
    if (weak.isNotEmpty) {
      out.add('发音最弱的音：${weak.map((p) => '/${p.phoneme}/').join('、')}。到 口语 › 发音诊断 做针对练习。');
    }
    if (week.wpmAvg != null && week.wpmAvg! < 110) {
      out.add('语速 ${week.wpmAvg!.round()} 词/分，偏慢。把面试答案练到脱稿，语速会自然上来。');
    }
    final due = app.study.dueCards(newPerDay: app.settings.newPerDay).length;
    if (due > 60) out.add('待复习卡片积压了 $due 张，这周先清掉复习，少加新卡。');
    if (out.isEmpty) out.add('保持节奏！可以试试 汇报排练，把下一次组会或面试报告练一遍。');
    return out;
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final end = week.start.add(const Duration(days: 6));
    String md(DateTime d) => '${d.month}/${d.day}';
    Widget tile(String label, String value, String sub) => Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
            Text(label, style: theme.textTheme.labelSmall),
            Text(value, style: theme.textTheme.titleLarge),
            Text(sub, style: theme.textTheme.labelSmall),
          ]),
        );
    return Card(
      color: theme.colorScheme.primaryContainer.withValues(alpha: 0.35),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: [
          Row(children: [
            Expanded(child: Text(offset == 0 ? '本周报告（${md(week.start)}～${md(end)}）' : '${md(week.start)}～${md(end)} 的周报', style: theme.textTheme.titleMedium)),
            IconButton(tooltip: '上一周', onPressed: onPrev, icon: const Icon(Icons.chevron_left)),
            IconButton(tooltip: '下一周', onPressed: onNext, icon: const Icon(Icons.chevron_right)),
          ]),
          const SizedBox(height: 8),
          Row(children: [
            tile('练习', '${week.minutes} 分钟', _delta(week.minutes, prev.minutes, ' 分钟')),
            tile('打卡', '${week.activeDays} 天', '目标每天 ${app.settings.dailyMinutes} 分钟'),
            tile('复习', '${week.reviews} 次', '新卡 ${week.newCards} 张'),
          ]),
          const SizedBox(height: 10),
          Row(children: [
            tile('发音均分', week.pronAvg == null ? '—' : week.pronAvg!.round().toString(),
                week.pronAvg == null || prev.pronAvg == null ? '评测 ${week.pronCount} 次' : _delta(week.pronAvg!, prev.pronAvg!, ' 分')),
            tile('语速', week.wpmAvg == null ? '—' : '${week.wpmAvg!.round()}', '词/分钟'),
            tile('开口说话', '${week.speakingMinutes} 分钟', '日记、答案、排练'),
          ]),
          if (offset == 0) ...[
            const Divider(height: 24),
            Text('下周建议', style: theme.textTheme.titleSmall),
            for (final a in _advice()) Bullet(a),
          ],
        ]),
      ),
    );
  }
}
