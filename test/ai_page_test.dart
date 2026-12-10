import 'dart:convert';
import 'package:desktop_storage/ai_page.dart';
import 'package:desktop_storage/browser_widgets.dart';
import 'package:desktop_storage/provider.dart';
import 'package:desktop_storage/model_config.dart';
import 'package:desktop_storage/storage_overview.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

class MemoryStore extends ProfileStore {
  String raw =
      '{"base":"https://legacy.test/v1","model":"Legacy","key":"hidden-fixture"}';
  @override
  Future<ModelProfiles> load() async => ModelProfiles.decode(raw);
  @override
  Future<void> save(ModelProfiles value) async {
    raw = value.encode();
  }
}

class RecordingAI extends DirectoryAI {
  RecordingAI(ProfileStore store) : super(store: store);
  final sent = <(String, String)>[];
  @override
  Future<Advice> analyze(
    ProviderSettings config,
    StorageOverview overview,
  ) async {
    sent.add((config.name, overview.metadata));
    return (
      summary: 'Backups occupy most measured space.',
      hints: {'/workspace/backup': 'Review older copies.'},
    );
  }
}

class TestConfigFiles extends ModelConfigFiles {
  String contents = '';
  @override
  Future<String?> chooseExport() async => 'fixture.json';
  @override
  Future<String?> chooseImport() async => 'fixture.json';
  @override
  Future<String> read(String path) async => contents;
  @override
  Future<void> write(String path, String json) async => contents = json;
}

void main() {
  testWidgets(
    'keyless export and invalid or cancelled import preserve saved models',
    (tester) async {
      final store = MemoryStore();
      final original = store.raw;
      final files = TestConfigFiles();
      await tester.pumpWidget(
        MaterialApp(
          home: AIPage(
            ai: RecordingAI(store),
            configFiles: files,
            snapshot: () => StorageOverview('{}', {}, false),
            onProfileChanged: () {},
          ),
        ),
      );
      await tester.pumpAndSettle();
      Future<void> tap(String label) async {
        await tester.tap(find.text(label));
        await tester.pumpAndSettle();
      }

      await tap('Export config');
      await tap('Export without keys');
      expect(files.contents, isNot(contains('hidden-fixture')));
      final valid = files.contents;
      files.contents = '{"private-input":';
      await tap('Import config');
      expect(find.text('This file is not valid JSON.'), findsOneWidget);
      expect(find.textContaining('private-input'), findsNothing);
      expect(store.raw, original);
      files.contents = valid;
      await tap('Import config');
      expect(
        find.text('0 new · 1 matching profiles to update'),
        findsOneWidget,
      );
      await tap('Cancel');
      expect(store.raw, original);
      await tap('Import config');
      await tap('Import models');
      expect((await store.load()).active!.key, 'hidden-fixture');
    },
  );
  testWidgets('manage profiles, preview, send with selected model and delete', (
    tester,
  ) async {
    final store = MemoryStore();
    final ai = RecordingAI(store);
    final overview = StorageOverview(jsonEncode({'logicalBytes': 20}), {
      'item-1': '/workspace/backup',
    }, true);
    await tester.pumpWidget(
      MaterialApp(
        home: AIPage(ai: ai, snapshot: () => overview, onProfileChanged: () {}),
      ),
    );
    await tester.pumpAndSettle();
    Future<void> tap(Finder finder) async {
      await tester.ensureVisible(finder);
      await tester.tap(finder);
      await tester.pumpAndSettle();
    }

    expect(
      tester.widget<SelectionRing>(find.byType(SelectionRing)).selected,
      isTrue,
    );
    await tap(find.text('Add model'));
    await tester.enterText(find.byType(TextField).at(0), 'Work');
    await tester.enterText(
      find.byType(TextField).at(1),
      'https://work.test/v1',
    );
    await tester.enterText(find.byType(TextField).at(2), 'model-id');
    await tap(find.text('Save model'));
    await tap(find.text('Work'));
    expect((await store.load()).selected, 'Work');
    await tap(find.text('Analyze storage'));
    expect(
      find.textContaining('https://work.test/v1/chat/completions'),
      findsOneWidget,
    );
    expect(find.textContaining('/workspace/backup'), findsNothing);
    await tap(find.text('Cancel'));
    expect(ai.sent, isEmpty);
    await tap(find.text('Analyze storage'));
    await tap(find.text('Send'));
    expect(ai.sent, [('Work', overview.metadata)]);
    expect(find.text('Backups occupy most measured space.'), findsOneWidget);
    expect(find.text('/workspace/backup'), findsOneWidget);
    await tap(find.byTooltip('Delete Work'));
    await tap(find.text('Cancel'));
    expect((await store.load()).selected, 'Work');
    await tap(find.byTooltip('Delete Work'));
    await tap(find.text('Delete'));
    expect((await store.load()).selected, 'Legacy');
    expect(find.text('/workspace/backup'), findsNothing);
    await tap(find.byTooltip('Delete Legacy'));
    await tap(find.text('Delete'));
    expect((await store.load()).active, isNull);
    expect(
      tester
          .widget<FilledButton>(
            find.widgetWithText(FilledButton, 'Analyze storage'),
          )
          .onPressed,
      isNull,
    );
  });
}
