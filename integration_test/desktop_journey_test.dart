import 'dart:io';
import 'windows_restore.dart';
import 'package:desktop_storage/filesystem.dart';
import 'package:desktop_storage/main.dart' as app;
import 'package:desktop_storage/browser_widgets.dart';
import 'package:desktop_storage/provider.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:path/path.dart' as p;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('browse from root, measure, trash, refresh and recover a file', (
    tester,
  ) async {
    final home = StorageFs().home;
    final fixture = await Directory(home).createTemp('desktop-storage-check-');
    final folder = await Directory(p.join(fixture.path, 'payload')).create();
    final name = '${p.basename(fixture.path)}.txt';
    final file = File(p.join(folder.path, name));
    await file.writeAsString('known bytes');
    if (Platform.isMacOS) {
      final protected = await Directory(
        p.join(fixture.path, 'albums', 'test.photoslibrary'),
      ).create(recursive: true);
      await File(p.join(protected.path, 'receipt')).writeAsString('x');
      await File(
        p.join(protected.parent.path, 'readable'),
      ).writeAsString('abc');
    }

    Future<void> until(
      bool Function() condition, {
      Duration timeout = const Duration(seconds: 60),
    }) async {
      final deadline = DateTime.now().add(timeout);
      while (!condition() && DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 75));
      }
      expect(condition(), isTrue);
    }

    Future<void> enter(String name, {bool requestsAccess = false}) async {
      final list = find.byType(ListView);
      await until(() => list.evaluate().isNotEmpty);
      final target = find.descendant(of: list, matching: find.text(name));
      final scrollable = find
          .descendant(of: list, matching: find.byType(Scrollable))
          .first;
      final current = tester.widget<Breadcrumbs>(find.byType(Breadcrumbs)).path;
      final end = DateTime.now().add(const Duration(seconds: 45));
      // Completed sizes can move a row above the viewport during a search.
      // Sweep from the top again at the end rather than dragging at the bottom.
      while (target.hitTestable().evaluate().isEmpty &&
          DateTime.now().isBefore(end)) {
        final position = tester.state<ScrollableState>(scrollable).position;
        final next = position.pixels + position.viewportDimension * 0.7;
        position.jumpTo(
          position.pixels >= position.maxScrollExtent
              ? 0
              : next.clamp(0.0, position.maxScrollExtent),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(
        target.hitTestable(),
        findsOneWidget,
        reason: 'folder row is visible',
      );
      await tester.tap(target.hitTestable());
      await tester.pump();
      if (!requestsAccess) {
        await until(
          () =>
              tester.widget<Breadcrumbs>(find.byType(Breadcrumbs)).path ==
                  p.join(current, name) &&
              list.evaluate().isNotEmpty,
        );
      }
    }

    try {
      app.main();
      await tester.pump();
      for (final part in p.split(fixture.path).skip(1)) {
        await enter(part);
      }
      expect(find.widgetWithText(TextButton, '/'), findsNothing);
      if (Platform.isMacOS) {
        final inherited = find.byTooltip('Contains items that require access');
        await until(
          () =>
              inherited.evaluate().isNotEmpty &&
              find.text('3 B').evaluate().isNotEmpty,
        );
        await enter('albums');
        await until(
          () => find.byTooltip('Folder access required').evaluate().isNotEmpty,
        );
        await enter('test.photoslibrary', requestsAccess: true);
        await until(
          () => find.text('Request access').hitTestable().evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Request access'));
        await until(() => find.text('receipt').evaluate().isNotEmpty);
        await tester.tap(
          find.widgetWithText(TextButton, p.basename(fixture.path)),
        );
        await until(() => find.text('4 B').evaluate().isNotEmpty);
        expect(inherited, findsNothing);
      }
      await until(() => find.text('11 B').evaluate().isNotEmpty);
      await enter('payload');
      await until(() => find.text(name).evaluate().isNotEmpty);
      await tester.tap(
        find.widgetWithText(TextButton, p.basename(fixture.path)),
      );
      await until(
        () =>
            tester.widget<Breadcrumbs>(find.byType(Breadcrumbs)).path ==
                fixture.path &&
            find.text('payload').evaluate().isNotEmpty &&
            find.text('11 B').evaluate().isNotEmpty,
      );

      await enter('payload');
      await until(() => find.text(name).evaluate().isNotEmpty);
      Future<void> openMenuItem(String item) async {
        await tester.tap(find.byTooltip('More options'));
        await tester.pumpAndSettle();
        expect(find.text('About'), findsNothing);
        await tester.tap(find.text(item));
        await tester.pumpAndSettle();
      }

      await openMenuItem('Guide');
      expect(find.text('Reading sizes'), findsOneWidget);
      await tester.pageBack();
      await tester.pumpAndSettle();
      await openMenuItem('AI');
      await until(() => find.text('Analyze storage').evaluate().isNotEmpty);
      await tester.tap(find.text('Add model'));
      await until(() => find.byType(TextField).evaluate().length == 4);
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      await tester.pageBack();
      await tester.pumpAndSettle();
      expect(find.text(name), findsOneWidget);
      // Set only on hosts with an isolated, initially empty OS credential store.
      const endpoint = String.fromEnvironment('TEST_PROVIDER_BASE');
      const model = String.fromEnvironment('TEST_PROVIDER_MODEL');
      if (endpoint.isNotEmpty) {
        expect(await DirectoryAI().read(), isNull);
        await tester.tap(find.text('Ask AI'));
        await until(() => find.text('Add model').evaluate().isNotEmpty);
        await tester.tap(find.text('Add model'));
        await until(() => find.byType(TextField).evaluate().length == 4);
        await tester.enterText(find.byType(TextField).at(0), 'Test profile');
        await tester.enterText(find.byType(TextField).at(1), endpoint);
        await tester.enterText(find.byType(TextField).at(2), model);
        await tester.tap(find.text('Save model'));
        await until(
          () => find.text('Continue with selected model').evaluate().isNotEmpty,
        );
        await tester.tap(find.text('Continue with selected model'));
        await until(
          () => find.text('Share directory metadata?').evaluate().isNotEmpty,
        );
        await tester.pumpAndSettle();
        final preview = find.widgetWithText(
          AlertDialog,
          'Share directory metadata?',
        );
        expect(
          find.descendant(
            of: preview,
            matching: find.textContaining(file.path),
          ),
          findsNothing,
        );
        expect(
          find.descendant(of: preview, matching: find.textContaining(endpoint)),
          findsOneWidget,
        );
        await tester.tap(find.text('Cancel'));
        await until(() => find.text('Ask AI').evaluate().isNotEmpty);
        await tester.pumpAndSettle();
        expect((await DirectoryAI().read())?.model, model);
        await tester.tap(find.text('Ask AI'));
        await until(() => find.text('Send').evaluate().isNotEmpty);
        await tester.tap(find.text('Send'));
        await until(
          () => find
              .byKey(const ValueKey('directory-explanation'))
              .evaluate()
              .isNotEmpty,
          timeout: const Duration(seconds: 190),
        );
        expect(find.text('Move to Trash'), findsNothing);
      }
      await tester.longPress(find.text(name));
      await tester.pumpAndSettle();
      expect(find.textContaining('Logical size: 11 B'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SelectionRing).first);
      await tester.pump();
      await tester.tap(find.text('Move to Trash'));
      await until(() => find.text('Empty folder').evaluate().isNotEmpty);
      expect(await file.exists(), isFalse);
      expect(find.text('Moved 1 to Trash.'), findsOneWidget);
      await tester.tap(
        find.widgetWithText(TextButton, p.basename(fixture.path)),
      );
      await until(() => find.text('0 B').evaluate().isNotEmpty);

      if (Platform.isLinux) {
        final restored = await Process.run('gio', [
          'trash',
          '--restore',
          'trash:///$name',
        ]);
        expect(restored.exitCode, 0, reason: restored.stderr.toString());
      } else if (Platform.isWindows) {
        await restoreWindowsFixture(file);
      } else {
        await File(p.join(home, '.Trash', name)).rename(file.path);
      }
      await tester.tap(find.byTooltip('Home'));
      await until(
        () =>
            tester.widget<Breadcrumbs>(find.byType(Breadcrumbs)).path ==
                StorageFs().root &&
            find.byType(ListView).evaluate().isNotEmpty,
      );
      expect(await file.readAsString(), 'known bytes');
    } finally {
      await tester.pumpWidget(const SizedBox());
      await fixture.delete(recursive: true);
    }
  });
}
