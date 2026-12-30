import 'package:longjs_linkhub/managed_oss.dart';
import 'dart:convert';

import 'package:cryptography/cryptography.dart';
import 'package:flutter/foundation.dart';

import 'connection.dart';
import 'db.dart';
import 'events.dart';
import 'util.dart';

/// 存放密钥的地方：应用里用系统安全存储，测试里用内存。
abstract class SecretStore {
  Future<String?> read(String key);

  Future<void> write(String key, String value);
}

class MemorySecretStore implements SecretStore {
  final Map<String, String> data = {};

  @override
  Future<String?> read(String key) async => data[key];

  @override
  Future<void> write(String key, String value) async => data[key] = value;
}

/// 各家服务的配置（含密钥）。整体加密后存到 Hub，三台设备共用，只需在一台电脑上填写。
class ProviderConfig {
  ProviderConfig([Map<String, dynamic>? raw]) : raw = _merge(defaults, raw ?? const {});

  final Map<String, dynamic> raw;

  static final Map<String, dynamic> defaults = {
    'deepseek': {'api_key': '', 'base_url': 'https://api.deepseek.com', 'model': 'deepseek-flash'},
    'dashscope': {
      'api_key': '',
      'base_url': 'https://dashscope.aliyuncs.com',
      'chat_model': 'qwen-plus',
      'asr_model': 'qwen3-asr-flash',
      'tts_model': 'qwen3-tts-flash',
      'tts_voice': 'Jennifer',
      'tts_voice_male': 'Ryan',
      'tts_voice_zh': 'Cherry',
      'tts_voice_zh_male': 'Ethan',
    },
    'custom': {'api_key': '', 'base_url': '', 'model': '', 'label': '其它兼容接口'},
    'azure': {
      'key': '',
      'region': 'eastasia',
      'voice': 'en-US-AvaNeural',
      'voice_male': 'en-US-AndrewNeural',
      'voice_zh': 'zh-CN-XiaoxiaoNeural',
      'voice_zh_male': 'zh-CN-YunxiNeural',
    },
    'xfyun': {
      'app_id': '',
      'api_key': '',
      'api_secret': '',
      'tts_voice': 'xiaoyan',
      'tts_voice_male': 'xiaoyan',
      'tts_voice_zh': 'xiaoyan',
      'tts_voice_zh_male': 'aisjiuxu',
    },
    'order': {
      'llm': ['deepseek', 'dashscope', 'custom'],
      'tts': ['azure', 'dashscope', 'xfyun', 'system'],
      'asr': ['dashscope', 'azure', 'xfyun'],
      'pron': ['azure', 'xfyun', 'asr'],
    },
  };

  static Map<String, dynamic> _merge(Map<String, dynamic> base, Map<String, dynamic> over) {
    final out = <String, dynamic>{};
    for (final e in base.entries) {
      final o = over[e.key];
      if (e.value is Map && o is Map) {
        out[e.key] = _merge(asMap(e.value), asMap(o));
      } else {
        out[e.key] = o ?? (e.value is Map ? _merge(asMap(e.value), const {}) : e.value);
      }
    }
    for (final e in over.entries) {
      out.putIfAbsent(e.key, () => e.value);
    }
    return out;
  }

  Map<String, dynamic> section(String name) => asMap(raw[name]);

  String get(String sectionName, String key) => asStr(section(sectionName)[key]);

  void set(String sectionName, String key, Object value) {
    final s = section(sectionName);
    s[key] = value;
    raw[sectionName] = s;
  }

  List<String> order(String capability) =>
      asList(section('order')[capability]).map((e) => e.toString()).toList();

  void setOrder(String capability, List<String> ids) {
    final o = section('order');
    o[capability] = ids;
    raw['order'] = o;
  }

  bool has(String provider) => switch (provider) {
        'deepseek' => get('deepseek', 'api_key').isNotEmpty,
        'dashscope' => get('dashscope', 'api_key').isNotEmpty,
        'custom' => get('custom', 'base_url').isNotEmpty && get('custom', 'model').isNotEmpty,
        'azure' => get('azure', 'key').isNotEmpty && get('azure', 'region').isNotEmpty,
        'xfyun' => get('xfyun', 'app_id').isNotEmpty && get('xfyun', 'api_key').isNotEmpty && get('xfyun', 'api_secret').isNotEmpty,
        'system' || 'asr' => true,
        _ => false,
      };

  String toJson() => jsonEncode(raw);

  static ProviderConfig fromJson(String? s) {
    if (s == null || s.isEmpty) return ProviderConfig();
    try {
      return ProviderConfig(asMap(jsonDecode(s)));
    } catch (_) {
      return ProviderConfig();
    }
  }
}

/// 用 Hub 令牌派生的密钥加密配置：Hub 上只存密文。
class ProfileCrypto {
  static final _cache = <String, SecretKey>{};

  static Future<SecretKey> _key(String token) async {
    final hit = _cache[token];
    if (hit != null) return hit;
    final k = await Pbkdf2(macAlgorithm: Hmac.sha256(), iterations: 20000, bits: 256)
        .deriveKey(secretKey: SecretKey(utf8.encode(token)), nonce: utf8.encode('hydrospeak-profile-v1'));
    _cache[token] = k;
    return k;
  }

  static Future<String> encrypt(String token, String plaintext) async {
    final algo = AesGcm.with256bits();
    final box = await algo.encrypt(utf8.encode(plaintext), secretKey: await _key(token), nonce: algo.newNonce());
    return base64Encode(box.concatenation());
  }

  static Future<String> decrypt(String token, String data) async {
    final algo = AesGcm.with256bits();
    final box = SecretBox.fromConcatenation(base64Decode(data), nonceLength: 12, macLength: 16);
    return utf8.decode(await algo.decrypt(box, secretKey: await _key(token)));
  }
}

/// 设置分三类：
///  * 本机设置（Hub 地址、令牌、设备名、安静模式）：存在本机数据库；
///  * 同步设置（提醒时间、每日目标等）：作为事件同步到三台设备；
///  * 服务配置（API 密钥）：本机安全存储 + 加密后存到 Hub。
class Settings extends ChangeNotifier {
  Settings(this.db, this.log, this.secrets, {this.clock = const Clock()});

  final AppDatabase db;
  final EventLog log;
  final SecretStore secrets;
  final Clock clock;
  ProviderConfig providers = ProviderConfig();

  ManagedOss? managed;
  bool get automatic => managed?.automatic(autoSync) ?? autoSync;

  static const _localKey = 'local_settings';
  static const _providersKey = 'providers';
  static const _relayKey = 'relay';

  Future<void> load() async {
    providers = ProviderConfig.fromJson(await secrets.read(_providersKey));
    final profile = managed = ManagedOss.load('hydrospeak');
    relay = profile == null
        ? RelayConfig.fromJson(await secrets.read(_relayKey))
        : RelayConfig.fromJson(profile.config);
    notifyListeners();
  }

  // ---------- 本机设置 ----------
  Map<String, dynamic> get _local => asMap(jsonDecode(db.meta(_localKey) ?? '{}'));

  T local<T>(String key, T fallback) {
    final v = _local[key];
    return v is T ? v : fallback;
  }

  void setLocal(String key, Object? value) {
    final m = _local;
    if (value == null) {
      m.remove(key);
    } else {
      m[key] = value;
    }
    db.setMeta(_localKey, jsonEncode(m));
    notifyListeners();
  }

  /// 用户填写的地址原文（可以有多个，每行一个）。
  String get hubUrl => managed == null ? local('hub_url', '') : 'http://127.0.0.1:${managed!.port}';

  List<String> get hubUrls => splitAddresses(hubUrl);

  String get hubToken => managed?.token ?? local('hub_token', '');

  /// OSS 中转设置，存在本机安全存储里。
  RelayConfig? relay;

  Future<void> saveRelay(RelayConfig? c) async {
    if (managed != null) return;
    relay = c;
    await secrets.write(_relayKey, c == null ? '' : jsonEncode(c.toJson()));
    notifyListeners();
  }

  /// 应用连接码：地址、令牌、中转设置一次填好。
  Future<void> applyConnection(ConnectionInfo info) async {
    if (managed != null) return;
    final delay = info.policy['minutes'];
    if (info.policy['managed'] == true) {
      if (delay is int && delay >= 1 && delay <= 1440) syncMinutes = delay;
      if (info.policy['auto'] == 'auto') autoSync = true;
      if (info.policy['auto'] == 'manual') autoSync = false;
    }
    setLocal('hub_url', info.urls.join('\n'));
    setLocal('hub_token', info.token);
    db.setMeta('profile_seen', '');
    if (info.relay != null) await saveRelay(info.relay);
  }

  String get deviceName => local('device_name', '');

  int get syncMinutes => local('sync_delay_minutes', 30).clamp(1, 1440);
  set syncMinutes(int v) => setLocal('sync_delay_minutes', v);
  bool get autoSync => local('auto_sync', true);
  set autoSync(bool v) => setLocal('auto_sync', v);

  bool get quietMode => local('quiet_mode', false);

  // ---------- 同步设置 ----------
  T synced<T>(String key, T fallback) {
    final r = db.select('SELECT v FROM settings_synced WHERE k = ?', [key]);
    if (r.isEmpty) return fallback;
    final v = jsonDecode(r.first['v'] as String);
    if (v is T) return v;
    if (T == double && v is num) return v.toDouble() as T;
    if (T == int && v is num) return v.toInt() as T;
    return fallback;
  }

  void setSynced(String key, Object value) {
    log.append(Ev.settingSet, {'key': key, 'value': value});
    notifyListeners();
  }

  String get reminderTime => synced('reminder_time', '22:00');

  bool get followupEnabled => synced('followup_enabled', true);

  String get followupTime => synced('followup_time', '22:45');

  int get dailyMinutes => synced('daily_minutes', 15);

  bool get weeklyReport => synced('weekly_report', true);

  /// 免手动对话：停顿多久算说完（毫秒）。
  int get handsFreePauseMs => synced('handsfree_pause_ms', 1600);

  /// 出国目标国家（英文名，给大模型用）和城市；生活场景按这里本地化。
  String get targetCountry => synced('target_country', '');

  String get targetCity => synced('target_city', '');

  /// 给对话提示用的地点，如 “Utrecht, Netherlands”；没设时为空。
  String get targetPlace => [targetCity.trim(), targetCountry.trim()].where((s) => s.isNotEmpty).join(', ');

  /// 复制即查词（每台电脑各自设置）。
  bool get clipLookup => local('clip_lookup', true);

  int get newPerDay => synced('new_per_day', 15);

  double get speechRate => synced('speech_rate', 1.0);

  /// 生词难度档：1 多（四级以上）、2 适中、3 少（只标少见的词）。
  int get vocabLevel => synced('vocab_level', 2);

  bool get vocabTerms => synced('vocab_terms', true);

  bool get vocabWords => synced('vocab_words', true);

  /// 写入 PDF 时同一个词标几次：page 每页一次、doc 全文一次、all 每次出现。
  String get annotDensity => synced('annot_density', 'page');

  /// highlight 高亮、underline 下划线。
  String get annotStyle => synced('annot_style', 'highlight');

  // ---------- 服务配置 ----------
  Future<void> saveProviders(ProviderConfig cfg, {bool markDirty = true, int? updated}) async {
    final encoded = cfg.toJson();
    if (markDirty && await secrets.read(_providersKey) == encoded) return;
    providers = cfg;
    await secrets.write(_providersKey, encoded);
    if (markDirty) {
      db.setMeta('profile_updated', '${updated ?? clock.nowMs()}');
      db.setMeta('profile_dirty', '1');
    } else if (updated != null) {
      db.setMeta('profile_updated', '$updated');
      db.setMeta('profile_dirty', '0');
    }
    notifyListeners();
  }

  int get profileUpdated => int.tryParse(db.meta('profile_updated') ?? '') ?? 0;

  bool get profileDirty => db.meta('profile_dirty') == '1';

  void clearProfileDirty() => db.setMeta('profile_dirty', '0');
}
