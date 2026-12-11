import 'dart:io';

import 'package:win32_registry/win32_registry.dart';

/// 在当前用户下登记自定义链接（hydrospeak://），不需要管理员权限。别的软件里点这种链接会打开 HydroSpeak。
void registerUrlScheme({required String scheme, required String name}) {
  if (!Platform.isWindows) return;
  try {
    final command = '"${Platform.resolvedExecutable}" "%1"';
    final base = CURRENT_USER.create('Software\\Classes\\$scheme');
    try {
      final cmd = base.create('shell\\open\\command');
      try {
        if (cmd.getString('') == command) return;
        base.setValue('', StringValue('URL:$name Protocol'));
        base.setValue('URL Protocol', const StringValue(''));
        cmd.setValue('', StringValue(command));
      } finally {
        cmd.close();
      }
    } finally {
      base.close();
    }
  } catch (_) {
    // 登记失败不影响使用，只是别的软件里的链接打不开 HydroSpeak
  }
}
