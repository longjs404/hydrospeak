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
    String place = '',
  }) =>
      '''You are role-playing for English speaking practice. $learner
Your role: $role
The learner's role: $userRole
Goal of the conversation: $goal
${extra.isEmpty ? '' : 'Additional context: $extra\n'}${place.isEmpty ? '' : 'Setting: this takes place in $place, unless the situation clearly says otherwise. Where it matters (institutions, offices, procedures, documents, funding schemes, prices, names, customs), make it realistic for this place. If English is not the local language there, you still speak English with the learner and may use a few local terms, explaining them if the learner seems confused.\n'}Rules:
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
  /// 口语日记：纠错、改写成地道说法、值得记的表达。
  static List<ChatMsg> diaryFeedback({required String prompt, required String transcript, required int seconds}) => [
        const ChatMsg.system('You are a warm but precise American English speaking coach. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''The learner spoke for $seconds seconds on this prompt: "$prompt"
Speech-recognition transcript (may contain recognition errors; do not penalise obvious ASR mistakes):
<<<$transcript>>>
Return JSON with keys:
"corrected": the transcript with only grammar/word-choice errors fixed (keep the learner's ideas and structure),
"natural": how a fluent American researcher would say the same content naturally in speech (similar length),
"expressions": array of 3-6 {"en": useful phrase from "natural", "zh": Chinese meaning, "note": short Chinese usage tip},
"issues": array of up to 6 {"wrong": learner's phrase, "right": better phrase, "why": short Chinese explanation},
"comment": 2-3 sentences in Chinese: one specific strength, one priority to improve,
"scores": {"grammar": 1-5, "vocabulary": 1-5, "fluency": 1-5}.'''),
      ];

  /// 面试答案：按个人素材起草口语化的回答（不编造经历，缺的信息用方括号标出）。
  static List<ChatMsg> interviewAnswer({required String question, required String tip, required String profile, String target = ''}) => [
        const ChatMsg.system('You are an experienced academic career coach preparing a candidate for postdoc interviews in '
            'Europe and North America. $learner Always answer with a single JSON object.'),
        ChatMsg.user('''Interview question: "$question"
What interviewers look for (Chinese notes): $tip
Candidate's own material (facts you may use; NEVER invent achievements, numbers, names or papers that are not here; if something essential is missing, write a short placeholder in square brackets such as [your dataset]):
<<<$profile>>>
${target.isEmpty ? '' : 'Target position / group (job ad or notes):\n<<<$target>>>\n'}Write a spoken answer in natural American English that a non-native speaker can deliver confidently:
short sentences, clear signposting (First, ... The key result is ... So, ...), no rare idioms.
Return JSON with keys:
"answer": the full answer (about 130-230 words, fits the time),
"short": a 30-second version (50-70 words),
"keywords": array of 5-8 short cue phrases in the order they appear (for speaking from memory),
"zh": Chinese translation of "answer",
"notes": 1-3 Chinese tips on delivery or on what to fill in.'''),
      ];

  /// 面试答案练习后的反馈：要点覆盖、语言问题、更好的说法。
  static List<ChatMsg> answerFeedback({required String question, required String prepared, required String spoken, required int seconds}) => [
        const ChatMsg.system('You are a postdoc interview coach giving concise, actionable feedback. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''Question: "$question"
Prepared answer (reference; the learner does not need to repeat it word for word):
<<<$prepared>>>
What the learner actually said in $seconds seconds (speech-recognition transcript, may contain recognition errors):
<<<$spoken>>>
Return JSON with keys:
"covered": array of key points from the prepared answer that were conveyed,
"missed": array of key points that were missing,
"issues": array of up to 6 {"wrong": phrase, "right": better phrase, "why": short Chinese reason},
"better": 2-3 sentences showing how to say the weakest part better,
"comment": 2-3 sentences in Chinese (one strength, one priority),
"scores": {"content": 1-5, "language": 1-5, "fluency": 1-5}.'''),
      ];

  /// 汇报讲稿：按幻灯片上的文字写这一页要说的话。
  static List<ChatMsg> slideScripts({required String title, required List<String> slides, required int minutes, String context = ''}) => [
        const ChatMsg.system('You write spoken presentation scripts for scientific talks in natural American English. '
            '$learner Always answer with a single JSON object.'),
        ChatMsg.user('''Talk title: "$title" (total length about $minutes minutes, ${slides.length} slides).
${context.isEmpty ? '' : 'Extra context from the speaker:\n<<<$context>>>\n'}Text extracted from each slide (may be fragmentary):
${jsonEncode(slides)}
Write what the speaker should SAY for each slide: conversational, short sentences, signposting and transitions between slides,
explain figures ("On the left, ... What you can see here is ..."), do not just read the bullet points.
Budget words for about 140 words per minute overall, more for content-heavy slides and fewer for title/thank-you slides.
Return {"slides": [{"script": "...", "seconds": estimated seconds, "terms": [key technical terms on this slide]}]} with exactly ${slides.length} items.'''),
      ];

  /// 汇报排练：一页讲解的反馈。
  static List<ChatMsg> slideFeedback(
          {required String slide, required String script, required String spoken, required int seconds, required int target}) =>
      [
        const ChatMsg.system('You are a presentation coach for scientists. $learner Always answer with a single JSON object.'),
        ChatMsg.user('''Slide text: <<<$slide>>>
${script.isEmpty ? '' : 'Planned script: <<<$script>>>\n'}What the speaker said in $seconds seconds (target about $target seconds), speech-recognition transcript:
<<<$spoken>>>
Return JSON with keys:
"comment": 2-3 sentences in Chinese about clarity, structure and timing,
"issues": array of up to 5 {"wrong": phrase, "right": better phrase, "why": short Chinese reason},
"better": a better spoken version of this slide (similar length, natural American English).'''),
      ];

  /// 汇报后的听众提问。
  static List<ChatMsg> audienceQuestions({required String title, required String content, int n = 6}) => [
        const ChatMsg.system('You simulate a critical but fair academic audience in hydrology and climate science. '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''A researcher just gave a talk titled "$title". Content of the slides:
<<<$content>>>
Write $n questions the audience or a hiring committee would likely ask (mix: clarification, methods, data, limitations, implications, future work).
Return {"questions": [{"q": question in English, "zh": Chinese translation, "hint": short Chinese hint on how to answer}]}.'''),
      ];

  /// 论文播客：两位主持人用美式英语聊一篇论文。
  static List<ChatMsg> podcastScript({required String title, required String content, int minutes = 5}) => [
        const ChatMsg.system('You write engaging two-host science podcast scripts in natural spoken American English. '
            '$learner Always answer with a single JSON object.'),
        ChatMsg.user('''Make a $minutes-minute podcast episode (about ${minutes * 140} words) about this paper for a hydrology PhD student who wants to
learn how experts TALK about such research. Host A (Amy, female) explains; host B (Ben, male) asks the questions a smart listener would ask.
Cover: the problem and why it matters, data and method in plain words, key findings with one or two numbers, limitations, and what it means.
Use the paper's key technical terms naturally and briefly explain the hardest ones. Only use facts from the material below.
Paper: "$title"
Material:
<<<$content>>>
Return {"lines": [{"speaker": "A" or "B", "en": one turn (1-3 sentences), "zh": Chinese translation}], "terms": [{"en": term, "zh": Chinese}]}.'''),
      ];

  // ---------------- 错误档案专项 ----------------

  /// 按学习者真实犯过的错出针对练习：用英文说（看中文）或改错（看有错的英文）。
  static List<ChatMsg> mistakeDrill({required String category, required List<Map<String, String>> examples, int n = 6}) => [
        const ChatMsg.system("You are an English coach who designs short targeted drills from a learner's real mistakes. $learner "
            'Always answer with a single JSON object.'),
        ChatMsg.user('''Error type: $category
The learner's real mistakes of this type (wrong -> correct):
${jsonEncode(examples)}
Write $n NEW practice items that target the same underlying problems (not copies of the examples). Topics: the learner's research life (hydrology, climate data, models, fieldwork, conferences, lab life) and daily life abroad.
Mix two types:
- "say": a Chinese sentence the learner must say in English; the natural English version must require the target point.
- "fix": an English sentence containing exactly one error of this type, for the learner to say or type correctly.
Keep sentences short enough to say in one breath (8-18 words).
Return JSON: {"items": [{"type": "say" or "fix", "prompt": the Chinese sentence (say) or the faulty English sentence (fix), "answer": one natural correct English version, "point": one short Chinese sentence naming the target point}]}'''),
      ];

  /// 批改一道专项练习（口头回答来自语音识别，不扣识别错误的分）。
  static List<ChatMsg> gradeDrill({required String type, required String prompt, required String reference, required String attempt}) => [
        const ChatMsg.system('You are a fair English coach grading one short drill item. $learner Always answer with a single JSON object.'),
        ChatMsg.user('''Item type: $type (${type == 'fix' ? 'correct the faulty English sentence' : 'say the Chinese sentence in English'})
Prompt: <<<$prompt>>>
Reference answer: <<<$reference>>>
Learner's answer (may come from speech recognition; ignore punctuation, capitalisation and obvious recognition slips): <<<$attempt>>>
Accept any natural, correct version that keeps the meaning, even if it differs from the reference. Mark it wrong only if the target point is wrong or there is a real error.
Return JSON: {"correct": true or false, "better": the learner's answer fixed and made natural (or the reference if it was empty or off-topic), "why": one short Chinese sentence (praise the point briefly if correct; explain the error if wrong)}'''),
      ];

  /// 写作找错：邮件、论文段落等。
  static List<ChatMsg> writingCheck(String text) => [
        const ChatMsg.system('You are a careful academic English editor for a non-native researcher. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''Check this English text written by the learner (an email, a paragraph of a paper, a message, etc.):
<<<$text>>>
Find real errors and clearly unnatural wording (not mere style preferences). For each, quote the learner's exact words.
Return JSON with keys:
"corrections": array of up to 12 {"wrong": exact words from the text, "better": corrected wording, "why": short Chinese explanation, "category": one of grammar/word_choice/collocation/article/tense/preposition/plural/politeness/other},
"revised": the full text with all corrections applied (keep the learner's meaning, structure and tone),
"summary": 1-2 Chinese sentences: overall quality and the most frequent problem.'''),
      ];

  // ---------------- 学术句型 ----------------

  /// 用句型说一句自己的研究：判断用得对不对、改得自然。
  static List<ChatMsg> patternUse({required String template, required String example, required String attempt}) => [
        const ChatMsg.system('You are an academic English coach. $learner Always answer with a single JSON object.'),
        ChatMsg.user('''Sentence pattern: "$template"
Example: "$example"
The learner tried to use this pattern to say something about their own research (may come from speech recognition; ignore obvious recognition slips):
<<<$attempt>>>
Return JSON with keys:
"ok": true if the pattern is used correctly and the sentence is understandable,
"better": the learner's sentence corrected and made natural, still using the pattern,
"zh": Chinese translation of "better",
"why": one or two short Chinese sentences: what was good, what was fixed.'''),
      ];

  /// 用一个词或搭配造句：判断用得对不对、改自然，再给两个例句。
  static List<ChatMsg> wordUse({required String word, required String meaning, required String example, required String attempt}) => [
        const ChatMsg.system('You are an academic English coach. $learner Always answer with a single JSON object.'),
        ChatMsg.user('''Target word or phrase: "$word"${meaning.isEmpty ? '' : ' (Chinese meaning: $meaning)'}
${example.isEmpty ? '' : 'Example from a paper: "$example"\n'}The learner wrote or said a sentence using it (may come from speech recognition; ignore obvious recognition slips):
<<<$attempt>>>
Return JSON with keys:
"ok": true if the target is used correctly (meaning, grammar pattern, collocation) and the sentence is understandable,
"better": the learner's sentence corrected and made natural, still using the target,
"zh": Chinese translation of "better",
"why": one or two short Chinese sentences: what was good, what was fixed; mention the usual collocation or grammar pattern of the target,
"more": a list of two more short natural example sentences using the target (one academic, one from everyday work or life if the word allows).'''),
      ];

  /// 生活场景：用这些词再编一段对话（另一个情况、另一种说法）。
  static List<ChatMsg> lifeDialogue({required String scene, required List<String> words, String place = ''}) => [
        const ChatMsg.system('You write short, natural everyday English dialogues for a Chinese postdoc who has just moved abroad. '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''Scene: $scene${place.isEmpty ? '' : ' (in $place)'}
Write a new dialogue of 8 to 12 short lines between "You" (the postdoc) and the other person. Make it a slightly different situation from the obvious one (a small problem, a follow-up question or a misunderstanding), so the learner hears more ways to say things.
Use as many of these words or phrases naturally as you can: ${words.join(', ')}.
Return JSON: {"title": a short Chinese title for the situation, "lines": [{"who": speaker name, "en": the line, "zh": Chinese translation}], "used": the target words you used}'''),
      ];

  // ---------------- 写作 ----------------

  /// 写作任务（邮件、消息）：按任务要求打分、改错，给范文和值得学的表达。
  static List<ChatMsg> writingTask({required String task, required String points, required String tone, required String text}) => [
        const ChatMsg.system('You are a supportive but exacting English writing tutor for a Chinese postdoc working abroad. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''Writing task (Chinese): $task
Points the text should cover (Chinese): $points
Expected tone: $tone
The learner wrote:
<<<$text>>>
Return JSON with keys:
"scores": {"content": 1-5 (covers the points, clear purpose), "tone": 1-5 (politeness and register fit the reader), "language": 1-5 (grammar and word choice)},
"comment": 2-3 Chinese sentences: one concrete strength, the most important thing to improve,
"covered": Chinese list of the required points the text covers,
"missed": Chinese list of required points that are missing or unclear,
"issues": up to 10 {"wrong": exact words from the learner's text, "right": better wording, "why": short Chinese explanation, "category": one of grammar/word_choice/collocation/article/tense/preposition/plural/politeness/other},
"corrected": the learner's text with only the necessary corrections (keep their structure and voice),
"model": the version a fluent colleague would send (natural and concise, same facts; keep placeholders like [date] for facts you do not know),
"expressions": 3-6 {"en": a reusable phrase from the model, "zh": Chinese meaning, "note": short Chinese usage tip}'''),
      ];

  /// 帮我写：用中文说想写什么，写成英文邮件或消息。
  static List<ChatMsg> writeFor({required String intent, required String to, required String tone, required String genre}) => [
        const ChatMsg.system('You write clear, natural English emails and messages for a Chinese postdoc working abroad. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''What the learner wants to say (Chinese or mixed):
<<<$intent>>>
Recipient: $to. Tone: $tone. Type: $genre.
Write it the way a fluent, polite colleague would. Do not invent facts; put anything unknown in square brackets, e.g. [date].
Return JSON with keys:
"subject": email subject line (empty string for a chat message),
"text": the full message,
"alt": a shorter, slightly more casual alternative,
"expressions": 3-5 {"en": a phrase used in the text, "zh": Chinese meaning, "note": when to use it},
"note": one Chinese sentence about tone or workplace culture worth knowing here.'''),
      ];

  /// 读后写摘要：对照原文看要点、准确性、是否用自己的话。
  static List<ChatMsg> summaryFeedback({required String title, required String source, required String summary}) => [
        const ChatMsg.system('You are an academic writing tutor. $learner Always answer with a single JSON object.'),
        ChatMsg.user('''Paper: "$title"
Text the learner read (may be shortened):
<<<$source>>>
The learner's summary in their own words:
<<<$summary>>>
Return JSON with keys:
"scores": {"content": 1-5 (key points captured, nothing wrong), "language": 1-5 (grammar, academic register), "paraphrase": 1-5 (own words rather than copied phrases)},
"comment": 2-3 Chinese sentences,
"covered": Chinese list of key points the summary captures,
"missed": Chinese list of important points that are missing or misrepresented,
"copied": list of phrases of five or more words copied verbatim from the text, if any,
"issues": up to 8 {"wrong","right","why","category"} as in an editor's markup (category: grammar/word_choice/collocation/article/tense/preposition/plural/politeness/other),
"corrected": the learner's summary with necessary corrections only,
"model": a model summary of similar length (3-5 sentences),
"expressions": 3-5 {"en","zh","note"} phrases useful for summarising papers, e.g. "The authors show that ...".'''),
      ];

  /// 改写练习：意思是否一致、和原句是否够不同、语法对不对，再给几种改法。
  static List<ChatMsg> paraphraseCheck({required String original, required String attempt}) => [
        const ChatMsg.system('You are an academic English coach teaching paraphrasing (rewriting in one\'s own words to avoid plagiarism). '
            '$learner Always answer with a single JSON object.'),
        ChatMsg.user('''Original sentence: "$original"
The learner's paraphrase:
<<<$attempt>>>
Return JSON with keys:
"same_meaning": true/false,
"different_enough": true/false (wording and structure changed substantially, not just one or two words swapped),
"grammar_ok": true/false,
"comment": 1-2 Chinese sentences,
"corrected": the learner's paraphrase with errors fixed (keep their approach),
"versions": 3 {"en": a good paraphrase, "how": Chinese name of the technique, e.g. 换同义词, 主动变被动, 名词化, 调整语序, 拆句或合句}.'''),
      ];

  /// 限时阅读：出理解题（主旨、细节、推断）。
  static List<ChatMsg> readingQuestions({required String text, int n = 3}) => [
        const ChatMsg.system('You write reading-comprehension questions for researchers reading English papers. '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''Text:
<<<$text>>>
Write $n multiple-choice questions in English: one on the main idea, one on a specific detail (a number, method or finding), one that needs inference. Each has 4 options with exactly one correct; keep options short.
Return JSON: {"questions": [{"q": question, "options": [4 strings], "answer": index 0-3 of the correct option, "why": short Chinese explanation}]}'''),
      ];

  /// 即兴应答：准备几秒后限时回答一个问题，看结构和语言。
  static List<ChatMsg> impromptuFeedback({required String question, required String transcript, required int seconds}) => [
        const ChatMsg.system('You are a speaking coach preparing a Chinese researcher for conversations at work and conferences abroad. '
            '$learner Always answer with a single JSON object.'),
        ChatMsg.user('''After a few seconds to prepare, the learner answered this question in $seconds seconds: "$question"
Speech-recognition transcript (ignore obvious recognition errors):
<<<$transcript>>>
A good short answer gives a direct answer first, one reason, one concrete example, and a brief wrap-up.
Return JSON with keys:
"scores": {"content": 1-5 (direct, relevant, concrete), "language": 1-5, "fluency": 1-5},
"comment": 2-3 Chinese sentences: one strength, the top priority,
"covered": Chinese list of the parts of a good answer the learner managed (直接回答, 理由, 例子, 收尾),
"missed": Chinese list of parts that were missing or weak,
"issues": up to 6 {"wrong","right","why"},
"corrected": the transcript with grammar and word choice fixed only,
"natural": a natural spoken answer of 60-100 words a fluent researcher might give, keeping the learner's ideas where possible,
"expressions": 3-5 {"en","zh","note"} phrases useful for this kind of question.'''),
      ];

  /// 从一篇论文里挑值得学的句型。
  static List<ChatMsg> paperPatterns({required String title, required String content, int n = 8}) => [
        const ChatMsg.system('You are an academic English coach who collects reusable sentence patterns from papers. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''Paper: "$title"
Text (may be shortened):
<<<$content>>>
Pick $n sentences from this text whose structure is worth reusing in the learner's own papers and talks. Prefer varied functions.
Return JSON: {"patterns": [{"function": one of context/gap/aim/method/result/compare/cause/limit, "template": the reusable pattern with the topic words replaced by X, Y, N (e.g. "X accounts for N% of Y"), "sentence": the original sentence copied exactly from the text, "zh": Chinese meaning of the template}]}'''),
      ];

  // ---------------- 进步时间胶囊 ----------------

  /// 给一段一分钟自我介绍估分（像雅思口语的 1-9 分，只估三项，发音另由评测给分）。
  static List<ChatMsg> capsuleReview({required String prompt, required String transcript, required int seconds, required double wpm, required double fillerRate}) => [
        const ChatMsg.system('You are an experienced English speaking examiner. $learner Always answer with a single JSON object.'),
        ChatMsg.user('''Task given to the learner: "$prompt"
They spoke for $seconds seconds (about ${wpm.round()} words per minute, ${fillerRate.toStringAsFixed(1)} filler words per 100 words).
Speech-recognition transcript (may contain recognition errors; do not penalise obvious ASR slips):
<<<$transcript>>>
Estimate bands on the IELTS speaking scale (1-9, halves allowed) for three criteria only: fluency and coherence, lexical resource, grammatical range and accuracy. Do not rate pronunciation.
Return JSON: {"fluency": number, "vocabulary": number, "grammar": number, "comment": 2-3 Chinese sentences (one concrete strength, one priority), "corrected": the transcript with errors fixed, keeping the learner's content}'''),
      ];

  /// 对比同一个题目前后两次录音。
  static List<ChatMsg> capsuleCompare({required String prompt, required String earlier, required String later, required String earlierStats, required String laterStats}) => [
        const ChatMsg.system('You are an encouraging but honest English speaking coach. $learner Always answer with a single JSON object.'),
        ChatMsg.user('''The learner recorded the same task twice, some months apart: "$prompt"
Earlier ($earlierStats):
<<<$earlier>>>
Later ($laterStats):
<<<$later>>>
Compare them concretely (vocabulary, structure, grammar, fluency). Quote short examples.
Return JSON: {"better": array of 2-4 Chinese points on what improved, "same": array of 1-3 Chinese points on what has not changed yet, "focus": one Chinese sentence: the single most useful focus for next month}'''),
      ];

  // ---------------- 导入真实对话 ----------------

  /// 复盘一段真实会议、面试或谈话的文字记录：学习者的错、别人值得学的说法、被问到的问题。
  static List<ChatMsg> transcriptReview({required String transcript, String me = ''}) => [
        const ChatMsg.system('You are an English speaking coach reviewing a real conversation the learner took part in. $learner '
            'Always answer with a single JSON object.'),
        ChatMsg.user('''Transcript of a real meeting, interview or conversation (from meeting software or speech recognition; speaker labels may be present, recognition errors are likely):
<<<$transcript>>>
The learner is ${me.trim().isEmpty ? 'the non-native speaker who seems to be the Chinese PhD candidate or postdoc' : 'the speaker labelled or named "${me.trim()}"'}.
Return JSON with keys:
"summary": 2-3 Chinese sentences on how the learner communicated,
"corrections": array of up to 10 {"wrong": the learner's exact words, "better": a natural version, "why": short Chinese reason, "category": one of grammar/word_choice/collocation/article/tense/preposition/plural/politeness/fluency/other},
"expressions": array of up to 8 {"en": a useful expression used by the OTHER speakers, "zh": Chinese meaning, "note": short Chinese tip on when to use it},
"questions": array of up to 6 {"q": a question the learner was asked (in English), "zh": Chinese meaning, "better": a concise, natural answer based only on what the learner actually said (never invent facts; use [brackets] for missing details)},
"next": one Chinese sentence: what to practise next.'''),
      ];
}
