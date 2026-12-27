import 'dart:io';

import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

/// Only portable Windows builds carry this marker beside the executable.
Future<Directory> studyDirectory() async {
  if (Platform.isWindows) {
    final root = File(Platform.resolvedExecutable).parent.path;
    if (await File(p.join(root, 'portable.txt')).exists()) {
      return Directory(p.join(root, 'userdata')).create(recursive: true);
    }
  }
  return getApplicationSupportDirectory();
}
