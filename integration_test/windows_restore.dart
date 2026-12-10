import 'dart:io';

/// Restore only the test fixture whose original name and parent both match.
Future<void> restoreWindowsFixture(FileSystemEntity file) async {
  const script = r'''
$ErrorActionPreference = 'Stop'
$shell = New-Object -ComObject Shell.Application
$bin = $shell.Namespace(10)
$match = @($bin.Items() | Where-Object {
  $_.ExtendedProperty('System.FileName') -eq [IO.Path]::GetFileName($env:RESTORE_FIXTURE) -and
  $_.ExtendedProperty('System.Recycle.DeletedFrom') -eq [IO.Path]::GetDirectoryName($env:RESTORE_FIXTURE)
})
if ($match.Count -ne 1) { throw 'Expected exactly one matching recycled fixture' }
$match[0].InvokeVerb('undelete')
''';
  final result = await Process.run(
    'powershell.exe',
    ['-NoProfile', '-NonInteractive', '-Command', script],
    environment: {'RESTORE_FIXTURE': file.path},
  );
  if (result.exitCode != 0) throw StateError(result.stderr.toString());
  final deadline = DateTime.now().add(const Duration(seconds: 15));
  while (!await file.exists() && DateTime.now().isBefore(deadline)) {
    await Future<void>.delayed(const Duration(milliseconds: 100));
  }
  if (!await file.exists()) {
    throw StateError('The Shell did not restore the fixture.');
  }
}
