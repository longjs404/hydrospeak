import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter_local_notifications/flutter_local_notifications.dart';
import 'package:flutter_timezone/flutter_timezone.dart';
import 'package:timezone/data/latest_all.dart' as tzdata;
import 'package:timezone/timezone.dart' as tz;

/// 每日提醒。
///  * 安卓：系统的本地定时通知（不依赖任何推送服务，国内安卓也能收到）。每次打开应用都重新排未来 14 天，
///    当天练够了就取消当天的提醒。
///  * Windows：未打包成 MSIX 的程序无法取消已排好的系统通知，所以改为应用开着时每分钟检查一次，到点弹出。
class Reminders {
  final FlutterLocalNotificationsPlugin _plugin = FlutterLocalNotificationsPlugin();
  bool _ready = false;
  bool exactAllowed = false;
  String status = '';
  Timer? _ticker;
  bool Function() isDoneToday = () => false;

  /// 点通知打开应用时回调（payload：start 每日提醒、mini 补练、weekly 周报）。
  void Function(String payload)? onOpen;
  String? _weeklyTime;
  ({String main, bool followup, String followupTime, int dailyMinutes, int streak})? _win;
  final Set<String> _shownKeys = {};

  static bool get supported => !kIsWeb && (Platform.isAndroid || Platform.isWindows);

  Future<void> init() async {
    if (!supported || _ready) return;
    tzdata.initializeTimeZones();
    try {
      final info = await FlutterTimezone.getLocalTimezone();
      tz.setLocalLocation(tz.getLocation(info.identifier));
    } catch (_) {
      tz.setLocalLocation(tz.getLocation('Asia/Shanghai'));
    }
    await _plugin.initialize(
      settings: const InitializationSettings(
        android: AndroidInitializationSettings('@mipmap/ic_launcher'),
        windows: WindowsInitializationSettings(
          appName: 'HydroSpeak',
          appUserModelId: 'Longjs.HydroSpeak',
          guid: '6f3b2a6e-8c1d-4b7e-9a51-2d4c8e7f1a90',
        ),
      ),
      onDidReceiveNotificationResponse: (r) => onOpen?.call(r.payload ?? ''),
    );
    _ready = true;
  }

  /// 第一次使用时请求通知和精确闹钟权限（安卓 13+ 需要用户同意）。
  Future<void> requestPermissions() async {
    if (!supported) return;
    await init();
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android != null) {
      await android.requestNotificationsPermission();
      exactAllowed = await android.canScheduleExactNotifications() ?? false;
      if (!exactAllowed) {
        await android.requestExactAlarmsPermission();
        exactAllowed = await android.canScheduleExactNotifications() ?? false;
      }
    }
  }

  static (int, int) parseTime(String hhmm, (int, int) fallback) {
    final p = hhmm.split(':');
    if (p.length != 2) return fallback;
    final h = int.tryParse(p[0]), m = int.tryParse(p[1]);
    if (h == null || m == null || h < 0 || h > 23 || m < 0 || m > 59) return fallback;
    return (h, m);
  }

  static int _id(DateTime day, int kind) => (day.difference(DateTime(2026)).inDays % 100000) * 10 + kind;

  Future<void> schedule({
    required String mainTime,
    required bool followup,
    required String followupTime,
    required bool doneToday,
    required int dailyMinutes,
    required int streak,
    String? weeklyTime = '21:00',
    int days = 14,
  }) async {
    _weeklyTime = weeklyTime;
    if (!supported) return;
    await init();
    if (Platform.isWindows) {
      _win = (main: mainTime, followup: followup, followupTime: followupTime, dailyMinutes: dailyMinutes, streak: streak);
      _ticker ??= Timer.periodic(const Duration(seconds: 30), (_) => _tickWindows());
      status = '电脑端：应用开着时到点弹出提醒（手机端是系统定时提醒）';
      return;
    }
    await _plugin.cancelAll();
    final android = _plugin.resolvePlatformSpecificImplementation<AndroidFlutterLocalNotificationsPlugin>();
    if (android != null) exactAllowed = await android.canScheduleExactNotifications() ?? false;
    final mode = exactAllowed ? AndroidScheduleMode.exactAllowWhileIdle : AndroidScheduleMode.inexactAllowWhileIdle;
    const details = NotificationDetails(
      android: AndroidNotificationDetails('daily', '每日练习提醒',
          channelDescription: '每天提醒你练专业英语', importance: Importance.high, priority: Priority.high),
      windows: WindowsNotificationDetails(),
    );
    final now = tz.TZDateTime.now(tz.local);
    final (mh, mm) = parseTime(mainTime, (22, 0));
    final (fh, fm) = parseTime(followupTime, (22, 45));
    var count = 0;
    for (var i = 0; i < days; i++) {
      final d = DateTime(now.year, now.month, now.day).add(Duration(days: i));
      if (i == 0 && doneToday) continue;
      final main = tz.TZDateTime(tz.local, d.year, d.month, d.day, mh, mm);
      if (main.isAfter(now)) {
        await _plugin.zonedSchedule(
          id: _id(d, 1),
          scheduledDate: main,
          notificationDetails: details,
          androidScheduleMode: mode,
          title: '该练英语啦',
          body: streak > 0 ? '已连续 $streak 天，今天 $dailyMinutes 分钟就够。' : '今天 $dailyMinutes 分钟：复习几张卡片，再说几句。',
          payload: 'start',
        );
        count++;
      }
      if (followup) {
        final f = tz.TZDateTime(tz.local, d.year, d.month, d.day, fh, fm);
        if (f.isAfter(now) && f.isAfter(main)) {
          await _plugin.zonedSchedule(
            id: _id(d, 2),
            scheduledDate: f,
            notificationDetails: details,
            androidScheduleMode: mode,
            title: '还差一点',
            body: '做个 3 分钟迷你练习，保住连续天数。',
            payload: 'mini',
          );
          count++;
        }
      }
    }
    if (weeklyTime != null) {
      final (wh, wm) = parseTime(weeklyTime, (21, 0));
      var sunday = DateTime(now.year, now.month, now.day).add(Duration(days: (7 - now.weekday) % 7));
      for (var k = 0; k < 2; k++, sunday = sunday.add(const Duration(days: 7))) {
        final at = tz.TZDateTime(tz.local, sunday.year, sunday.month, sunday.day, wh, wm);
        if (!at.isAfter(now)) continue;
        await _plugin.zonedSchedule(
          id: _id(sunday, 3),
          scheduledDate: at,
          notificationDetails: const NotificationDetails(
            android: AndroidNotificationDetails('weekly', '每周学习报告', channelDescription: '每周日晚上总结这一周的练习'),
            windows: WindowsNotificationDetails(),
          ),
          androidScheduleMode: mode,
          title: '本周学习报告',
          body: '这一周练了多久、发音和语速有没有进步，还有下周建议，都在“进度”页。',
          payload: 'weekly',
        );
        count++;
      }
    }
    status = '已安排 $count 条提醒${exactAllowed || !Platform.isAndroid ? '' : '（未获精确闹钟权限，可能晚几分钟）'}';
  }

  /// 应用是被点通知打开的话，返回那条通知的 payload。
  Future<String?> launchPayload() async {
    if (!supported) return null;
    await init();
    final d = await _plugin.getNotificationAppLaunchDetails();
    return d?.didNotificationLaunchApp == true ? d?.notificationResponse?.payload : null;
  }

  /// 立刻弹一条通知（复制即查词等用）。
  Future<void> showNow(int id, String title, String body, {String payload = ''}) async {
    if (!supported) return;
    await init();
    await _plugin.show(
      id: id,
      title: title,
      body: body,
      payload: payload,
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails('lookup', '查词', importance: Importance.defaultImportance),
        windows: WindowsNotificationDetails(),
      ),
    );
  }

  Future<void> _tickWindows() async {
    final w = _win;
    if (w == null) return;
    final now = DateTime.now();
    final hm = '${now.hour.toString().padLeft(2, '0')}:${now.minute.toString().padLeft(2, '0')}';
    final day = '${now.year}-${now.month}-${now.day}';
    if (now.weekday == DateTime.sunday && _weeklyTime != null && hm == _weeklyTime && _shownKeys.add('$day-weekly')) {
      await _plugin.show(
        id: 13,
        title: '本周学习报告',
        body: '这一周练了多久、发音和语速有没有进步，还有下周建议，都在“进度”页。',
        payload: 'weekly',
        notificationDetails: const NotificationDetails(windows: WindowsNotificationDetails()),
      );
    }
    if (isDoneToday()) return;
    Future<void> fire(String kind, String title, String body) async {
      if (!_shownKeys.add('$day-$kind')) return;
      await _plugin.show(
        id: kind == 'main' ? 11 : 12,
        title: title,
        body: body,
        notificationDetails: const NotificationDetails(windows: WindowsNotificationDetails()),
      );
    }

    if (hm == w.main) {
      await fire('main', '该练英语啦', w.streak > 0 ? '已连续 ${w.streak} 天，今天 ${w.dailyMinutes} 分钟就够。' : '今天 ${w.dailyMinutes} 分钟：复习几张卡片，再说几句。');
    } else if (w.followup && hm == w.followupTime) {
      await fire('followup', '还差一点', '做个 3 分钟迷你练习，保住连续天数。');
    }
  }

  Future<void> cancelToday() async {
    if (!supported || Platform.isWindows) return;
    await init();
    final d = DateTime.now();
    await _plugin.cancel(id: _id(DateTime(d.year, d.month, d.day), 1));
    await _plugin.cancel(id: _id(DateTime(d.year, d.month, d.day), 2));
  }

  Future<void> showTest() async {
    if (!supported) return;
    await init();
    await _plugin.show(
      id: 1,
      title: 'HydroSpeak 提醒测试',
      body: '能看到这条通知，说明提醒可以正常工作。',
      notificationDetails: const NotificationDetails(
        android: AndroidNotificationDetails('daily', '每日练习提醒', importance: Importance.high, priority: Priority.high),
        windows: WindowsNotificationDetails(),
      ),
    );
  }
}
