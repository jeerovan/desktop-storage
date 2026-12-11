// Run with dart run test/windows_helper_check.dart <packaged storage_fs.exe>.
import 'dart:convert';
import 'dart:io';
import 'package:path/path.dart' as p;
import '../integration_test/windows_restore.dart';

Future<void> main(List<String> args) async {
  if (!Platform.isWindows || args.length != 1) {
    throw ArgumentError('Expected a packaged Windows helper');
  }
  final helper = File(args.single).absolute.path;
  final fixture = await Directory(
    Platform.environment['USERPROFILE']!,
  ).createTemp('desktop-storage-native-');
  final store = await Directory(p.join(fixture.path, 'local')).create();
  void verify(bool value, String message) {
    if (!value) throw StateError(message);
  }

  Future<List<String>> run(List<String> command, {bool refuse = false}) async {
    final result = await Process.run(helper, command, stdoutEncoding: null);
    if (refuse) {
      verify(
        result.exitCode != 0,
        'Operation should have preserved the source',
      );
      return [];
    }
    verify(result.exitCode == 0, '${command.first} failed: ${result.stderr}');
    final output = utf8.decode(result.stdout as List<int>);
    return output.isEmpty
        ? []
        : output.substring(0, output.length - 1).split('\u0000');
  }

  Future<List<String>> row(FileSystemEntity item) async {
    final fields = await run(['list', item.parent.path]);
    for (var i = 0; i < fields.length; i += 7) {
      if (fields[i] == p.basename(item.path)) return fields.sublist(i, i + 7);
    }
    throw StateError('Expected entry missing from its parent');
  }

  try {
    final archive = await Directory(
      p.join(fixture.path, 'inactive-archive'),
    ).create();
    final oldFile = await File(
      p.join(archive.path, 'receipt'),
    ).writeAsString('four');
    final old = DateTime.now().subtract(const Duration(days: 180));
    await oldFile.setLastModified(old);
    final cutoff =
        (DateTime.now()
                    .subtract(const Duration(days: 90))
                    .millisecondsSinceEpoch ~/
                1000)
            .toString();
    final inactive = await run(['inactive', fixture.path, cutoff]);
    final archiveIndex = inactive.indexOf(archive.path);
    verify(
      archiveIndex >= 0 &&
          inactive[archiveIndex + 3] == '4' &&
          int.parse(inactive[archiveIndex + 4]) ==
              old.millisecondsSinceEpoch ~/ 1000,
      'Old content should qualify even if its directory was just created',
    );
    final dated = await run([
      'list-dated',
      archive.path,
      inactive[archiveIndex + 1],
      inactive[archiveIndex + 2],
    ]);
    verify(
      dated[7] == inactive[archiveIndex + 4],
      'Expanded file shows the actual modification time',
    );
    await oldFile.setLastModified(DateTime.now());
    verify(
      !(await run(['inactive', fixture.path, cutoff])).contains(archive.path),
      'A newly modified descendant excludes its folder',
    );
    await archive.delete(recursive: true);
    final root = p.rootPrefix(fixture.path);
    verify((await run(['volumes'])).contains(root), 'System volume missing');
    verify(
      int.parse((await run(['space', root])).single) > 0,
      'Free space missing',
    );
    final payload = await Directory(p.join(fixture.path, 'payload')).create();
    final fixtureFile = await File(
      p.join(payload.path, 'sample-é.txt'),
    ).writeAsString('12345');
    final external = await File(
      p.join(store.path, 'outside'),
    ).writeAsString('outside');
    final junction = Directory(p.join(payload.path, 'junction'));
    final link = await Process.run('cmd.exe', [
      '/d',
      '/c',
      'mklink',
      '/j',
      junction.path,
      store.path,
    ]);
    verify(link.exitCode == 0, 'Could not create test junction');
    try {
      final folder = await row(payload);
      final identity = folder.sublist(2, 4);
      verify(
        (await run(['size', payload.path, ...identity])).first == '5',
        'Scan followed a junction or lost bytes',
      );
      final alias = await row(junction);
      verify(
        alias[1] == 'link' && alias.last == 'no',
        'Junction should be excluded',
      );
      await run(['trash', junction.path, ...alias.sublist(2, 4)], refuse: true);
      final item = await row(fixtureFile);
      verify(
        item[4] == '5' && item[6] == 'yes',
        'File size or cleanup eligibility incorrect',
      );
      await run(['trash', fixtureFile.path, item[2], 'wrong-id'], refuse: true);
      verify(
        await fixtureFile.readAsString() == '12345',
        'Stale identity changed source',
      );
      // A real Windows sharing violation must leave the original intact.
      final blocked = await Process.run(
        'powershell.exe',
        [
          '-NoProfile',
          '-NonInteractive',
          '-Command',
          r"""
$handle = [IO.File]::Open($env:FIXTURE, 'Open', 'Read', 'None')
try {
  & $env:HELPER trash $env:FIXTURE $env:VOLUME $env:ENTRY_ID 2>$null
  if ($LASTEXITCODE -eq 0) { exit 1 }
} finally { $handle.Dispose() }
exit 0
""",
        ],
        environment: {
          'FIXTURE': fixtureFile.path,
          'HELPER': helper,
          'VOLUME': item[2],
          'ENTRY_ID': item[3],
        },
      );
      verify(
        blocked.exitCode == 0 && await fixtureFile.readAsString() == '12345',
        'A locked cleanup target must survive unchanged',
      );
      await run(['trash', fixtureFile.path, ...item.sublist(2, 4)]);
      verify(!await fixtureFile.exists(), 'File still present after recycle');
      await restoreWindowsFixture(fixtureFile);
      verify(
        await fixtureFile.readAsString() == '12345',
        'Restored bytes changed',
      );
      verify(
        await external.readAsString() == 'outside',
        'Junction target changed',
      );
    } finally {
      final unlink = await Process.run('cmd.exe', [
        '/d',
        '/c',
        'rmdir',
        junction.path,
      ]);
      verify(unlink.exitCode == 0, 'Could not detach disposable junction');
    }
    final folderIdentity = (await row(payload)).sublist(2, 4);
    await run(['trash', payload.path, ...folderIdentity]);
    verify(!await payload.exists(), 'Folder should have moved to Recycle Bin');
    await restoreWindowsFixture(payload);
    verify(
      await fixtureFile.readAsString() == '12345',
      'Restoring the folder lost a file',
    );
    final restricted = await Directory(
      p.join(payload.path, 'restricted'),
    ).create();
    final acl = await Process.run(
      'powershell.exe',
      [
        '-NoProfile',
        '-NonInteractive',
        '-Command',
        r"""
$ErrorActionPreference = 'Stop'
$original = Get-Acl -LiteralPath $env:RESTRICTED
$acl = Get-Acl -LiteralPath $env:RESTRICTED
$sid = [Security.Principal.WindowsIdentity]::GetCurrent().User
$acl.AddAccessRule([Security.AccessControl.FileSystemAccessRule]::new($sid, 'ListDirectory', 'Deny'))
try {
  Set-Acl -LiteralPath $env:RESTRICTED -AclObject $acl
  $listing = (& $env:HELPER list $env:PAYLOAD) -split ([char]0)
  $i = [Array]::IndexOf($listing, 'restricted')
  if ($LASTEXITCODE -ne 0 -or $i -lt 0 -or $listing[$i+1] -ne 'locked-folder') { throw 'Denied folder missing lock' }
  $spec = [Diagnostics.ProcessStartInfo]::new($env:HELPER, ('scan "{0}" {1} {2}' -f $env:PAYLOAD,$env:VOLUME,$env:ENTRY_ID))
  $spec.UseShellExecute = $false
  $spec.RedirectStandardInput = $true
  $spec.RedirectStandardOutput = $true
  $worker = [Diagnostics.Process]::Start($spec)
  $worker.StandardInput.Close()
  $result = $worker.StandardOutput.ReadToEnd().Split([char]0)
  $worker.WaitForExit()
  if ($worker.ExitCode -ne 0 -or $result[-2] -ne '3') { throw 'Partial parent missing lock' }
} finally { Set-Acl -LiteralPath $env:RESTRICTED -AclObject $original }
""",
      ],
      environment: {
        'HELPER': helper,
        'PAYLOAD': payload.path,
        'RESTRICTED': restricted.path,
        'VOLUME': folderIdentity[0],
        'ENTRY_ID': folderIdentity[1],
      },
    );
    verify(
      acl.exitCode == 0,
      'Windows ACL folder checks failed: ${acl.stderr}',
    );
    final env = {'LOCALAPPDATA': store.path};
    const sample = '{"name":"isolated-test","key":"synthetic-é"}';
    final save = await Process.start(helper, [
      'provider-save',
    ], environment: env);
    save.stdin.add(utf8.encode(sample));
    await save.stdin.close();
    verify(await save.exitCode == 0, 'DPAPI save failed');
    final read = await Process.run(
      helper,
      ['provider-read'],
      environment: env,
      stdoutEncoding: utf8,
    );
    verify(read.exitCode == 0 && read.stdout == sample, 'DPAPI reload failed');
    final cipher = await File(
      p.join(store.path, 'DesktopStorage', 'models.dpapi'),
    ).readAsBytes();
    verify(
      !latin1.decode(cipher).contains('synthetic'),
      'Stored record contains plaintext',
    );
    stdout.writeln(
      'Windows packaged helper passed drive, size, junction, identity, recycle/restore and DPAPI checks.',
    );
  } finally {
    await fixture.delete(recursive: true);
  }
}
