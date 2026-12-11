part of 'filesystem.dart';

DateTime inactivityCutoff(DateTime now, int months) {
  final end = DateTime(now.year, now.month - months + 1, 0);
  return DateTime(
    end.year,
    end.month,
    now.day.clamp(1, end.day),
    now.hour,
    now.minute,
    now.second,
  );
}

typedef InactiveInventory = ({Map<String, StorageEntry> folders, bool partial});

class InactiveScan {
  Process? _process;
  bool _cancelled = false;

  void cancel() {
    _cancelled = true;
    _process?.kill();
  }

  Future<InactiveInventory> read(
    StorageFs fs,
    String scope,
    DateTime before,
  ) async {
    final process = await Process.start(fs.executable, [
      'inactive',
      scope,
      '${before.millisecondsSinceEpoch ~/ 1000}',
      ...fs.grants,
    ]);
    _process = process;
    if (_cancelled) process.kill();
    final stderr = process.stderr.transform(utf8.decoder).join();
    final folders = <String, StorageEntry>{};
    bool? partial;
    final record = <String>[];
    try {
      // NUL framing also supports newlines and tabs in POSIX names.
      var remainder = '';
      await for (final chunk in process.stdout.transform(utf8.decoder)) {
        if (_cancelled) continue;
        final fields = (remainder + chunk).split('\u0000');
        remainder = fields.removeLast();
        for (final value in fields) {
          record.add(value);
          if (record.length < 6) continue;
          if (record.first.isEmpty) {
            partial = record[5] == 'partial';
          } else {
            final path = record.first;
            if (!p.equals(scope, path) && !p.isWithin(scope, path)) {
              throw const FormatException('Folder outside the scan');
            }
            folders[path] =
                StorageEntry(
                    path,
                    'folder',
                    record[1],
                    record[2],
                    int.parse(record[3]),
                    null,
                    record[5] == 'yes',
                  )
                  ..modified = DateTime.fromMillisecondsSinceEpoch(
                    int.parse(record[4]) * 1000,
                  );
          }
          record.clear();
        }
      }
      final message = await stderr;
      final code = await process.exitCode;
      if (_cancelled) throw const FileSystemException('Scan cancelled');
      if (code == 77) throw const FolderAccessDenied();
      if (code != 0) throw FileSystemException(message.trim());
      if (partial == null || record.isNotEmpty || remainder.isNotEmpty) {
        throw const FormatException('Incomplete inactivity scan');
      }
      return (folders: folders, partial: partial);
    } finally {
      process.kill();
      _process = null;
    }
  }
}
