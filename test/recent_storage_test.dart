import 'fixture_path.dart';
import 'dart:io';
import 'package:desktop_storage/recent_storage.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const mib = 1024 * 1024;
  final today = DateTime.utc(2026, 9, 12, 12);
  FolderActivity group(String path, int size, int changed, int days) =>
      FolderActivity(
          identifyFolder(
            fixturePath('/scope'),
            fixturePath('/scope/$path'),
            fixturePath('/home/user'),
          ),
        )
        ..allocated = size * mib
        ..modified = changed * mib
        ..lastModified =
            today.subtract(Duration(days: days)).millisecondsSinceEpoch ~/ 1000;
  ActivityScan scan(
    List<FolderActivity> groups, {
    DateTime? time,
    String id = '1:2',
    String cover = '0',
  }) => ActivityScan(fixturePath('/scope'), time ?? today, id, cover, 0, {
    for (final g in groups) g.source.path: g,
  });

  test('rank balances activity and age, without rewarding dormant storage', () {
    final rows = rankRecent(
      scan([
        group('dormant', 1000, 1, 0),
        group('older', 200, 200, 7),
        group('newer', 160, 160, 0),
        group('large', 650, 400, 6),
        group('cutoff', 100, 100, 1),
        group('below', 100, 100, 0)..modified -= 1,
      ]),
      null,
    );
    expect(rows.map((r) => r.group.source.path), [
      fixturePath('/scope/large'),
      fixturePath('/scope/newer'),
      fixturePath('/scope/older'),
      fixturePath('/scope/cutoff'),
    ]);
    expect(rows.every((r) => r.growth == null), isTrue);
  });

  test('undated growth is bounded by its comparison interval', () {
    final baseline = ActivityBaseline(today.subtract(recentWindow), {
      fixturePath('/scope/rewrite'): 410 * mib,
    });
    final rows = rankRecent(
      scan([
        group('moved', 100, 0, 0),
        group('below', 100, 0, 0)..allocated -= 1,
        group('rewrite', 400, 160, 0),
      ]),
      baseline,
    );
    expect(rows.map((r) => r.group.source.path), [
      fixturePath('/scope/rewrite'),
      fixturePath('/scope/moved'),
    ]);
    expect(rows.first.growth, -10 * mib);
    expect(rows.last.growth, 100 * mib);
  });

  test(
    'folder ownership has a review action, respects scope, and can be unknown',
    () {
      final project = identifyFolder(
        fixturePath('/home/me'),
        fixturePath('/home/me/work/node_modules/pkg'),
        fixturePath('/home/me'),
      );
      expect(project.path, fixturePath('/home/me/work/node_modules'));
      expect(project.label, 'Node.js dependencies');
      expect(project.advice, contains('project'));
      expect(
        identifyFolder(
          fixturePath('/var/log/journal/x'),
          fixturePath('/var/log/journal/x'),
          fixturePath('/home/me'),
        ).path,
        fixturePath('/var/log/journal/x'),
      );
      if (!Platform.isWindows) {
        expect(
          identifyFolder(
            fixturePath('/'),
            fixturePath('/var/log/journal/x'),
            fixturePath('/home/me'),
          ).label,
          'systemd journal',
        );
      }
      expect(
        identifyFolder(
          fixturePath('/scope'),
          fixturePath('/scope/archive/nested'),
          fixturePath('/home/me'),
        ).label,
        'Unknown source',
      );
    },
  );

  test(
    'reopened history retains comparable baseline and expires old scans',
    () async {
      final dir = await Directory.systemTemp.createTemp('recent-history-test-');
      addTearDown(() => dir.delete(recursive: true));
      Future<ActivityBaseline?> record(
        int hours,
        int mb, {
        String id = '1:2',
        String cover = '0',
      }) => RecentHistory(Directory('${dir.path}/history')).compareAndSave(
        scan(
          [group('example', mb, 0, 0)],
          time: today.add(Duration(hours: hours)),
          id: id,
          cover: cover,
        ),
      );
      expect(await record(0, 10), isNull);
      expect(
        (await record(1, 30))!.bytes[fixturePath('/scope/example')],
        10 * mib,
      );
      expect(await record(2, 30, id: 'new-inode'), isNull);
      expect(await record(2, 30, cover: 'new-grant'), isNull);
      expect(
        (await record(48, 40))!.bytes[fixturePath('/scope/example')],
        10 * mib,
      );
      expect(
        (await record(8 * 24, 45))!.bytes[fixturePath('/scope/example')],
        40 * mib,
      );
      expect(await record(16 * 24, 60), isNull);
    },
  );
}
