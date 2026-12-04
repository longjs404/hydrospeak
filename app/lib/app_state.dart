import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:path_provider/path_provider.dart';
import 'package:uuid/uuid.dart';

import 'core/content.dart';
import 'core/db.dart';
import 'core/events.dart';
import 'core/projector.dart';
import 'core/settings.dart';
import 'core/study.dart';
import 'core/sync.dart';
import 'core/util.dart';
import 'services/audio.dart';
import 'services/hub.dart';
import 'services/hub_connection.dart';
import 'services/llm.dart';
import 'services/reminders.dart';
import 'services/speech.dart';

class SecureSecretStore implements SecretStore {
  final FlutterSecureStorage _s = const FlutterSecureStorage();

  @override
  Future<String?> read(String key) => _s.read(key: key);

  @override
  Future<void> write(String key, String value) => _s.write(key: key, value: value);
}

/// 整个应用的依赖都在这里组装，界面通过 Provider 取用。
class AppState extends ChangeNotifier {
  AppState._({
    required this.db,
    required this.log,
    required this.study,
    required this.settings,
    required this.sync,
    required this.content,
    required this.llm,
    required this.speech,
    required this.reminders,
    required this.recorder,
    required this.player,
    required this.platform,
    required this.connection,
  }) {
    log.addListener(_onLocalChange);
    settings.addListener(notifyListeners);
    sync.addListener(notifyListeners);
  }

  final AppDatabase db;
  final EventLog log;
  final Study study;
  final Settings settings;
  final SyncService sync;
  final Content content;
  final LlmRouter llm;
  final SpeechRouter speech;
  final Reminders reminders;
  final VoiceRecorder recorder;
  final VoicePlayer player;
  final String platform;
  final HubConnection connection;

  static String get platformName => Platform.isAndroid ? 'android' : (Platform.isWindows ? 'windows' : Platform.operatingSystem);

  static Future<AppState> create() async {
    final support = await getApplicationSupportDirectory();
    final cache = Directory('${(await getTemporaryDirectory()).path}/hydrospeak_tts');
    final db = AppDatabase.open('${support.path}/hydrospeak.db');
    var deviceId = db.meta('device_id');
    if (deviceId == null) {
      deviceId = '${platformName.substring(0, 3)}-${const Uuid().v4()}';
      db.setMeta('device_id', deviceId);
    }
    final log = EventLog(db, Projector(db), deviceId: deviceId);
    final settings = Settings(db, log, SecureSecretStore());
    await settings.load();
    if (settings.deviceName.isEmpty) {
      settings.setLocal('device_name', Platform.isAndroid ? '手机' : '电脑 ${Platform.localHostname}');
    }
    final content = Content.fromJson(
      glossary: await rootBundle.loadString('assets/content/glossary.json'),
      scenarios: await rootBundle.loadString('assets/content/scenarios.json'),
      drills: await rootBundle.loadString('assets/content/drills.json'),
    );
    final connection = HubConnection(settings);
    final state = AppState._(
      db: db,
      log: log,
      study: Study(db, log),
      settings: settings,
      sync: SyncService(db: db, log: log, settings: settings, platform: platformName, client: connection.client),
      connection: connection,
      content: content,
      llm: LlmRouter(() => buildLlmProviders(settings.providers)),
      speech: SpeechRouter(() => settings.providers, cacheDir: cache),
      reminders: Reminders(),
      recorder: VoiceRecorder(),
      player: VoicePlayer(),
      platform: platformName,
    );
    return state;
  }

  /// 测试用：内存数据库、内存密钥，不碰任何插件。
  static AppState test({required Content content, AppDatabase? db, String deviceId = 'test-device', SecretStore? secrets}) {
    final d = db ?? AppDatabase.memory();
    final log = EventLog(d, Projector(d), deviceId: deviceId);
    final settings = Settings(d, log, secrets ?? MemorySecretStore());
    final connection = HubConnection(settings);
    return AppState._(
      db: d,
      log: log,
      study: Study(d, log),
      settings: settings,
      sync: SyncService(db: d, log: log, settings: settings, platform: 'test', client: connection.client),
      connection: connection,
      content: content,
      llm: LlmRouter(() => buildLlmProviders(settings.providers)),
      speech: SpeechRouter(() => settings.providers),
      reminders: Reminders(),
      recorder: VoiceRecorder(),
      player: VoicePlayer(),
      platform: 'test',
    );
  }

  /// 启动后：同步、安排提醒。
  Future<void> startBackground() async {
    reminders.isDoneToday = () => study.doneToday(settings.dailyMinutes);
    sync.start();
    unawaited(sync.syncNow(quiet: true).then((_) => rescheduleReminders()));
    await rescheduleReminders();
  }

  void _onLocalChange() {
    sync.scheduleSoon();
    if (study.doneToday(settings.dailyMinutes)) {
      unawaited(reminders.cancelToday());
    }
    notifyListeners();
  }

  Future<void> rescheduleReminders() async {
    try {
      await reminders.schedule(
        mainTime: settings.reminderTime,
        followup: settings.followupEnabled,
        followupTime: settings.followupTime,
        doneToday: study.doneToday(settings.dailyMinutes),
        dailyMinutes: settings.dailyMinutes,
        streak: study.streak(),
      );
    } catch (e) {
      reminders.status = '提醒安排失败：$e';
    }
  }

  HubClient? hub() => sync.client();

  /// 当前通往 Hub 的线路（直连某地址或 OSS 中转）。
  String get hubRoute => connection.routeLabel;

  /// 朗读：先用云端合成（可缓存），全部失败时用系统朗读引擎。
  Future<void> speak(String text, {bool male = false, double? rate, String? tag}) async {
    final r = rate ?? settings.speechRate;
    final f = await speech.ttsFile(text, male: male, rate: r);
    if (f != null) {
      final providerRate = speech.ttsProviders().firstOrNull?.supportsRate ?? false;
      await player.playFile(f, rate: providerRate ? 1.0 : r, tag: tag);
    } else if (speech.systemTtsAllowed) {
      await player.speakSystem(text, rate: r, tag: tag);
    } else {
      throw SpeechException(speech.lastProvider['tts_error'] ?? '没有可用的朗读服务');
    }
  }

  /// 给语音识别的上下文：术语表里最常用的词，帮助识别专业词。
  String asrContext([String extra = '']) {
    final terms = study.terms().take(60).map((t) => t['term']).join(', ');
    return 'Hydrology and meteorology terms that may appear: '
        '${terms.isEmpty ? 'precipitation, evapotranspiration, permafrost, active layer, runoff, streamflow, glacier, snowmelt, Tibetan Plateau' : terms}. '
        '$extra';
  }

  String get todayKey => dayKey(DateTime.now());

  @override
  void dispose() {
    log.removeListener(_onLocalChange);
    sync.dispose();
    connection.close();
    recorder.dispose();
    player.dispose();
    super.dispose();
  }
}
