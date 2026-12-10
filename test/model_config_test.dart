import 'dart:convert';
import 'dart:io';
import 'package:desktop_storage/model_config.dart';
import 'package:desktop_storage/model_profiles.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  const remote = ProviderSettings(
    'https://api.example/v1',
    'remote-id',
    'test-key',
    name: 'Work',
  );
  const local = ProviderSettings(
    'http://localhost:8000/v1',
    'offline',
    '',
    name: 'Local',
  );
  final source = ModelProfiles([remote, local], 'Local');

  test(
    'a backup with keys restores all profiles, their order and selection',
    () {
      final file = encodeModelConfig(source, includeKeys: true);
      final restored = previewModelConfig(file, ModelProfiles([], null));
      expect(restored.merged.encode(), source.encode());
    },
  );
  test(
    'keyless import keeps unrelated profiles and keys only for the same endpoint',
    () {
      final book = ModelProfiles([
        const ProviderSettings(
          'https://new.example/v1',
          'new',
          'ignored',
          name: 'WORK',
        ),
        local,
      ], 'WORK');
      final raw = encodeModelConfig(book, includeKeys: false);
      final rows = (jsonDecode(raw) as Map)['profiles'] as List;
      expect(rows.every((p) => !(p as Map).containsKey('key')), isTrue);
      final existing = ModelProfiles([
        remote,
        const ProviderSettings(
          'http://localhost:8000/v1/',
          'prior',
          'retained',
          name: 'Local',
        ),
        const ProviderSettings(
          'https://other.example',
          'other',
          'untouched',
          name: 'Other',
        ),
      ], 'Other');
      final result = previewModelConfig(raw, existing);
      expect(result.updated, 2);
      expect(result.merged.active!.name, 'WORK');
      expect(result.merged.active!.key, '');
      expect(result.merged.profiles.map((p) => p.key), [
        '',
        'retained',
        'untouched',
      ]);
      expect(
        previewModelConfig(raw, result.merged).merged.encode(),
        result.merged.encode(),
      );
    },
  );

  test('rejects malformed and unsupported configs without exposing input', () {
    final json =
        jsonDecode(encodeModelConfig(source, includeKeys: true)) as Map;
    final first = (json['profiles'] as List).first as Map;
    for (final raw in [
      '{"test-key":',
      jsonEncode({...json, 'version': 77}),
      jsonEncode({...json, 'selected': 'unknown'}),
      jsonEncode({
        ...json,
        'profiles': [
          first,
          {...first, 'name': 'work'},
        ],
      }),
      jsonEncode({
        ...json,
        'profiles': [
          first,
          {
            ...first,
            'name': 'Local',
            'base': 'https://user:private@example.org',
          },
        ],
      }),
      jsonEncode({
        ...json,
        'profiles': [
          {...first, 'key': 42},
        ],
      }),
    ]) {
      expect(
        () => previewModelConfig(raw, source),
        throwsA(
          isA<FormatException>().having(
            (e) => e.toString(),
            'safe error',
            isNot(contains('test-key')),
          ),
        ),
      );
    }
  });

  test(
    'replaces the chosen file privately and rejects oversized input',
    () async {
      final dir = await Directory.systemTemp.createTemp('model-config-test-');
      addTearDown(() => dir.delete(recursive: true));
      final path = '${dir.path}/backup.json';
      const files = ModelConfigFiles();
      final raw = encodeModelConfig(source, includeKeys: true);
      await File(path).writeAsString('previous');
      await files.write(path, raw);
      expect(await files.read(path), raw);
      if (Platform.isMacOS || Platform.isLinux) {
        expect((await File(path).stat()).mode & 0x1ff, 0x180);
      } else if (Platform.isWindows) {
        final permissions = await Process.run(
          'powershell.exe',
          [
            '-NoProfile',
            '-NonInteractive',
            '-Command',
            r'''
$acl = Get-Acl -LiteralPath $env:FIXTURE_EXPORT
$user = [Security.Principal.WindowsIdentity]::GetCurrent().User
$rules = @($acl.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
if (!$acl.AreAccessRulesProtected -or $rules.Count -ne 1 -or $rules[0].IdentityReference -ne $user) { exit 1 }
''',
          ],
          environment: {'FIXTURE_EXPORT': path},
        );
        expect(
          permissions.exitCode,
          0,
          reason: 'Replaced export is private to its owner',
        );
      }
      final oversized = File(path).openWrite();
      oversized.add(List.filled(256 * 1024 + 1, 32));
      await oversized.close();
      await expectLater(files.read(path), throwsFormatException);
    },
  );
}
