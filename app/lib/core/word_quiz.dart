import 'dart:math';

import 'wordbooks.dart';

/// 单词本测验的题型。
enum QuizMode { mixed, enToZh, zhToEn, spell, listen, cloze }

const quizModeNames = {
  QuizMode.mixed: '混合',
  QuizMode.enToZh: '看英文选中文',
  QuizMode.zhToEn: '看中文选英文',
  QuizMode.spell: '看中文拼写',
  QuizMode.listen: '听音拼写',
  QuizMode.cloze: '例句填空',
};

/// 一道题。选择题有 [options] 和 [answer]（正确选项的下标）；拼写题 [options] 为空，按 [spellingMatches] 判对。
class QuizQuestion {
  QuizQuestion({
    required this.mode,
    required this.word,
    required this.prompt,
    this.hint = '',
    this.options = const [],
    this.answer = -1,
  });

  final QuizMode mode;
  final BookWord word;

  /// 题面：英文词、中文释义、挖空的例句；听音题为空（播放读音）。
  final String prompt;

  /// 补充提示：例句的中文、词性、首字母。
  final String hint;
  final List<String> options;
  final int answer;

  bool get isChoice => options.isNotEmpty;

  /// 判断回答：选择题传选项下标，拼写题传输入的文字。
  bool check(Object reply) => isChoice ? reply == answer : spellingMatches('$reply', word);
}

/// 这个词能出哪些题型（没有中文就不出看中文的题，例句里找不到这个词就不出填空）。
List<QuizMode> modesFor(BookWord w) => [
      if (w.zh.isNotEmpty) QuizMode.enToZh,
      if (w.zh.isNotEmpty) QuizMode.zhToEn,
      if (w.zh.isNotEmpty) QuizMode.spell,
      QuizMode.listen,
      if (w.allExamples.any((e) => clozeOf(e.en, w.w, forms: w.forms) != null)) QuizMode.cloze,
    ];

/// 出一组题。[pool] 是要考的词，[others] 是干扰项的来源（通常是整本书，至少要有 4 个不同的词才能出选择题）。
/// 同一单元的词优先做干扰项，看起来更像，更有区分度。
List<QuizQuestion> buildQuiz(List<BookWord> pool, List<BookWord> others,
    {QuizMode mode = QuizMode.mixed, int count = 10, Random? random}) {
  final rng = random ?? Random();
  final words = [...pool]..shuffle(rng);
  final out = <QuizQuestion>[];
  for (final w in words) {
    if (out.length >= count) break;
    final can = modesFor(w);
    QuizMode? m;
    if (mode == QuizMode.mixed) {
      final choices = [...can]..shuffle(rng);
      for (final c in choices) {
        if (_feasible(c, w, others)) {
          m = c;
          break;
        }
      }
    } else if (can.contains(mode) && _feasible(mode, w, others)) {
      m = mode;
    }
    if (m == null) continue;
    final q = questionFor(m, w, others, rng);
    if (q != null) out.add(q);
  }
  return out;
}

bool _feasible(QuizMode m, BookWord w, List<BookWord> others) => switch (m) {
      QuizMode.enToZh => _distinct(others.where((o) => o.key != w.key && o.zh.isNotEmpty).map((o) => shortZh(o.zh)), shortZh(w.zh)) >= 3,
      QuizMode.zhToEn || QuizMode.cloze => _distinct(others.where((o) => o.key != w.key).map((o) => o.w), w.w) >= 3,
      _ => true,
    };

int _distinct(Iterable<String> xs, String not) => xs.where((x) => x.isNotEmpty && x != not).toSet().length;

/// 选干扰项：同单元的优先，再从其余的里随机补齐，去掉和正确答案重复的。
List<String> _distractors(BookWord w, List<BookWord> others, String Function(BookWord) label, Random rng, {int n = 3}) {
  final right = label(w);
  final same = others.where((o) => o.key != w.key && o.unit == w.unit).toList()..shuffle(rng);
  final rest = others.where((o) => o.key != w.key && o.unit != w.unit).toList()..shuffle(rng);
  final out = <String>[];
  for (final o in [...same, ...rest]) {
    final l = label(o);
    if (l.isEmpty || l == right || out.contains(l)) continue;
    out.add(l);
    if (out.length == n) break;
  }
  return out;
}

QuizQuestion? questionFor(QuizMode m, BookWord w, List<BookWord> others, Random rng) {
  QuizQuestion choice(String prompt, String hint, String right, List<String> wrong) {
    final options = [right, ...wrong]..shuffle(rng);
    return QuizQuestion(mode: m, word: w, prompt: prompt, hint: hint, options: options, answer: options.indexOf(right));
  }

  final pos = w.pos.isEmpty ? '' : '（${w.pos}）';
  switch (m) {
    case QuizMode.enToZh:
      final wrong = _distractors(w, others.where((o) => o.zh.isNotEmpty).toList(), (o) => shortZh(o.zh), rng);
      if (wrong.length < 3) return null;
      return choice(w.w, w.ipa.isEmpty ? '' : '/${w.ipa}/', shortZh(w.zh), wrong);
    case QuizMode.zhToEn:
      final wrong = _distractors(w, others, (o) => o.w, rng);
      if (wrong.length < 3) return null;
      return choice('${shortZh(w.zh, maxLen: 40)}$pos', '', w.w, wrong);
    case QuizMode.spell:
      final first = w.w.isEmpty ? '' : w.w[0];
      return QuizQuestion(
          mode: m, word: w, prompt: '${shortZh(w.zh, maxLen: 40)}$pos', hint: '首字母 $first，共 ${w.w.length} 个字符');
    case QuizMode.listen:
      return QuizQuestion(mode: m, word: w, prompt: '', hint: '听读音，拼出这个${w.isPhrase ? '词组' : '词'}');
    case QuizMode.cloze:
      for (final e in w.allExamples) {
        final c = clozeOf(e.en, w.w, forms: w.forms);
        if (c == null) continue;
        final wrong = _distractors(w, others, (o) => o.w, rng);
        if (wrong.length < 3) return null;
        return choice(c, e.zh, w.w, wrong);
      }
      return null;
    case QuizMode.mixed:
      return null;
  }
}
