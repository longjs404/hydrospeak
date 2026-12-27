import 'dart:async';
import 'dart:io';

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart' show rootBundle;
import 'package:flutter_secure_storage/flutter_secure_storage.dart';
import 'package:http/http.dart' as http;
import 'package:path_provider/path_provider.dart';
import 'services/storage.dart';
import 'package:uuid/uuid.dart';

import 'core/connection.dart';
import 'core/content.dart';
import 'core/db.dart';
import 'core/dictionary.dart';
import 'core/docs.dart';
import 'core/events.dart';
import 'core/projector.dart';
import 'core/settings.dart';
import 'core/study.dart';
import 'core/sync.dart';
import 'core/util.dart';
import 'core/wordbooks.dart';
import 'services/audio.dart';
import 'services/clip_watcher.dart';
import 'services/hub.dart';
import 'services/hub_connection.dart';
import 'services/linkhub.dart';
import 'services/relay.dart';
import 'services/llm.dart';
import 'services/prompts.dart';
import 'services/reminders.dart';
import 'services/speech.dart';
import 'services/url_scheme.dart';
import 'services/wav.dart';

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
  }) : docs = Docs(db, log) {
    wordbooks = WordBooks(
        db: db, docs: docs, study: study, settings: settings, builtins: content.wordbooks, clock: study.clock);
    linkhub = LinkHubService(db: db, settings: settings, study: study, wordbooks: wordbooks, appVersion: version);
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

  /// 同步的通用文档和记录（已认识的词、面试答案、口语日记等）。
  final Docs docs;

  /// 单词本：内置的几本，加上 LitDesk 发来的生词表和自己论文的高频词。
  late final WordBooks wordbooks;

  /// 和 LitDesk、ResearchNote、ReviewMe 联动（电脑上的联动目录，见 docs/LINKAGE.md）。
  late final LinkHubService linkhub;

  /// 离线英汉词典（启动后在后台载入，载入前为 null）。
  OfflineDictionary? dictionary;

  /// 复制即查词（电脑端）。
  final ClipWatcher clip = ClipWatcher();

  /// 应用版本（和 pubspec.yaml 一致，测试里核对）。
  static const version = '0.6.1';

  /// 本地投影的版本：新版本认识了新的事件类型时，按全部事件重算一次。
  static const projectionVersion = '2';

  static String get platformName => Platform.isAndroid ? 'android' : (Platform.isWindows ? 'windows' : Platform.operatingSystem);

  static Future<AppState> create() async {
    final support = await studyDirectory();
    final cache = Directory('${(await getTemporaryDirectory()).path}/hydrospeak_tts');
    final db = AppDatabase.open('${support.path}/hydrospeak.db');
    var deviceId = db.meta('device_id');
    if (deviceId == null) {
      deviceId = '${platformName.substring(0, 3)}-${const Uuid().v4()}';
      db.setMeta('device_id', deviceId);
    }
    final log = EventLog(db, Projector(db), deviceId: deviceId);
    if (db.meta('proj_version') != projectionVersion) {
      log.rebuild();
      db.setMeta('proj_version', projectionVersion);
    }
    final settings = Settings(db, log, SecureSecretStore());
    await settings.load();
    if (settings.deviceName.isEmpty) {
      settings.setLocal('device_name', Platform.isAndroid ? '手机' : '电脑 ${Platform.localHostname}');
    }
    final content = Content.fromJson(
      glossary: await rootBundle.loadString('assets/content/glossary.json'),
      scenarios: await rootBundle.loadString('assets/content/scenarios.json'),
      drills: await rootBundle.loadString('assets/content/drills.json'),
      wordbooks: await rootBundle.loadString('assets/content/wordbooks.json'),
      lifeVocab: await rootBundle.loadString('assets/content/life_vocab.json'),
    );
    final connection = HubConnection(settings, relayFactory: (cfg, token) => RelayRoute(cfg, token));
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
  static AppState test(
      {required Content content,
      AppDatabase? db,
      String deviceId = 'test-device',
      SecretStore? secrets,
      http.Client Function()? httpFactory,
      HubRoute Function(RelayConfig relay, String token)? relayFactory,
      http.Client? llmClient,
      OfflineDictionary? dictionary,
      VoiceRecorder? recorder,
      http.Client Function()? speechClient}) {
    final d = db ?? AppDatabase.memory();
    final log = EventLog(d, Projector(d), deviceId: deviceId);
    final settings = Settings(d, log, secrets ?? MemorySecretStore());
    final connection = HubConnection(settings, httpFactory: httpFactory, relayFactory: relayFactory);
    return AppState._(
      db: d,
      log: log,
      study: Study(d, log),
      settings: settings,
      sync: SyncService(db: d, log: log, settings: settings, platform: 'test', client: connection.client),
      connection: connection,
      content: content,
      llm: LlmRouter(() => buildLlmProviders(settings.providers, client: llmClient)),
      speech: SpeechRouter(() => settings.providers, httpClient: speechClient),
      reminders: Reminders(),
      recorder: recorder ?? VoiceRecorder(),
      player: VoicePlayer(),
      platform: 'test',
    )..dictionary = dictionary;
  }

  /// 载入离线词典（几百毫秒，在后台 isolate 里解压）。
  Future<void> loadDictionary() async {
    if (dictionary != null) return;
    try {
      final data = await rootBundle.load('assets/content/dict_en_zh.tsv.gz');
      dictionary = await OfflineDictionary.fromGzip(data.buffer.asUint8List());
      notifyListeners();
    } catch (e) {
      debugPrint('词典载入失败：$e');
    }
  }

  /// 查词：个人术语库 > 内置术语表（领域含义） > 离线词典。
  ({String zh, String ipa, String source, DictEntry? entry}) quickLookup(String word) {
    final mine = study.term(word);
    final entry = dictionary?.lookup(word);
    if (mine != null && asStr(mine['zh']).isNotEmpty) {
      return (zh: asStr(mine['zh']), ipa: asStr(mine['ipa'], entry?.ipa ?? ''), source: '我的术语库', entry: entry);
    }
    final g = content.glossary.lookup(word);
    if (g != null) return (zh: g.zh, ipa: entry?.ipa ?? '', source: '术语表', entry: entry);
    if (entry != null) return (zh: entry.zh, ipa: entry.ipa, source: '词典', entry: entry);
    return (zh: '', ipa: '', source: '', entry: null);
  }

  /// 启动后：同步、安排提醒、联动。
  Future<void> startBackground() async {
    unawaited(loadDictionary());
    reminders.isDoneToday = () => study.doneToday(settings.dailyMinutes);
    sync.start();
    if (Platform.isWindows && linkhub.enabled && linkhub.registerLinks) {
      registerUrlScheme(scheme: 'hydrospeak', name: 'HydroSpeak');
    }
    linkhub.translate ??= (en) async => llm.available ? await llm.chat(Prompts.translate(en), maxTokens: 400) : null;
    linkhub.start();
    unawaited(sync.syncNow(quiet: true).then((_) => rescheduleReminders()));
    await rescheduleReminders();
  }

  void _onLocalChange() {
    sync.scheduleSoon();
    linkhub.markDirty();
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
        weeklyTime: settings.weeklyReport ? '21:00' : null,
      );
    } catch (e) {
      reminders.status = '提醒安排失败：$e';
    }
  }

  HubClient? hub() => sync.client();

  /// 当前通往 Hub 的线路（直连某地址或 OSS 中转）。
  String get hubRoute => connection.routeLabel;

  /// 朗读：先用云端合成（可缓存），全部失败时用系统朗读引擎。
  Future<void> speak(String text, {bool male = false, double? rate, String? tag, String lang = 'en'}) async {
    final r = rate ?? settings.speechRate;
    final f = await speech.ttsFile(text, male: male, rate: r, lang: lang);
    if (f != null) {
      final providerRate = speech.ttsProviders().firstOrNull?.supportsRate ?? false;
      await player.playFile(f, rate: providerRate ? 1.0 : r, tag: tag);
    } else if (speech.systemTtsAllowed) {
      await player.speakSystem(text, rate: r, tag: tag, lang: lang);
    } else {
      throw SpeechException(speech.lastProvider['tts_error'] ?? '没有可用的朗读服务');
    }
  }

  /// 发音评测并记下结果（发音弱点诊断、进度面板用）。[source] 说明来自哪里，例如 review、drill、diary。
  Future<PronResult> assess(Pcm pcm, String reference, {String source = ''}) async {
    final r = await speech.assess(pcm, reference);
    final ref = reference.length > 300 ? reference.substring(0, 300) : reference;
    docs.record('pron', {
      'src': source,
      'ref': ref,
      'prov': r.provider,
      'o': r.overall,
      'a': r.accuracy,
      'f': r.fluency,
      'c': r.completeness,
      'pr': r.prosody,
      'words': [for (final w in r.words.take(60)) w.toJson()],
    });
    return r;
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
    linkhub.dispose();
    connection.close();
    recorder.dispose();
    player.dispose();
    super.dispose();
  }
}
