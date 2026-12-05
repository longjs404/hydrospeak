import 'dart:io';

import 'hub.dart';

/// 取一篇 PDF 的结果。
class PdfFetch {
  PdfFetch(this.file, {this.offline = false, this.updated = false, this.warning});

  final File file;

  /// 连不上 Hub，用的是本机存着的那份。
  final bool offline;

  /// 本机原来就有，这次因为 PDF 变了重新下载了。
  final bool updated;
  final String? warning;
}

/// 本机存的 PDF（去掉应用标注的副本，应用自己画标注）。
///
/// 联网时先问 Hub 版本，变了才重新下载；Hub 自己把应用标注写进原文件不算变化。连不上 Hub 时用本机已有的，
/// 离线也能看、能标注，回头一起同步。最多存 [maxFiles] 篇，最久没打开的先删。
class PdfCache {
  PdfCache(this.dir, {this.maxFiles = 40});

  final Directory dir;
  final int maxFiles;

  File file(int rid) => File('${dir.path}/paper_$rid.pdf');

  File _ver(int rid) => File('${dir.path}/paper_$rid.ver');

  bool has(int rid) => file(rid).existsSync();

  String? localVersion(int rid) {
    final f = _ver(rid);
    return f.existsSync() ? f.readAsStringSync().trim() : null;
  }

  Future<PdfFetch> fetch(HubClient? hub, int rid) async {
    final f = file(rid);
    final have = f.existsSync();
    if (hub == null) {
      if (have) return PdfFetch(_touch(f), offline: true);
      throw HubException('还没设置 Hub，这篇 PDF 也没有存在本机。');
    }
    try {
      final v = await hub.pdfVersion(rid);
      if (have && v.isNotEmpty && v == localVersion(rid)) return PdfFetch(_touch(f));
      await dir.create(recursive: true);
      await hub.downloadPdf(rid, f, clean: true);
      await _ver(rid).writeAsString(v, flush: true);
      _trim(keep: rid);
      return PdfFetch(f, updated: have);
    } on HubException catch (e) {
      if (have) return PdfFetch(_touch(f), offline: e.network, warning: e.message);
      rethrow;
    }
  }

  File _touch(File f) {
    try {
      f.setLastModifiedSync(DateTime.now());
    } on FileSystemException {
      // 有的系统不让改修改时间：只影响清理顺序
    }
    return f;
  }

  void _trim({required int keep}) {
    final pdfs = dir.listSync().whereType<File>().where((f) => f.path.endsWith('.pdf')).toList();
    if (pdfs.length <= maxFiles) return;
    pdfs.sort((a, b) => a.lastModifiedSync().compareTo(b.lastModifiedSync()));
    for (final f in pdfs.take(pdfs.length - maxFiles)) {
      if (f.path == file(keep).path) continue;
      try {
        f.deleteSync();
        File(f.path.replaceFirst(RegExp(r'\.pdf$'), '.ver')).deleteSync();
      } on FileSystemException {
        // 删不掉（正被打开）就留着
      }
    }
  }
}
