import 'dart:convert';
import 'dart:io';

import 'package:desktop_storage/main.dart' as app;
import 'package:desktop_storage/provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';

// The desktop runner drives the native Save and Open panels to this disposable
// directory. The native credential service must also be isolated for this run.
void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  const isolated = bool.fromEnvironment('TEST_ISOLATED_MODEL_STORE');
  const folder = String.fromEnvironment('TEST_MODEL_CONFIG_DIRECTORY');
  testWidgets('export all models and import them through the AI page', (
    tester,
  ) async {
    final store = ProfileStore();
    expect((await store.load()).profiles, isEmpty);
    final dest = File('$folder/desktop-storage-models.json');
    expect(await dest.exists(), isFalse);
    Future<void> until(bool Function() ready, String description) async {
      final end = DateTime.now().add(const Duration(seconds: 120));
      while (!ready() && DateTime.now().isBefore(end)) {
        await tester.pump(const Duration(milliseconds: 100));
      }
      expect(ready(), isTrue, reason: description);
    }

    Future<void> tap(Finder finder) async {
      await until(() => finder.evaluate().isNotEmpty, 'control appears');
      await tester.ensureVisible(finder.first);
      await until(
        () => finder.first.hitTestable().evaluate().isNotEmpty,
        'control is tappable',
      );
      await tester.tap(finder.first.hitTestable());
      await tester.pump();
    }

    Future<void> models() async {
      await until(
        () => find.byType(ListView).evaluate().isNotEmpty,
        'root directory loaded',
      );
      await tap(find.byTooltip('More options'));
      final item = find.widgetWithText(PopupMenuItem<String>, 'AI');
      await until(
        () =>
            item.evaluate().isNotEmpty &&
            tester.widget<PopupMenuItem<String>>(item).enabled,
        'AI menu is enabled',
      );
      await tap(find.text('AI'));
      await until(
        () => find.text('Import config').hitTestable().evaluate().isNotEmpty,
        'AI page loaded',
      );
    }

    Future<void> add(String name, String key) async {
      await tap(find.widgetWithText(OutlinedButton, 'Add model'));
      final fields = find.byType(TextField);
      await until(() => fields.evaluate().length == 4, 'model editor');
      for (final (index, value) in [
        name,
        'https://example.test/v1',
        '$name-id',
        key,
      ].indexed) {
        await tester.enterText(fields.at(index), value);
      }
      await tap(find.text('Save model'));
      final saved = find.widgetWithText(ListTile, name);
      await until(
        () => fields.evaluate().isEmpty && saved.evaluate().isNotEmpty,
        'profile list updated after saving $name',
      );
      await tester.ensureVisible(saved);
      await until(
        () => saved.hitTestable().evaluate().isNotEmpty,
        'saved profile visible',
      );
    }

    try {
      app.main();
      await tester.pump();
      await models();
      await add('Alpha', 'synthetic-alpha');
      await add('Beta', 'synthetic-beta');
      await tap(find.text('Beta'));
      await until(
        () =>
            tester
                .widget<TextButton>(
                  find.widgetWithText(TextButton, 'Export config'),
                )
                .onPressed !=
            null,
        'selection saved',
      );
      await tap(find.text('Export config'));
      await tap(find.text('Include API keys'));
      await until(
        () => find.text('Model configuration exported.').evaluate().isNotEmpty,
        'Save dialog completed',
      );
      final raw = jsonDecode(await dest.readAsString()) as Map;
      expect(raw['selected'], 'Beta');
      expect((raw['profiles'] as List).length, 2);
      for (final name in ['Alpha', 'Beta']) {
        await tap(find.byTooltip('Delete $name'));
        await tap(find.widgetWithText(FilledButton, 'Delete'));
        await until(
          () => find.byTooltip('Delete $name').evaluate().isEmpty,
          'profile removed',
        );
      }
      await tap(find.text('Import config'));
      await tap(find.text('Cancel'));
      expect((await store.load()).profiles, isEmpty);
      await tap(find.text('Import config'));
      await until(
        () => find.text('Selected model: Beta').evaluate().isNotEmpty,
        'import preview',
      );
      expect(find.textContaining('synthetic-'), findsNothing);
      await tap(find.text('Import models'));
      await until(
        () => find.text('Model configuration imported.').evaluate().isNotEmpty,
        'configuration saved',
      );
      await tester.pumpWidget(const SizedBox());
      app.main();
      await tester.pump();
      await models();
      expect(find.byTooltip('Edit Alpha'), findsOneWidget);
      expect(find.byTooltip('Edit Beta'), findsOneWidget);
      final restored = await store.load();
      expect(restored.active!.name, 'Beta');
      expect(restored.profiles.map((p) => p.key), [
        'synthetic-alpha',
        'synthetic-beta',
      ]);
    } finally {
      await tester.pumpWidget(const SizedBox());
      if (await dest.exists()) await dest.delete();
    }
  }, skip: !isolated || folder.isEmpty);
}
