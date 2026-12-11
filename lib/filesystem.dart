import 'dart:convert';
import 'dart:io';

import 'package:path/path.dart' as p;
import 'size_cache.dart';

part 'inactive_scan.dart';

class StorageEntry {
  StorageEntry(
    this.path,
    this.kind,
    this.device,
    this.inode,
    this.bytes,
    this.allocated,
    this.eligible,
  );
  final String path, kind, device, inode;
  final bool eligible;
  int? bytes, allocated;
  String? issue;
  DateTime? modified;
  bool requiresAccess = false;
  bool containsLockedItems = false;
  void restore(FolderSize size) {
    bytes = size.bytes;
    allocated = size.allocated;
    issue = size.issue;
    requiresAccess = size.denied;
    containsLockedItems = size.containsLockedItems;
  }

  FolderSize get measurement => (
    device: device,
    inode: inode,
    bytes: bytes!,
    allocated: allocated ?? 0,
    issue: issue,
    denied: requiresAccess,
    containsLockedItems: containsLockedItems,
    reviewable: canTrash,
  );
  String get name => p.rootPrefix(path) == path ? path : p.basename(path);
  String get id => '$path\u0000$device\u0000$inode';
  bool get canTrash => eligible && !requiresAccess;
  bool get selectable => folder || kind == 'mount' || canTrash;
  bool get folder => kind == 'folder';
}

class FolderAccessDenied implements Exception {
  const FolderAccessDenied();
  @override
  String toString() => 'Folder access is required.';
}

class StorageFs {
  String get root => Platform.isWindows
      ? p.windows.rootPrefix(
          Platform.environment['SystemRoot'] ?? r'C:\Windows',
        )
      : '/';
  String get home =>
      Platform.environment[Platform.isWindows ? 'USERPROFILE' : 'HOME'] ?? root;

  final grants = <String>{};
  InactiveScan startInactiveScan() => InactiveScan();
  ScanSession startScan() => ScanSession();
  String get executable {
    final runner = p.dirname(Platform.resolvedExecutable);
    if (Platform.isMacOS) {
      return p.normalize(p.join(runner, '../Helpers/storage_fs'));
    }
    if (Platform.isLinux) return p.join(runner, 'lib/storage_fs');
    if (Platform.isWindows) return p.join(runner, 'storage_fs.exe');
    throw UnsupportedError('Unsupported desktop platform.');
  }

  Future<List<String>> run(List<String> args) async {
    final result = await Process.run(executable, args, stdoutEncoding: null);
    if (result.exitCode == 77) throw const FolderAccessDenied();
    if (result.exitCode != 0) {
      throw FileSystemException(result.stderr.toString().trim());
    }
    return decodeFields(result.stdout as List<int>);
  }

  static List<String> decodeFields(List<int> bytes) {
    if (bytes.isEmpty) return [];
    final fields = utf8.decode(bytes).split('\u0000');
    if (fields.removeLast().isNotEmpty) {
      throw const FormatException('Incomplete filesystem response');
    }
    return fields;
  }

  Future<List<String>> volumes() => run(['volumes']);

  Future<List<StorageEntry>> list(String path) => _list(path, null);
  Future<List<StorageEntry>> listDated(StorageEntry folder) =>
      _list(folder.path, folder);

  Future<List<StorageEntry>> _list(String path, StorageEntry? folder) async {
    final dated = folder != null;
    final fields = await run([
      dated ? 'list-dated' : 'list',
      path,
      if (folder != null) ...[folder.device, folder.inode],
      ...grants,
    ]);
    final entries = <StorageEntry>[];
    for (var i = 0; i < fields.length; i += dated ? 8 : 7) {
      final rawKind = fields[i + 1];
      final locked = rawKind.startsWith('locked-');
      final kind = locked ? rawKind.substring(7) : rawKind;
      entries.add(
        StorageEntry(
            p.join(path, fields[i]),
            kind,
            fields[i + 2],
            fields[i + 3],
            kind == 'file' ? int.parse(fields[i + 4]) : null,
            kind == 'file' ? int.parse(fields[i + 5]) : null,
            fields[i + 6] == 'yes',
          )
          ..requiresAccess = locked
          ..modified = dated && fields[i + 7].isNotEmpty
              ? DateTime.fromMillisecondsSinceEpoch(
                  int.parse(fields[i + 7]) * 1000,
                )
              : null,
      );
    }
    return entries;
  }

  Future<void> trash(StorageEntry entry) async {
    await run(['trash', entry.path, entry.device, entry.inode]);
  }

  Future<int> freeSpace(String path) async =>
      int.parse((await run(['space', path])).single);
}

// One directory walk at a time, independent of the Flutter UI isolate.
class ScanSession {
  bool _cancelled = false;
  Process? _active;
  bool get cancelled => _cancelled;
  SizeCache? cache;
  void cancel() {
    _cancelled = true;
    _active?.kill();
  }

  Future<void> measure(StorageFs fs, StorageEntry entry) async {
    if (_cancelled) return;
    final process = await Process.start(fs.executable, [
      'scan',
      entry.path,
      entry.device,
      entry.inode,
      ...fs.grants,
    ]);
    _active = process;
    if (_cancelled) process.kill();
    final errors = process.stderr.transform(utf8.decoder).join();
    final read = _readResults(process, entry);
    Future<void> sendCache() async {
      try {
        for (final (path, size)
            in cache?.descendants(entry.path) ??
                const <(String, FolderSize)>[]) {
          process.stdin.write(
            [
              path,
              size.device,
              size.inode,
              size.bytes,
              size.allocated,
              size.issue ?? '',
              size.denied
                  ? 1
                  : size.containsLockedItems
                  ? 3
                  : 0,
              '',
            ].join('\u0000'),
          );
        }
        await process.stdin.close();
      } on IOException {
        if (!_cancelled && await process.exitCode == 0) rethrow;
      }
    }

    try {
      await Future.wait([read, sendCache()]);
      final message = await errors;
      final code = await process.exitCode;
      if (_cancelled) return;
      if (code == 77) {
        entry.requiresAccess = true;
        entry.issue = 'Folder access required';
        return;
      }
      if (code != 0) throw FileSystemException(message);
      if (entry.bytes == null) {
        throw const FormatException('Missing folder measurement');
      }
    } finally {
      _active = null;
    }
  }

  Future<void> _readResults(Process process, StorageEntry root) async {
    var remainder = '';
    final record = <String>[];
    await for (final chunk in process.stdout.transform(utf8.decoder)) {
      if (_cancelled) continue;
      final fields = (remainder + chunk).split('\u0000');
      remainder = fields.removeLast();
      for (final value in fields) {
        record.add(value);
        if (record.length != 7) continue;
        final FolderSize size = (
          device: record[1],
          inode: record[2],
          bytes: int.parse(record[3]),
          allocated: int.parse(record[4]),
          issue: record[5].isEmpty ? null : record[5],
          denied: record[6] == '1',
          containsLockedItems: record[6] == '3',
          reviewable: record[6] == '2',
        );
        cache?.put(record[0], size);
        if (record[0] == root.path) root.restore(size);
        record.clear();
      }
    }
    if (!_cancelled && (remainder.isNotEmpty || record.isNotEmpty)) {
      throw const FormatException('Incomplete folder measurement');
    }
  }
}

String formatSize(int bytes) {
  const units = ['B', 'kB', 'MB', 'GB', 'TB', 'PB'];
  var n = bytes.toDouble();
  var i = 0;
  while (n >= 1000 && i < units.length - 1) {
    n /= 1000;
    i++;
  }
  return '${n.toStringAsFixed(i == 0 ? 0 : 1)} ${units[i]}';
}
