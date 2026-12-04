import 'dart:convert';

import 'package:http/http.dart' as http;

import '../core/connection.dart';
import '../core/settings.dart';
import 'hub.dart';

/// 长期存在的 Hub 连接：按设置（地址、令牌、OSS 中转）建好线路，同步和各页面共用。
/// 设置一变就重建线路；平时沿用上次能通的线路。
class HubConnection {
  HubConnection(this.settings, {this.relayFactory, this.httpFactory});

  final Settings settings;

  /// OSS 中转线路的构造方法（为空则不使用中转）。
  final HubRoute Function(RelayConfig relay, String token)? relayFactory;
  final http.Client Function()? httpFactory;
  HubRouter? _router;
  String _sig = '';

  bool get configured => settings.hubToken.isNotEmpty && (settings.hubUrls.isNotEmpty || settings.relay != null);

  HubClient? client() {
    if (!configured) return null;
    final sig = jsonEncode([settings.hubUrls, settings.hubToken, settings.relay?.toJson(), relayFactory != null]);
    if (_router == null || sig != _sig) {
      _router?.close();
      final token = settings.hubToken;
      _router = HubRouter([
        for (final u in settings.hubUrls) DirectRoute(u, token, client: httpFactory?.call()),
        if (settings.relay != null && relayFactory != null) relayFactory!(settings.relay!, token),
      ]);
      _sig = sig;
    }
    return HubClient.routed(_router!, settings.hubToken);
  }

  /// 当前使用的线路，例如“直连 100.101.102.103”“OSS 中转”。
  String get routeLabel => _router?.activeLabel ?? '';

  void close() {
    _router?.close();
    _router = null;
  }
}
