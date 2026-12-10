import 'dart:io';
import 'package:desktop_storage/filesystem.dart';
import 'dart:math';
import 'dart:typed_data';
import 'package:desktop_storage/main.dart' as app;
import 'package:desktop_storage/browser_widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets(
    'Recent shows writes, then measured growth, and opens the source',
    (tester) async {
      final fixture = await Directory(
        StorageFs().home,
      ).createTemp('desktop-storage-recent-');
      final package = await Directory(
        p.join(fixture.path, 'project', 'node_modules', 'pkg'),
      ).create(recursive: true);
      final archive = await Directory(p.join(fixture.path, 'archive')).create();
      final unchanged = await Directory(
        p.join(fixture.path, 'dormant'),
      ).create();
      final random = Random(42);
      final chunk = Uint8List.fromList(
        List.generate(256 * 1024, (_) => random.nextInt(256)),
      );
      Future<void> allocate(
        Directory dir,
        String name,
        int mib,
        int daysAgo,
      ) async {
        final file = File(p.join(dir.path, name));
        final stream = await file.open(mode: FileMode.write);
        try {
          for (var i = 0; i < mib * 4; i++) {
            await stream.writeFrom(chunk);
          }
          await stream.flush();
        } finally {
          await stream.close();
        }
        await file.setLastModified(
          DateTime.now().subtract(Duration(days: daysAgo)),
        );
      }

      Future<void> until(bool Function() done, String reason) async {
        final deadline = DateTime.now().add(const Duration(seconds: 60));
        while (!done() && DateTime.now().isBefore(deadline)) {
          await tester.pump(const Duration(milliseconds: 80));
        }
        expect(done(), isTrue, reason: reason);
      }

      Future<void> enter(String name, String path) async {
        final list = find.byType(ListView);
        await until(() => list.evaluate().isNotEmpty, 'directory listing');
        final target = find.descendant(of: list, matching: find.text(name));
        await tester.scrollUntilVisible(
          target,
          250,
          scrollable: find
              .descendant(of: list, matching: find.byType(Scrollable))
              .first,
          maxScrolls: 400,
        );
        await Scrollable.ensureVisible(tester.element(target), alignment: 0.5);
        await tester.pump();
        await until(
          () => target.hitTestable().evaluate().isNotEmpty,
          'tappable folder',
        );
        await tester.tap(target.hitTestable());
        await until(
          () =>
              tester.widget<Breadcrumbs>(find.byType(Breadcrumbs)).path ==
                  path &&
              list.evaluate().isNotEmpty,
          'entered folder',
        );
      }

      Future<void> recent() async {
        await tester.tap(find.byTooltip('More options'));
        await until(
          () => find.text('Recent').hitTestable().evaluate().isNotEmpty,
          'Recent menu item',
        );
        await tester.tap(find.text('Recent').hitTestable());
        await until(
          () => find.text('Scan again').hitTestable().evaluate().isNotEmpty,
          'scan completed',
        );
        await until(
          () => find.byType(Breadcrumbs).evaluate().isEmpty,
          'Recent route fully visible',
        );
      }

      try {
        await allocate(package, 'installed.bin', 100, 2);
        await allocate(unchanged, 'old.bin', 101, 15);
        app.main();
        await tester.pump();
        var current = StorageFs().root;
        for (final part in p.split(fixture.path).skip(1)) {
          current = p.join(current, part);
          await enter(part, current);
        }
        await until(
          () => find.text('Measured Size: 210.8 MB').evaluate().isNotEmpty,
          'footer shows the decimal size of the 201 MiB fixture',
        );
        await recent();
        expect(find.textContaining('At least 104.9 MB'), findsOneWidget);
        expect(
          find.text('Likely source · Node.js dependencies'),
          findsOneWidget,
        );
        expect(
          find.text('104.9 MB in recently modified files'),
          findsOneWidget,
        );
        expect(find.text('dormant'), findsNothing);
        expect(
          find.textContaining('1 qualifying folder group'),
          findsOneWidget,
        );
        await tester.pageBack();
        await until(
          () => find
              .byTooltip('More options')
              .hitTestable()
              .evaluate()
              .isNotEmpty,
          'back to listing',
        );
        await allocate(archive, 'imported.bin', 110, 20);
        await recent();
        expect(
          find.textContaining('2 qualifying folder groups'),
          findsOneWidget,
        );
        expect(find.text('Unknown source'), findsOneWidget);
        expect(find.text('+115.3 MB net change'), findsOneWidget);
        expect(find.text('0 B in recently modified files'), findsOneWidget);
        expect(find.text('archive'), findsOneWidget);
        final open = find.widgetWithText(TextButton, 'Open folder').first;
        await tester.ensureVisible(open);
        await tester.tap(open);
        await until(
          () => find.text('imported.bin').evaluate().isNotEmpty,
          'opened top-ranked folder',
        );
        expect(
          tester.widget<Breadcrumbs>(find.byType(Breadcrumbs)).path,
          archive.path,
        );
        expect(find.text('Move to Trash'), findsNothing);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await fixture.delete(recursive: true);
      }
    },
  );
}
