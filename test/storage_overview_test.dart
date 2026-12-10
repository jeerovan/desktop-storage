import 'fixture_path.dart';
import 'dart:convert';
import 'package:desktop_storage/filesystem.dart';
import 'package:desktop_storage/provider.dart';
import 'package:desktop_storage/size_cache.dart';
import 'package:desktop_storage/storage_overview.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test(
    'legacy credentials survive migration, rename, selection and deletion',
    () {
      final initial = ModelProfiles.decode(
        '{"base":"https://a.test/v1","model":"old","key":"fixture-value"}',
      );
      final first = initial.active!;
      final second = ProviderSettings(
        'https://b.test/v1',
        'new',
        '',
        name: 'Work',
      );
      final added = initial.put(second);
      expect(added.selected, 'old');
      expect(
        () => added.put(
          ProviderSettings('https://c.test', 'id', '', name: 'WORK'),
        ),
        throwsFormatException,
      );
      final selected = ModelProfiles.decode(
        ModelProfiles(added.profiles, 'Work').encode(),
      );
      expect(selected.active!.base, 'https://b.test/v1');
      expect(selected.profiles.first.key, first.key);
      final renamed = selected.put(
        ProviderSettings(second.base, second.model, '', name: 'Local'),
        previous: selected.active,
      );
      expect(renamed.selected, 'Local');
      final last = renamed.remove(renamed.active!);
      expect(last.active!.name, 'old');
      final empty = ModelProfiles.decode(last.remove(last.active!).encode());
      expect(empty.active, isNull);
      expect(empty.encode(), isNot(contains(first.key)));
    },
  );

  test(
    'overview uses independent coverage and filters protected, partial and removed examples',
    () {
      final cache = SizeCache();
      final index = StorageIndex();
      void folder(
        String path,
        int bytes, {
        bool eligible = true,
        String? issue,
        String dev = '1',
      }) {
        cache.put(path, (
          device: dev,
          inode: path,
          bytes: bytes,
          allocated: 512,
          denied: false,
          containsLockedItems: false,
          reviewable: eligible,
          issue: issue,
        ));
      }

      folder(fixturePath('/data'), 100, eligible: false);
      folder(fixturePath('/data/backup'), 90);
      folder(fixturePath('/data/incomplete'), 4, issue: 'Permission denied');
      folder(fixturePath('/data/external/archive'), 50, dev: '2');
      index.remember(fixturePath('/data'), [
        StorageEntry(
          fixturePath('/data/report'),
          'file',
          '1',
          '4',
          10,
          512,
          true,
        ),
        StorageEntry(
          fixturePath('/data/external'),
          'mount',
          '2',
          '9',
          null,
          null,
          false,
        ),
      ]);
      index.remember(fixturePath('/data/external'), [
        StorageEntry(
          fixturePath('/data/external/loose'),
          'file',
          '2',
          '3',
          3,
          512,
          false,
        ),
      ]);
      final overview = index.snapshot(cache);
      final data = jsonDecode(overview.metadata);
      expect(data['areas'], [
        {'name': 'data', 'logicalBytes': 153},
      ]);
      expect(overview.candidates.values.toSet(), {
        fixturePath('/data/backup'),
        fixturePath('/data/report'),
        fixturePath('/data/external/archive'),
      });
      expect(overview.metadata, isNot(contains('/data/')));
      cache.invalidate(fixturePath('/data/backup'));
      index.invalidate(fixturePath('/data/backup'));
      expect(
        index.snapshot(cache).candidates.values,
        isNot(contains(fixturePath('/data/backup'))),
      );
    },
  );
}
