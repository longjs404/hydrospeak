import 'dart:convert';

import 'llm.dart';

/// 所有提示词集中在这里。学习者：水文气象方向的中国博士生，准备出国做博后；目标口音：美式英语。
abstract final class Prompts {
  static const learner =
      'The learner is a Chinese PhD student in hydrometeorology (AI + hydrology, Tibetan Plateau, frozen ground, '
      'mountain precipitation) preparing for a postdoc abroad. Target accent: American English. '
      'Explanations for the learner must be in simplified Chinese; English examples must be natural and idiomatic.';

  /// 划词释义：优先给水文气象领域的含义。
  static List<ChatMsg> define(String word, String sentence, {String glossaryHint = ''}) => [
        const ChatMsg.system('You are a bilingual (English-Chinese) terminology assistant for hydrology and meteorology. '
            '$learner Always answer with a single JSON object.'),
        ChatMsg.user('''Explain the English expression "$word" as it is used in this sentence from a scientific paper:
"$sentence"
${glossaryHint.isEmpty ? '' : 'Glossary hint (standard Chinese term): $glossaryHint\n'}Return JSON with keys:
"term" (the expression in dictionary form), "pos" (part of speech, Chinese, e.g. 名词),
"zh" (the standard Chinese term used in hydrology/meteorology papers; if the word is a false friend, give the domain meaning),
"meaning" (one-sentence Chinese explanation of the meaning in this context),
"ipa" (American IPA, e.g. /ˌhaɪdrəˈlɑːdʒɪkəl/), "stress" (syllables with the stressed one in capitals, e.g. hy-dro-LOG-i-cal),
"collocations" (array of 2-4 common collocations in papers), "note" (Chinese tip on usage or pitfalls, may be empty).'''),
      ];

  /// 长难句拆解。
  static List<ChatMsg> explainSentence(String sentence) => [
        const ChatMsg.system('You are an academic English tutor for hydrometeorology researchers. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''Analyse this sentence from a scientific paper:
"$sentence"
Return JSON with keys:
"zh" (faithful Chinese translation using standard hydrology/meteorology terms),
"core" (the main clause reduced to subject + verb + object, in English),
"parts" (array of objects {"text": exact English fragment, "role": grammatical role in Chinese, e.g. 主语/谓语/定语从句/非谓语/状语, "zh": Chinese meaning}),
"simpler" (the same idea rewritten in simpler English that the learner could say aloud in a talk),
"terms" (array of {"en", "zh"} for domain terms in the sentence),
"points" (array of 1-3 short Chinese notes on grammar or useful patterns, e.g. hedging, passive voice).'''),
      ];

  /// 中文 → 适合当前场景的英文说法（卡壳求助）。
  static List<ChatMsg> stuckHelp(String chinese, {String context = ''}) => [
        const ChatMsg.system('You help a non-native speaker who got stuck while speaking English. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''The learner wants to say (in Chinese or mixed language): "$chinese"
${context.isEmpty ? '' : 'Conversation context: $context\n'}Give 2-3 natural spoken English ways to say it, from simple to more academic.
Return JSON: {"options": [{"en": "...", "note": "very short Chinese note on tone/usage"}]}'''),
      ];

  /// 论文口头复述评价。
  static List<ChatMsg> retellEval({
    required String title,
    required String reference,
    required String transcript,
    required int seconds,
  }) =>
      [
        const ChatMsg.system('You are a demanding but supportive academic English speaking coach. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''The learner read the paper "$title" and then retold it aloud in English for $seconds seconds.
Reference content of the paper (abstract or Chinese notes):
"""$reference"""
Speech-to-text transcript of the learner (may contain recognition errors; ignore pure transcription noise):
"""$transcript"""
Evaluate. Return JSON with keys:
"score" (0-100 overall), "content_score" (0-100: coverage and accuracy of key points), "language_score" (0-100),
"covered" (array of key points the learner covered, Chinese), "missed" (array of important points that were missed, Chinese),
"issues" (array of {"wrong": learner's phrase, "better": natural academic phrasing, "why": short Chinese reason, "category": one of grammar/word_choice/collocation/article/tense/pronunciation/other}),
"model_answer" (a 90-130 word spoken-style English summary the learner can shadow),
"advice" (one or two Chinese sentences with the most useful next step).'''),
      ];

  /// 角色扮演的系统设定。
  static String roleplaySystem({
    required String role,
    required String userRole,
    required String goal,
    String extra = '',
  }) =>
      '''You are role-playing for English speaking practice. $learner
Your role: $role
The learner's role: $userRole
Goal of the conversation: $goal
${extra.isEmpty ? '' : 'Additional context: $extra\n'}Rules:
- Stay in character and speak naturally, like a real person in this situation (American English, spoken style).
- Keep each reply short: 1-3 sentences, at most about 45 words, so the learner gets many turns.
- Usually end with a question or a natural prompt that keeps the learner talking.
- Do not correct the learner during the conversation; feedback comes at the end.
- If the learner's message is unclear (speech recognition errors), guess the most likely meaning and continue.
- Never use markdown, lists or emojis; output only what you would say aloud.''';

  /// 对话结束后的反馈。
  static List<ChatMsg> roleplayFeedback({required String scenario, required List<Map<String, String>> turns}) => [
        const ChatMsg.system('You are an English speaking coach giving feedback after a role-play. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''Scenario: $scenario
Transcript (learner lines come from speech recognition and may contain recognition errors; ignore pure noise):
${jsonEncode(turns)}
Return JSON with keys:
"score" (0-100), "summary" (2-3 Chinese sentences: how it went overall),
"strengths" (array of 1-3 short Chinese points),
"corrections" (array of up to 8 {"wrong": the learner's original phrase, "better": a natural version, "why": short Chinese reason, "category": one of grammar/word_choice/collocation/article/tense/fluency/politeness/other}),
"phrases" (array of 3-6 {"en": useful natural phrase for this situation, "zh": Chinese meaning}),
"next" (one Chinese sentence: what to practise next time).'''),
      ];

  /// 术语补全：中文标准名、音标、重音、搭配。
  static List<ChatMsg> enrichTerms(List<Map<String, String>> items) => [
        const ChatMsg.system('You are a hydrology and meteorology terminology expert and pronunciation coach. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''For each English term below (with an example sentence from the learner's own literature), return
{"items": [{"term": same as input, "zh": standard Chinese term as used in Chinese hydrology/meteorology journals,
"ipa": American IPA, "stress": syllables with the stressed syllable in capitals (e.g. PER-ma-frost, hy-DROL-o-gy),
"collocations": array of 2-3 common collocations, "note": short Chinese note (pronunciation pitfall or usage), "keep": true if this is a useful domain term or collocation, false if it is generic or noise}]}
Terms:
${jsonEncode(items)}'''),
      ];

  /// 翻译整句（收藏卡片时生成中文提示）。
  static List<ChatMsg> translate(String en) => [
        const ChatMsg.system('Translate English scientific text into fluent Chinese using standard hydrology/meteorology '
            'terminology. Output only the translation.'),
        ChatMsg.user(en),
      ];

  /// 生词按上下文给出最贴切的简短中文释义（写入 PDF 标注、高亮悬停时显示）。
  static List<ChatMsg> vocabGloss(List<Map<String, String>> items) => [
        const ChatMsg.system('You are a bilingual (English-Chinese) dictionary editor for hydrology and meteorology papers. '
            '$learner Always answer with a single JSON object.'),
        ChatMsg.user('''For each word or term below, give the ONE Chinese meaning that fits its example sentence from a
scientific paper, as short as a dictionary gloss (at most 12 Chinese characters, with part of speech for single words,
e.g. "v. 加剧"; standard Chinese terminology for domain terms, e.g. "蒸散发"). Return
{"items": [{"key": same as input, "zh": the short gloss}]}
Items:
${jsonEncode(items)}'''),
      ];

  /// 批量翻译（英中英朗读时补中文）：返回 {"items": [与输入一一对应的中文]}。
  static List<ChatMsg> translateBatch(List<String> en) => [
        const ChatMsg.system('Translate English into fluent, concise Chinese using standard hydrology/meteorology '
            'terminology. Always answer with a single JSON object.'),
        ChatMsg.user('''Translate each item; keep the order and the number of items.
Return {"items": ["中文1", "中文2", ...]}
Items:
${jsonEncode(en)}'''),
      ];
}
