import 'dart:convert';
import 'dart:io';
import 'dart:math' as math;

import 'package:path/path.dart' as p;
import 'filesystem.dart';

const recentWindow = Duration(days: 7);
const minimumRecentMiB = 100;
const minimumRecentBytes = minimumRecentMiB * 1024 * 1024;

typedef FolderSource = ({String path, String label, String advice});
typedef _Rule = ({RegExp pattern, String label, String advice});

// The matched directory is the unit of attribution. Ownership is inferred
// from the layout; the filesystem does not identify which process wrote a file.
final _rules = <_Rule>[
  (
    pattern: RegExp(r'/Library/Developer/Xcode/DerivedData(?:/[^/]+)?(?=/|$)'),
    label: 'Xcode build products',
    advice: 'Review build products for inactive projects in Xcode.',
  ),
  (
    pattern: RegExp(r'/Library/Developer/CoreSimulator/Devices/[^/]+(?=/|$)'),
    label: 'Xcode Simulator',
    advice: 'Review unused simulator devices in Xcode.',
  ),
  (
    pattern: RegExp(
      r'/(?:Library/Containers/com\.docker\.docker|var/lib/docker|\.local/share/docker)(?=/|$)',
    ),
    label: 'Docker',
    advice: 'Review unused images, volumes and build cache in Docker.',
  ),
  (
    pattern: RegExp(r'/(?:\.gradle/caches|\.pub-cache|\.npm)(?=/|$)'),
    label: 'Package cache',
    advice: 'Review unused packages with the project’s package manager.',
  ),
  (
    pattern: RegExp(r'/node_modules(?=/|$)'),
    label: 'Node.js dependencies',
    advice:
        'Check whether the enclosing project still needs these installed dependencies.',
  ),
  (
    pattern: RegExp(r'/\.git/objects(?=/|$)'),
    label: 'Git object storage',
    advice: 'Inspect repository size with Git before changing stored objects.',
  ),
  (
    pattern: RegExp(r'^/(?:private/)?var/log/journal(?=/|$)'),
    label: 'systemd journal',
    advice:
        'Review journal retention and the services producing the most logs.',
  ),
  (
    pattern: RegExp(r'^/(?:private/)?var/cache/apt(?=/|$)'),
    label: 'APT package cache',
    advice: 'Review cached package archives with APT.',
  ),
];

final _namedLocation = RegExp(
  r'/(Library/(?:Application Support|Caches|Containers|Group Containers|Logs)|AppData/(?:Local|Roaming|LocalLow)|\.cache|\.local/share)/([^/]+)(?=/|$)',
);
final _serviceLocation = RegExp(
  r'^/(?:private/)?var/(lib|log|cache)/([^/]+)(?=/|$)',
);

FolderSource identifyFolder(String scope, String directory, String home) {
  String withinScope(String match) => p.isWithin(scope, match) ? match : scope;
  final portable = Platform.isWindows
      ? directory.replaceAll(r'\', '/')
      : directory;
  for (final rule in _rules) {
    final hit = rule.pattern.firstMatch(portable);
    if (hit != null) {
      return (
        path: withinScope(directory.substring(0, hit.end)),
        label: rule.label,
        advice: rule.advice,
      );
    }
  }
  final named =
      _namedLocation.firstMatch(portable) ??
      _serviceLocation.firstMatch(portable);
  if (named != null) {
    final location = named[1]!.toLowerCase();
    final what = location.contains('cache')
        ? 'cache'
        : location.contains('log')
        ? 'logs'
        : 'data';
    return (
      path: withinScope(directory.substring(0, named.end)),
      label: '${named[2]} · $what',
      advice: what == 'logs'
          ? 'Check log rotation and retention in the associated app or service.'
          : 'Review this storage in the associated app or service before removing anything.',
    );
  }
  final base =
      p.isWithin(scope, home) &&
          (directory == home || p.isWithin(home, directory))
      ? home
      : scope;
  final parts = directory == base
      ? <String>[]
      : p.split(p.relative(directory, from: base));
  final group = parts.isEmpty ? base : p.join(base, parts.first);
  if (group == p.join(home, 'Downloads') ||
      directory == p.join(home, 'Downloads') ||
      p.isWithin(p.join(home, 'Downloads'), directory)) {
    return (
      path: withinScope(p.join(home, 'Downloads')),
      label: 'Downloads',
      advice: 'Review completed downloads and installers you no longer need.',
    );
  }
  return (
    path: group,
    label: 'Unknown source',
    advice:
        'Open the folder and inspect its contents to identify what is using the space.',
  );
}

class FolderActivity {
  FolderActivity(this.source);
  final FolderSource source;
  int allocated = 0, modified = 0, lastModified = 0;
}

class ActivityScan {
  ActivityScan(
    this.scope,
    this.time,
    this.identity,
    this.coverage,
    this.skipped,
    this.groups,
  );
  final String scope, identity, coverage;
  final DateTime time;
  final int skipped;
  final Map<String, FolderActivity> groups;
}

class RecentJob {
  RecentJob(this.fs, this.home);
  final StorageFs fs;
  final String home;
  Process? _process;
  bool _cancelled = false;
  void cancel() {
    _cancelled = true;
    _process?.kill();
  }

  Future<ActivityScan> run(String scope) async {
    final time = DateTime.now().toUtc();
    final process = await Process.start(fs.executable, [
      'recent',
      scope,
      '${time.millisecondsSinceEpoch ~/ 1000}',
      ...fs.grants,
    ]);
    _process = process;
    if (_cancelled) process.kill();
    final errors = process.stderr.transform(utf8.decoder).join();
    final groups = <String, FolderActivity>{};
    String? identity, coverage;
    int skipped = 0, unreadableNames = 0, omittedSignature = 0;
    var tail = '';
    final record = <String>[];
    try {
      await for (final chunk in process.stdout.transform(latin1.decoder)) {
        if (_cancelled) continue;
        final fields = (tail + chunk).split('\u0000');
        tail = fields.removeLast();
        for (final value in fields) {
          record.add(value);
          if (record.length != 5) continue;
          if (record.first.isEmpty) {
            identity = '${record[1]}:${record[2]}';
            coverage = record[3];
            skipped = int.parse(record[4]);
          } else {
            // Split the POSIX byte stream before decoding a path. An
            // unrepresentable directory must not discard the rest of the scan.
            String directory;
            try {
              directory = utf8.decode(record.first.codeUnits);
            } on FormatException {
              var hash = 0;
              for (final byte in record.first.codeUnits) {
                hash = (31 * hash + byte) & 0xffffffff;
              }
              omittedSignature = (omittedSignature + hash) & 0xffffffff;
              unreadableNames++;
              record.clear();
              continue;
            }
            final source = identifyFolder(scope, directory, home);
            final group = groups.putIfAbsent(
              source.path,
              () => FolderActivity(source),
            );
            group.allocated += int.parse(record[1]);
            group.modified += int.parse(record[2]);
            group.lastModified = math.max(
              group.lastModified,
              int.parse(record[3]),
            );
          }
          record.clear();
        }
      }
      final message = await errors;
      final code = await process.exitCode;
      if (_cancelled) throw const FileSystemException('Scan cancelled.');
      if (code == 77) throw const FolderAccessDenied();
      if (code != 0) throw FileSystemException(message);
      if (identity == null ||
          coverage == null ||
          record.isNotEmpty ||
          tail.isNotEmpty) {
        throw const FormatException('Incomplete recent storage scan.');
      }
      return ActivityScan(
        scope,
        time,
        identity,
        '$coverage:$omittedSignature',
        skipped + unreadableNames,
        groups,
      );
    } finally {
      process.kill();
      _process = null;
    }
  }
}

class ActivityBaseline {
  ActivityBaseline(this.time, this.bytes);
  final DateTime time;
  final Map<String, int> bytes;
}

class RecentHistory {
  RecentHistory(this.directory);
  final Directory directory;
  factory RecentHistory.local(String home) {
    final configured = Platform.environment['XDG_STATE_HOME'];
    final state = Platform.isWindows
        ? Platform.environment['LOCALAPPDATA'] ??
              p.join(home, 'AppData', 'Local')
        : Platform.isMacOS
        ? p.join(home, 'Library', 'Application Support')
        : configured != null && p.isAbsolute(configured)
        ? configured
        : p.join(home, '.local', 'state');
    return RecentHistory(
      Directory(p.join(state, 'DesktopStorage', 'recent-v1')),
    );
  }

  Future<void> _prepare() async {
    if (await directory.exists()) return;
    await directory.parent.create(recursive: true);
    // createTemp creates a private (0700) directory on POSIX.
    final private = await directory.parent.createTemp('recent-init-');
    try {
      await private.rename(directory.path);
    } on FileSystemException {
      if (!await directory.exists()) rethrow;
    } finally {
      if (await private.exists()) await private.delete();
    }
  }

  /// Keep the first complete scan per UTC day and coverage, so a refresh
  /// does not replace the baseline with the growth the user just saw.
  Future<ActivityBaseline?> compareAndSave(ActivityScan scan) async {
    await _prepare();
    final cutoff = scan.time.subtract(recentWindow);
    ActivityBaseline? oldest;
    var savedToday = false;
    await for (final item in directory.list(followLinks: false)) {
      if (item is! File ||
          !RegExp(
            r'^\d+-[a-zA-Z0-9]+\.json$',
          ).hasMatch(p.basename(item.path))) {
        continue;
      }
      final timestamp = int.tryParse(p.basename(item.path).split('-').first);
      if (timestamp == null) continue;
      final time = DateTime.fromMillisecondsSinceEpoch(timestamp, isUtc: true);
      if (time.isBefore(cutoff)) {
        try {
          await item.delete();
        } on PathNotFoundException {
          /* Another instance expired it. */
        }
        continue;
      }
      if (time.isAfter(scan.time)) continue;
      try {
        final data = jsonDecode(await item.readAsString());
        if (data is! Map ||
            data['scope'] != scan.scope ||
            data['identity'] != scan.identity ||
            data['coverage'] != scan.coverage ||
            data['skipped'] != scan.skipped) {
          continue;
        }
        final bytes = Map<String, int>.from(data['bytes'] as Map);
        if (oldest == null || time.isBefore(oldest.time)) {
          oldest = ActivityBaseline(time, bytes);
        }
        if (time.year == scan.time.year &&
            time.month == scan.time.month &&
            time.day == scan.time.day) {
          savedToday = true;
        }
      } on FormatException {
        continue;
      } on TypeError {
        continue;
      } on PathNotFoundException {
        continue;
      }
    }
    if (!savedToday) {
      final temp = await directory.createTemp('write-');
      try {
        final file = File(p.join(temp.path, 'snapshot'));
        await file.writeAsString(
          jsonEncode({
            'scope': scan.scope,
            'identity': scan.identity,
            'coverage': scan.coverage,
            'skipped': scan.skipped,
            'bytes': {
              for (final g in scan.groups.entries) g.key: g.value.allocated,
            },
          }),
          flush: true,
        );
        final suffix = p.basename(temp.path).substring('write-'.length);
        await file.rename(
          p.join(
            directory.path,
            '${scan.time.millisecondsSinceEpoch}-$suffix.json',
          ),
        );
      } finally {
        await temp.delete(recursive: true);
      }
    }
    return oldest;
  }
}

class RecentItem {
  RecentItem(this.group, this.growth, this.time, this.score);
  final FolderActivity group;
  final int? growth;
  final DateTime time;
  final double score;
}

List<RecentItem> rankRecent(ActivityScan scan, ActivityBaseline? baseline) {
  final items = <RecentItem>[];
  for (final group in scan.groups.values) {
    final growth = baseline == null
        ? null
        : group.allocated - (baseline.bytes[group.source.path] ?? 0);
    final bytes = math.max(group.modified, growth ?? 0);
    if (bytes < minimumRecentBytes) continue;
    final modifiedAt = DateTime.fromMillisecondsSinceEpoch(
      group.lastModified * 1000,
      isUtc: true,
    );
    double weight(int amount, DateTime since) {
      final age = scan.time
          .difference(since)
          .inSeconds
          .clamp(0, recentWindow.inSeconds);
      return amount / (1 + age / recentWindow.inSeconds);
    }

    final modifiedScore = weight(group.modified, modifiedAt);
    // Growth could have happened at any point since the earlier observation.
    final growthScore = baseline == null ? 0.0 : weight(growth!, baseline.time);
    items.add(
      RecentItem(
        group,
        growth,
        growthScore > modifiedScore ? baseline!.time : modifiedAt,
        math.max(modifiedScore, growthScore),
      ),
    );
  }
  items.sort((a, b) {
    final score = b.score.compareTo(a.score);
    if (score != 0) return score;
    final date = b.time.compareTo(a.time);
    return date != 0
        ? date
        : a.group.source.path.compareTo(b.group.source.path);
  });
  return items;
}
