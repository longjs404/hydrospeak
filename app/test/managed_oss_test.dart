import 'package:flutter_test/flutter_test.dart';
import 'package:longjs_linkhub/managed_oss.dart';

void main() {
  test('shared vault binds only the requested channel and rejects invalid delays', () {
    final sample = <String, dynamic>{
      'schema': 'linkhub.account.v1',
      'account': {'endpoint':'oss-cn-beijing.aliyuncs.com','bucket':'suite-fixture',
        'region':'cn-beijing','key':'test','secret':'sample','prefix':'ignore/'},
      'token':'hub-test','port':8790,'minutes':30,'auto':'manual',
      'passwords':{'reviewme':'test-only'},
    };
    expect(ManagedOss.parse({}, 'reviewme'), isNull);
    for (final app in ['researchnote','reviewme','hydrospeak']) {
      final profile = ManagedOss.parse(sample, app)!;
      expect(profile.config['prefix'], '$app/');
      expect(profile.automatic(true), isFalse);
      expect(profile.valid, isTrue);
      expect(profile.password, app == 'reviewme' ? 'test-only' : '');
      expect(profile.token.isNotEmpty, app == 'hydrospeak');
    }
    expect(() => ManagedOss.parse(sample, 'backup'), throwsFormatException);
    sample['minutes'] = 0;
    expect(() => ManagedOss.parse(sample, 'reviewme'), throwsFormatException);
  });
}
