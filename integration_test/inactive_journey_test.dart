import 'dart:io';
import 'package:desktop_storage/browser_widgets.dart';
import 'package:desktop_storage/filesystem.dart';
import 'package:desktop_storage/main.dart' as app;
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;
import 'browser_navigation.dart';
import 'windows_restore.dart';

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'inactive folders reflect real recursive dates and use system Trash',
    (tester) async {
      final nav = BrowserNavigation(tester);
      final fixture = await Directory(
        StorageFs().home,
      ).createTemp('desktop-storage-inactive-');
      final name = '${p.basename(fixture.path)}-archive';
      final archive = await Directory(p.join(fixture.path, name)).create();
      final file = await File(
        p.join(archive.path, 'receipt.txt'),
      ).writeAsString('known bytes');
      final old = DateTime.now().subtract(const Duration(days: 200));
      await file.setLastModified(old);
      final sibling = await Directory(
        p.join(fixture.path, 'keep-archive'),
      ).create();
      final keepFile = await File(
        p.join(sibling.path, 'keep.txt'),
      ).writeAsString('keep');
      await keepFile.setLastModified(old);
      Future<void> waitText(String label) =>
          nav.until(() => find.text(label).hitTestable().evaluate().isNotEmpty);
      Future<void> move() async {
        await tester.tap(
          find.byWidgetPredicate((w) => w is SelectionRing && w.name == name),
        );
        await waitText('Move to Trash');
        await tester.tap(find.text('Move to Trash'));
        await waitText('Confirm');
        await tester.tap(find.text('Confirm'));
        await nav.until(() => find.text(name).evaluate().isEmpty);
        expect(find.text('keep.txt').hitTestable(), findsOneWidget);
      }

      try {
        app.main();
        await tester.pump();
        for (final part in p.split(fixture.path).skip(1)) {
          await nav.enter(part);
        }
        await tester.tap(find.text('Inactive'));
        await waitText('Older than (months)');
        await waitText(name);
        await tester.tap(find.text('keep-archive'));
        await waitText('keep.txt');
        await tester.tap(find.text(name));
        await waitText('receipt.txt');
        expect(find.text('11 B'), findsNWidgets(2));
        // A change after selecting a candidate must keep the actual files safe.
        await file.setLastModified(DateTime.now());
        await move();
        expect(await file.exists(), isTrue);
        await file.setLastModified(old);
        await tester.tap(find.byTooltip('Refresh inactive folders'));
        await waitText(name);
        await tester.tap(find.text('keep-archive'));
        await waitText('keep.txt');
        await move();
        expect(await archive.exists(), isFalse);
        if (Platform.isMacOS) {
          await Directory(
            p.join(StorageFs().home, '.Trash', name),
          ).rename(archive.path);
        } else if (Platform.isLinux) {
          final r = await Process.run('gio', [
            'trash',
            '--restore',
            'trash:///$name',
          ]);
          expect(r.exitCode, 0, reason: r.stderr.toString());
        } else {
          await restoreWindowsFixture(archive);
        }
        expect(await file.readAsString(), 'known bytes');
        await tester.tap(find.text('All'));
        await nav.until(() => find.byType(Breadcrumbs).evaluate().isNotEmpty);
        await waitText(name);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await fixture.delete(recursive: true);
      }
    },
  );
}
