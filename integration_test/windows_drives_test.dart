import 'dart:io';
import 'package:desktop_storage/browser_widgets.dart';
import 'package:desktop_storage/filesystem.dart';
import 'package:desktop_storage/main.dart' as app;
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  testWidgets('open a mapped drive explicitly and recover after reconnection', (
    tester,
  ) async {
    final fs = StorageFs();
    final used = (await fs.volumes()).map((v) => v.toUpperCase()).toSet();
    final letter = 'ZYXWVUTSRQPONMLKJIHGFED'
        .split('')
        .firstWhere((s) => !used.contains('$s:\\'));
    final drive = '$letter:';
    final root = '$drive\\';
    final fixture = await Directory.systemTemp.createTemp(
      'desktop-storage-drive-',
    );
    final subst = p.join(
      Platform.environment['SystemRoot']!,
      'System32',
      'subst.exe',
    );
    bool mapped = false;
    Future<void> map() async {
      final result = await Process.run(subst, [drive, fixture.path]);
      expect(
        result.exitCode,
        0,
        reason: 'Reserve the unused drive for this fixture',
      );
      mapped = true;
    }

    Future<void> unmap() async {
      final mappings = (await Process.run(
        subst,
        [],
      )).stdout.toString().split('\n');
      expect(
        mappings.any(
          (line) =>
              line.toUpperCase().startsWith(drive) &&
              line.trim().toLowerCase().endsWith(fixture.path.toLowerCase()),
        ),
        isTrue,
        reason: 'Only remove the mapping owned by this test',
      );
      expect((await Process.run(subst, [drive, '/D'])).exitCode, 0);
      mapped = false;
    }

    Future<void> until(bool Function() condition, String message) async {
      final deadline = DateTime.now().add(const Duration(seconds: 45));
      while (!condition() && DateTime.now().isBefore(deadline)) {
        await tester.pump(const Duration(milliseconds: 75));
      }
      expect(condition(), isTrue, reason: message);
    }

    try {
      await File(
        p.join(fixture.path, 'drive-fixture.txt'),
      ).writeAsString('volume');
      await map();
      app.main();
      await tester.pump();
      final list = find.byType(ListView);
      await until(() => list.evaluate().isNotEmpty, 'system drive loaded');
      final target = find.descendant(of: list, matching: find.text(root));
      final scroll = find
          .descendant(of: list, matching: find.byType(Scrollable))
          .first;
      final end = DateTime.now().add(const Duration(seconds: 45));
      while (target.hitTestable().evaluate().isEmpty &&
          DateTime.now().isBefore(end)) {
        final position = tester.state<ScrollableState>(scroll).position;
        position.jumpTo(
          position.pixels >= position.maxScrollExtent
              ? 0
              : (position.pixels + position.viewportDimension * 0.7).clamp(
                  0.0,
                  position.maxScrollExtent,
                ),
        );
        await tester.pump(const Duration(milliseconds: 60));
      }
      expect(
        target.hitTestable(),
        findsOneWidget,
        reason: 'mapped drive row is visible',
      );
      await tester.tap(target.hitTestable());
      await tester.pump();
      await until(
        () => find.text('Request access').hitTestable().evaluate().isNotEmpty,
        'explicit drive choice',
      );
      await tester.tap(find.text('Request access'));
      final file = find.text('drive-fixture.txt');
      await until(() => file.evaluate().isNotEmpty, 'mapped drive contents');
      expect(tester.widget<Breadcrumbs>(find.byType(Breadcrumbs)).path, root);
      await unmap();
      await tester.tap(find.byTooltip('Refresh'));
      await until(
        () =>
            file.evaluate().isEmpty &&
            list.evaluate().isEmpty &&
            find.byType(CircularProgressIndicator).evaluate().isEmpty,
        'disconnected drive clears stale rows',
      );
      await map();
      await tester.tap(find.byTooltip('Refresh'));
      await until(
        () => file.evaluate().isNotEmpty,
        'refresh recovers the reconnected drive',
      );
      await tester.tap(find.byTooltip('Home'));
      await until(
        () =>
            tester.widget<Breadcrumbs>(find.byType(Breadcrumbs)).path ==
                fs.root &&
            list.evaluate().isNotEmpty,
        'Home returns to the system drive',
      );
    } finally {
      await tester.pumpWidget(const SizedBox());
      if (mapped) await unmap();
      await fixture.delete(recursive: true);
    }
  }, skip: !Platform.isWindows);
}
