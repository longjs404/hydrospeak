import 'dart:math';

/// 数字听力：随机生成科研里常见的数字说法（美式读法），以及听写答案的比对。

const _ones = ['zero', 'one', 'two', 'three', 'four', 'five', 'six', 'seven', 'eight', 'nine', 'ten', 'eleven', 'twelve', //
  'thirteen', 'fourteen', 'fifteen', 'sixteen', 'seventeen', 'eighteen', 'nineteen'];
const _tens = ['', '', 'twenty', 'thirty', 'forty', 'fifty', 'sixty', 'seventy', 'eighty', 'ninety'];

String _under100(int n) => n < 20 ? _ones[n] : (n % 10 == 0 ? _tens[n ~/ 10] : '${_tens[n ~/ 10]}-${_ones[n % 10]}');

String _under1000(int n) {
  if (n < 100) return _under100(n);
  final rest = n % 100;
  return '${_ones[n ~/ 100]} hundred${rest == 0 ? '' : ' ${_under100(rest)}'}';
}

/// 整数的英文读法（美式，不加 and）：1465 → one thousand four hundred sixty-five。
String intWords(int n) {
  if (n < 0) return 'minus ${intWords(-n)}';
  if (n < 1000) return _under1000(n);
  const scales = [(1000000000, 'billion'), (1000000, 'million'), (1000, 'thousand')];
  for (final (v, name) in scales) {
    if (n >= v) {
      final rest = n % v;
      return '${intWords(n ~/ v)} $name${rest == 0 ? '' : ' ${intWords(rest)}'}';
    }
  }
  return _under1000(n);
}

/// 小数读法：3.25 → three point two five；0.05 → zero point zero five。
String decimalWords(String s) {
  final neg = s.startsWith('-');
  final t = neg ? s.substring(1) : s;
  final parts = t.split('.');
  final whole = intWords(int.parse(parts[0]));
  final frac = parts.length > 1 ? ' point ${parts[1].split('').map((d) => _ones[int.parse(d)]).join(' ')}' : '';
  return '${neg ? 'minus ' : ''}$whole$frac';
}

/// 年份读法：1998 → nineteen ninety-eight；1905 → nineteen oh five；2005 → two thousand five；2023 → twenty twenty-three。
String yearWords(int y) {
  if (y >= 2000 && y < 2010) return intWords(y);
  if (y % 100 == 0) return '${_under100(y ~/ 100)} hundred';
  final hi = y ~/ 100, lo = y % 100;
  return '${_under100(hi)} ${lo < 10 ? 'oh ${_ones[lo]}' : _under100(lo)}';
}

/// 年代读法：1990 → the nineteen nineties；2010 → the twenty-tens；2000 → the two thousands。
String decadeWords(int y) {
  if (y == 2000) return 'the two thousands';
  final hi = y ~/ 100, lo = y % 100;
  final tens = lo == 10 ? 'tens' : '${_tens[lo ~/ 10].substring(0, _tens[lo ~/ 10].length - 1)}ies';
  return 'the ${_under100(hi)}${hi == 20 ? '-' : ' '}$tens';
}

/// 千分位：23800 → 23,800。
String withCommas(int n) {
  final s = n.abs().toString();
  final b = StringBuffer(n < 0 ? '-' : '');
  for (var i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return b.toString();
}

const _sup = {'-': '⁻', '0': '⁰', '1': '¹', '2': '²', '3': '³', '4': '⁴', '5': '⁵', '6': '⁶', '7': '⁷', '8': '⁸', '9': '⁹'};

String superscript(int n) => n.toString().split('').map((c) => _sup[c]!).join();

/// 一道数字听写题。
class NumberItem {
  NumberItem({required this.kind, required this.display, required this.spoken, required this.values, this.sentence = ''});

  /// 类别（year、percent、temperature……）
  final String kind;

  /// 写法：−2.5 °C
  final String display;

  /// 读法：minus two point five degrees Celsius
  final String spoken;

  /// 要听出的数值（依次）
  final List<double> values;

  /// 放在句子里时的整句读法（不放在句子里时为空）
  final String sentence;

  /// 朗读的内容
  String get audio => sentence.isEmpty ? spoken : sentence;

  NumberItem inSentence(String frame) => NumberItem(kind: kind, display: display, spoken: spoken, values: values, sentence: frame.replaceFirst('{}', spoken));

  Map<String, dynamic> toJson() => {'kind': kind, 'display': display, 'spoken': spoken};
}

/// 每类数字放进句子的句式（{} 处是数字的读法）。
const numberFrames = <String, List<String>>{
  'year': ['The station was installed in {}.', 'Our record starts in {}.'],
  'integer': ['We analyzed {} river basins.', 'The dataset contains {} grid cells.'],
  'percent': ['Glacier melt contributes {} of summer runoff.', 'Snowfall makes up {} of annual precipitation.'],
  'decade': ['Warming accelerated in {}.', 'Most of the dams were built in {}.'],
  'decimal': ['The mean bias is {}.', 'The fitted coefficient is {}.'],
  'temperature': ['The mean annual air temperature is {}.', 'Last winter the soil cooled to {}.'],
  'rate': ['Annual runoff increased by {}.', 'The glacier thinned by {}.'],
  'elevation': ['The weather station sits at {}.', 'Permafrost is found above {}.'],
  'area': ['The basin covers {}.', 'Glaciers in the region cover {}.'],
  'discharge': ['Peak flow reached {}.', 'Mean winter flow is only {}.'],
  'sci': ['The hydraulic conductivity is about {} meters per second.', 'The rate constant is roughly {}.'],
  'range': ['We used daily data {}.', 'The simulation covers the period {}.'],
  'large': ['About {} people depend on this river.', 'The project budget is {} euros.'],
  'stat': ['The relationship is strong, with {}.', 'The trend is significant, with {}.'],
  'fraction': ['About {} of the precipitation falls as snow.', 'Roughly {} of the basin is underlain by permafrost.'],
};

/// 按难度出题：1 基础（年份、整数、百分比、年代），2 带单位（小数、温度、速率、海拔、面积、流量），3 科研（科学计数法、时间段、大数、统计量、分数）。
class NumberDrill {
  NumberDrill([Random? random]) : _r = random ?? Random();

  final Random _r;

  static const kindsByLevel = {
    1: ['year', 'integer', 'percent', 'decade'],
    2: ['decimal', 'temperature', 'rate', 'elevation', 'area', 'discharge'],
    3: ['sci', 'range', 'large', 'stat', 'fraction'],
  };

  int _int(int lo, int hi) => lo + _r.nextInt(hi - lo + 1);

  /// 一位或两位小数的字符串，去掉末尾的 0（12.50 → 12.5）。
  String _dec(double lo, double hi, int places) {
    final v = lo + _r.nextDouble() * (hi - lo);
    var s = v.toStringAsFixed(places);
    if (s.contains('.')) s = s.replaceFirst(RegExp(r'\.?0+$'), '');
    return s == '-0' ? '0' : s;
  }

  List<NumberItem> session({int level = 1, int n = 10, bool sentences = false}) {
    final kinds = [for (var l = 1; l <= level; l++) ...kindsByLevel[l]!];
    // 当前难度的题多一些
    final weighted = [...kinds, ...kindsByLevel[level]!, ...kindsByLevel[level]!];
    return [
      for (var i = 0; i < n; i++)
        () {
          final item = make(weighted[_r.nextInt(weighted.length)]);
          if (!sentences) return item;
          final frames = numberFrames[item.kind]!;
          return item.inSentence(frames[_r.nextInt(frames.length)]);
        }(),
    ];
  }

  NumberItem make(String kind) {
    switch (kind) {
      case 'year':
        final y = _int(1950, 2035);
        return NumberItem(kind: kind, display: '$y', spoken: yearWords(y), values: [y.toDouble()]);
      case 'integer':
        final n = _r.nextBool() ? _int(100, 9999) : _int(10, 999) * 100;
        return NumberItem(kind: kind, display: withCommas(n), spoken: intWords(n), values: [n.toDouble()]);
      case 'percent':
        final p = _int(1, 99);
        return NumberItem(kind: kind, display: '$p%', spoken: '${intWords(p)} percent', values: [p.toDouble()]);
      case 'decade':
        final d = _int(195, 202) * 10;
        return NumberItem(kind: kind, display: 'the ${d}s', spoken: decadeWords(d), values: [d.toDouble()]);
      case 'decimal':
        final s = _r.nextBool() ? _dec(0.01, 0.99, 2) : _dec(1, 99, 2);
        return NumberItem(kind: kind, display: s, spoken: decimalWords(s), values: [double.parse(s)]);
      case 'temperature':
        final s = _dec(-30, 35, 1);
        final v = double.parse(s);
        final unit = v.abs() == 1 ? 'degree Celsius' : 'degrees Celsius';
        return NumberItem(kind: kind, display: '${s.replaceFirst('-', '−')} °C', spoken: '${decimalWords(s)} $unit', values: [v]);
      case 'rate':
        final s = _dec(0.1, 12, 1);
        return NumberItem(kind: kind, display: '$s mm per decade', spoken: '${decimalWords(s)} millimeters per decade', values: [double.parse(s)]);
      case 'elevation':
        final m = _int(100, 600) * 10;
        return NumberItem(kind: kind, display: '${withCommas(m)} m a.s.l.', spoken: '${intWords(m)} meters above sea level', values: [m.toDouble()]);
      case 'area':
        final a = _int(120, 98000);
        return NumberItem(kind: kind, display: '${withCommas(a)} km²', spoken: '${intWords(a)} square kilometers', values: [a.toDouble()]);
      case 'discharge':
        final q = _int(15, 2400);
        return NumberItem(kind: kind, display: '${withCommas(q)} m³/s', spoken: '${intWords(q)} cubic meters per second', values: [q.toDouble()]);
      case 'sci':
        final m = _r.nextBool() ? '${_int(1, 9)}' : _dec(1.1, 9.9, 1);
        var e = _int(-9, 9);
        if (e == 0 || e == 1) e = -4;
        final words = e < 0 ? 'ten to the minus ${intWords(-e)}' : 'ten to the power of ${intWords(e)}';
        return NumberItem(
            kind: kind, display: '$m × 10${superscript(e)}', spoken: '${decimalWords(m)} times $words', values: [double.parse(m) * pow(10, e)]);
      case 'range':
        final a = _int(1950, 2005), b = _int(a + 10, 2023);
        return NumberItem(kind: kind, display: '$a–$b', spoken: 'from ${yearWords(a)} to ${yearWords(b)}', values: [a.toDouble(), b.toDouble()]);
      case 'large':
        final s = _dec(1.1, 9.9, 1);
        final big = _r.nextBool();
        return NumberItem(
            kind: kind,
            display: '$s ${big ? 'billion' : 'million'}',
            spoken: '${decimalWords(s)} ${big ? 'billion' : 'million'}',
            values: [double.parse(s) * (big ? 1e9 : 1e6)]);
      case 'stat':
        if (_r.nextBool()) {
          final s = '0.${_int(10, 99)}';
          return NumberItem(kind: kind, display: 'r = $s', spoken: 'r equals ${decimalWords(s)}', values: [double.parse(s)]);
        }
        final s = ['0.05', '0.01', '0.001'][_r.nextInt(3)];
        return NumberItem(kind: kind, display: 'p < $s', spoken: 'p less than ${decimalWords(s)}', values: [double.parse(s)]);
      case 'fraction':
      default:
        const fr = [(1, 2, 'one half'), (1, 3, 'one third'), (2, 3, 'two thirds'), (1, 4, 'one quarter'), (3, 4, 'three quarters'), (2, 5, 'two fifths')];
        final (a, b, w) = fr[_r.nextInt(fr.length)];
        return NumberItem(kind: 'fraction', display: '$a/$b', spoken: w, values: [a.toDouble(), b.toDouble()]);
    }
  }
}

/// 从听写答案里读出数值（依次）：认识千分位、负号、范围（1980-2020）、科学计数法（3x10^-4、3e-4、3×10⁻⁴）、
/// million/billion、分数（2/3 读成 2 和 3）。
List<double> parseNumbers(String input) {
  const supMap = {'⁻': '-', '⁰': '0', '¹': '1', '²': '2', '³': '3', '⁴': '4', '⁵': '5', '⁶': '6', '⁷': '7', '⁸': '8', '⁹': '9'};
  var s = input.toLowerCase();
  // 10⁻⁴ → 10^-4；单位里的 km²、m³ 不是指数
  s = s.replaceAllMapped(RegExp(r'10([⁻⁰¹²³⁴⁵⁶⁷⁸⁹]+)'), (m) => '10^${m[1]!.split('').map((c) => supMap[c]).join()}');
  s = s.replaceAll(RegExp('[²³]'), '');
  s = s.replaceAll(RegExp('[−–—]'), '-').replaceAll('×', 'x');
  // 数字之间的连字符是范围，不是负号
  s = s.replaceAllMapped(RegExp(r'(\d)\s*-\s*(?=\d)'), (m) => '${m[1]} to ');
  final out = <(int, double)>[];
  final sci = RegExp(r'(-?\d+(?:\.\d+)?)\s*(?:x|\*)\s*10\s*\^?\s*(-?\d+)|(-?\d+(?:\.\d+)?)e(-?\d+)');
  for (final m in sci.allMatches(s)) {
    final a = double.parse(m[1] ?? m[3]!), e = int.parse(m[2] ?? m[4]!);
    out.add((m.start, a * pow(10, e)));
  }
  s = s.replaceAllMapped(sci, (m) => ' ' * m[0]!.length);
  final plain = RegExp(r'-?\d{1,3}(?:,\d{3})+(?:\.\d+)?|-?\d+(?:\.\d+)?|-?\.\d+');
  for (final m in plain.allMatches(s)) {
    var v = double.parse(m[0]!.replaceAll(',', '').replaceFirstMapped(RegExp(r'^(-?)\.'), (g) => '${g[1]}0.'));
    final tail = s.substring(m.end);
    // 单个字母 m、k 是单位（米、开尔文），不当成百万、千
    final scale = RegExp(r'^\s*(thousand|million|billion|bn\b)').firstMatch(tail);
    if (scale != null) {
      v *= switch (scale[1]) { 'thousand' => 1e3, 'million' => 1e6, _ => 1e9 };
    }
    out.add((m.start, v));
  }
  out.sort((a, b) => a.$1.compareTo(b.$1));
  return [for (final (_, v) in out) v];
}

/// 听写的数值对不对（顺序一致，允许千万分之一的相对误差）。
bool numbersMatch(List<double> expected, String typed) {
  final got = parseNumbers(typed);
  if (got.length != expected.length) return false;
  for (var i = 0; i < got.length; i++) {
    final e = expected[i];
    if ((got[i] - e).abs() > 1e-7 * max(1.0, e.abs())) return false;
  }
  return true;
}

/// 从论文段落里挑适合听写的句子：8～28 个词，不含引用和图表编号。
List<String> dictationSentences(Iterable<String> paragraphs) {
  final out = <String>[];
  for (final p in paragraphs) {
    for (final s in p.replaceAll(RegExp(r'\s+'), ' ').split(RegExp(r'(?<=[.!?])\s+(?=[A-Z])'))) {
      final t = s.trim();
      final words = t.split(' ').length;
      if (words < 8 || words > 28) continue;
      if (RegExp(r'et al\.|Fig\.|Figs\.|Table \d|\(\d{4}\)|\[\d+\]|https?://|\d{4}[a-z]?\)').hasMatch(t)) continue;
      if (!RegExp(r'^[A-Z]').hasMatch(t) || !RegExp(r'[.!?]$').hasMatch(t)) continue;
      out.add(t);
    }
  }
  return out;
}
