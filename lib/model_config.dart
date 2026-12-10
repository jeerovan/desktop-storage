import 'dart:convert';
import 'dart:io';
import 'package:file_selector/file_selector.dart';
import 'package:path/path.dart' as p;
import 'model_profiles.dart';

const _format = 'desktop-storage-models';
const _maxFileBytes = 256 * 1024;
const _jsonTypes = [
  XTypeGroup(
    label: 'JSON',
    extensions: ['json'],
    uniformTypeIdentifiers: ['public.json'],
  ),
];

String encodeModelConfig(ModelProfiles book, {required bool includeKeys}) {
  return const JsonEncoder.withIndent('  ').convert({
    'format': _format,
    'version': 1,
    'selected': book.selected,
    'profiles': [
      for (final profile in book.profiles)
        if (includeKeys)
          profile.asJson()
        else
          (profile.asJson()..remove('key')),
    ],
  });
}

typedef ConfigPreview = ({
  ModelProfiles merged,
  List<ProviderSettings> incoming,
  int updated,
});

ConfigPreview previewModelConfig(String raw, ModelProfiles current) {
  Object? data;
  try {
    data = jsonDecode(raw);
  } on FormatException {
    // The decoder's error includes input text, which could contain credentials.
    throw const FormatException('This file is not valid JSON.');
  }
  if (data is! Map || data['format'] != _format || data['version'] != 1) {
    throw const FormatException(
      'Choose a supported Desktop Storage model configuration.',
    );
  }
  final rows = data['profiles'];
  final selected = data['selected'];
  if (rows is! List || rows.isEmpty || selected is! String) {
    throw const FormatException(
      'The file must contain models and a selected model.',
    );
  }
  final remaining = {for (final p in current.profiles) p.name.toLowerCase(): p};
  final incoming = <ProviderSettings>[];
  var updated = 0;
  for (final row in rows) {
    if (row is! Map) throw const FormatException('Invalid model profile.');
    final name = row['name'],
        model = row['model'],
        base = row['base'],
        key = row['key'];
    if (name is! String ||
        name.isEmpty ||
        name != name.trim() ||
        model is! String ||
        model.trim().isEmpty ||
        base is! String ||
        !validModelBase(base) ||
        (row.containsKey('key') && key is! String)) {
      throw const FormatException(
        'A model has an invalid name, model ID, base URL or key.',
      );
    }
    final prior = remaining.remove(name.toLowerCase());
    if (prior != null) updated++;
    // A keyless import can retain the local key only for the same destination.
    final retainedKey =
        prior?.endpoint == ProviderSettings(base, model, '').endpoint
        ? prior!.key
        : '';
    incoming.add(
      ProviderSettings(base, model, key as String? ?? retainedKey, name: name),
    );
  }
  final imported = ModelProfiles(incoming, selected);
  final merged = ModelProfiles([
    ...imported.profiles,
    ...remaining.values,
  ], selected);
  if (utf8.encode(merged.encode()).length > modelStoreByteLimit) {
    throw const FormatException(
      'The combined profiles exceed the keyring size limit.',
    );
  }
  return (merged: merged, incoming: imported.profiles, updated: updated);
}

class ModelConfigFiles {
  const ModelConfigFiles();
  Future<String?> chooseExport() async => (await getSaveLocation(
    suggestedName: 'desktop-storage-models.json',
    acceptedTypeGroups: _jsonTypes,
  ))?.path;
  Future<String?> chooseImport() async =>
      (await openFile(acceptedTypeGroups: _jsonTypes))?.path;

  Future<String> read(String path) async {
    if (await FileSystemEntity.type(path) != FileSystemEntityType.file) {
      throw const FormatException('Choose a regular JSON file.');
    }
    final input = await File(path).open();
    try {
      if (await input.length() > _maxFileBytes) {
        throw const FormatException('The configuration file exceeds 256 KiB.');
      }
      final bytes = await input.read(_maxFileBytes + 1);
      if (bytes.length > _maxFileBytes) {
        throw const FormatException('The configuration file exceeds 256 KiB.');
      }
      try {
        return utf8.decode(bytes);
      } on FormatException {
        throw const FormatException('The configuration must be UTF-8 JSON.');
      }
    } finally {
      await input.close();
    }
  }

  Future<void> write(String path, String json) async {
    final dest = File(path);
    final temp = await dest.parent.createTemp('.desktop-storage-export-');
    try {
      final file = await File(p.join(temp.path, 'config')).create();
      if (Platform.isWindows) {
        final shell = p.join(
          Platform.environment['SystemRoot']!,
          'System32',
          'WindowsPowerShell',
          'v1.0',
          'powershell.exe',
        );
        const restrictAccess = r'''
$ErrorActionPreference = 'Stop'
$path = $env:DESKTOP_STORAGE_EXPORT_FILE
$user = [Security.Principal.WindowsIdentity]::GetCurrent().User
$acl = New-Object Security.AccessControl.FileSecurity
$acl.SetAccessRuleProtection($true, $false)
$acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($user, 'FullControl', 'Allow'))
Set-Acl -LiteralPath $path -AclObject $acl
$actual = Get-Acl -LiteralPath $path
$rules = @($actual.GetAccessRules($true, $true, [Security.Principal.SecurityIdentifier]))
if (!$actual.AreAccessRulesProtected -or $rules.Count -ne 1 -or $rules[0].IdentityReference -ne $user) {
  throw 'The destination cannot protect model configuration files.'
}
''';
        final result = await Process.run(
          shell,
          ['-NoProfile', '-NonInteractive', '-Command', restrictAccess],
          environment: {'DESKTOP_STORAGE_EXPORT_FILE': file.path},
        );
        if (result.exitCode != 0) {
          throw const FileSystemException('Could not protect the export file.');
        }
      } else if (Platform.isLinux || Platform.isMacOS) {
        final mode = await Process.run('/bin/chmod', ['600', file.path]);
        if (mode.exitCode != 0) {
          throw const FileSystemException('Could not protect the export file.');
        }
      }
      await file.writeAsString(json, flush: true);
      await file.rename(dest.path);
    } finally {
      await temp.delete(recursive: true);
    }
  }
}
