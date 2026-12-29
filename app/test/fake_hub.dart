import 'dart:convert';

import 'package:http/http.dart' as http;
import 'package:http/testing.dart';

/// 内存里的 Hub：行为与 Python 版一致（只追加、按全局序号分页、重复事件忽略）。
http.Response _json(Object body, int status) => http.Response.bytes(utf8.encode(jsonEncode(body)), status,
    headers: {'content-type': 'application/json; charset=utf-8'});

class FakeHub {
  FakeHub({this.token = 'tok'});

  final String token;
  final List<Map<String, dynamic>> events = [];
  final Set<String> ids = {};
  String profile = '';
  int profileUpdated = 0;
  int profileReads = 0;
  int requests = 0;
  int seq = 0;
  bool down = false;

  http.Client client() => MockClient((req) async {
        requests++;
        if (down) throw http.ClientException('connection refused');
        if (req.url.path == '/api/health') return _json({'ok': true, 'name': 'hydrospeak-hub'}, 200);
        if (req.headers['Authorization'] != 'Bearer $token') {
          return _json({'detail': 'bad token'}, 401);
        }
        final path = req.url.path;
        if (path == '/api/sync/push') {
          final body = jsonDecode(req.body) as Map<String, dynamic>;
          var stored = 0;
          for (final e in (body['events'] as List).cast<Map<String, dynamic>>()) {
            if (ids.add(e['id'] as String)) {
              events.add({...e, 'hub_seq': ++seq});
              stored++;
            }
          }
          return _json({'stored': stored, 'hub_seq': seq}, 200);
        }
        if (path == '/api/sync/pull') {
          final after = int.parse(req.url.queryParameters['after'] ?? '0');
          final limit = int.parse(req.url.queryParameters['limit'] ?? '1000');
          final exclude = req.url.queryParameters['exclude'] ?? '';
          final rows = events.where((e) => (e['hub_seq'] as int) > after).toList();
          final page = rows.take(limit).toList();
          final cursor = page.isEmpty ? after : page.last['hub_seq'] as int;
          return _json({
                'events': page.where((e) => e['device_id'] != exclude).toList(),
                'cursor': cursor,
                'profile_version': profileUpdated,
                'more': rows.length > limit,
              }, 200);
        }
        if (path == '/api/profile') {
          if (req.method == 'PUT') {
            profile = (jsonDecode(req.body) as Map)['data'] as String;
            profileUpdated++;
            return _json({'updated': profileUpdated}, 200);
          }
          profileReads++;
          return _json({'data': profile, 'updated': profileUpdated}, 200);
        }
        return _json({'detail': 'not found'}, 404);
      });
}
