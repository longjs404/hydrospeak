import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:home_widget/home_widget.dart';

import '../app_state.dart';
import '../core/util.dart';

/// 安卓桌面小组件显示的内容。
class WidgetInfo {
  WidgetInfo({required this.date, required this.streak, required this.today, required this.word, required this.wordZh});

  /// 生成这份数据的日期（yyyy-MM-dd）；小组件发现日期变了就显示“今天还没练”
  final String date;
  final String streak;
  final String today;
  final String word;
  final String wordZh;

  Map<String, String> toMap() => {'hs_date': date, 'hs_streak': streak, 'hs_today': today, 'hs_word': word, 'hs_word_zh': wordZh};
}

/// 每日一词：优先从自己的词汇本和术语卡里选（按日期轮换），没有时从内置术语表里选。
(String, String) wordOfTheDay(AppState app, DateTime now) {
  final day = DateTime(now.year, now.month, now.day).difference(DateTime(2020)).inDays;
  final cards = app.study.allCards(kinds: const ['word', 'term'], limit: 5000).where((c) => c.back.trim().isNotEmpty).toList()
    ..sort((a, b) => a.back.toLowerCase().compareTo(b.back.toLowerCase()));
  if (cards.isNotEmpty) {
    final c = cards[day % cards.length];
    return (c.back.trim(), c.front.trim());
  }
  final terms = app.content.glossary.entries..sort((a, b) => a.en.compareTo(b.en));
  if (terms.isEmpty) return ('', '');
  final t = terms[day % terms.length];
  return (t.en, t.zh);
}

WidgetInfo widgetInfo(AppState app, {DateTime? now}) {
  final t = now ?? DateTime.now();
  final streak = app.study.streak();
  final minutes = (app.study.today.seconds / 60).floor();
  final goal = app.settings.dailyMinutes;
  final due = app.study.dueCards(limit: 200).length;
  final (word, zh) = wordOfTheDay(app, t);
  return WidgetInfo(
    date: dayKey(t),
    streak: streak > 0 ? '连续 $streak 天' : (minutes > 0 ? '今天开始了' : '今天还没练'),
    today: '今天 $minutes/$goal 分钟 · 待复习 ${due >= 200 ? '200+' : due} 张',
    word: word,
    wordZh: zh,
  );
}

/// 把最新数据写给安卓桌面小组件并刷新（其它平台什么也不做）。
Future<void> updateHomeWidget(AppState app) async {
  if (kIsWeb || !Platform.isAndroid) return;
  try {
    for (final e in widgetInfo(app).toMap().entries) {
      await HomeWidget.saveWidgetData<String>(e.key, e.value);
    }
    await HomeWidget.updateWidget(qualifiedAndroidName: 'com.longjs.hydrospeak.HydroSpeakWidget');
  } on Exception {
    // 没有放小组件、或者插件不可用时忽略
  }
}
