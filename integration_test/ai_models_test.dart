import 'dart:convert';
import 'dart:io';
import 'package:desktop_storage/filesystem.dart';
import 'package:desktop_storage/browser_widgets.dart';
import 'package:desktop_storage/main.dart' as app;
import 'package:desktop_storage/provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:integration_test/integration_test.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

void main() {
  IntegrationTestWidgetsFlutterBinding.ensureInitialized();
  // Run in a build whose native helper uses a disposable keyring service.
  const isolated = bool.fromEnvironment('TEST_ISOLATED_MODEL_STORE');
  testWidgets(
    'model selection survives relaunch and storage analysis uses its approved snapshot',
    (tester) async {
      expect(
        await DirectoryAI().read(),
        isNull,
        reason: 'This journey requires an empty, isolated credential store.',
      );
      final fixture = await Directory(
        StorageFs().home,
      ).createTemp('storage-models-');
      final file = File(p.join(fixture.path, 'fixture-review.txt'));
      await file.writeAsString('test data');
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      final requests = <String>[];
      String? sentOverview, sentDirectory, chosenName;
      server.listen((req) async {
        final envelope = jsonDecode(await utf8.decoder.bind(req).join());
        requests.add(envelope['model'] as String);
        final data = jsonDecode(envelope['messages'][1]['content']);
        final hints = <Map<String, String>>[];
        if (data.containsKey('areas')) {
          sentOverview = envelope['messages'][1]['content'] as String;
          final row = (data['reviewExamples'] as List).firstOrNull;
          if (row != null) {
            chosenName = row['name'];
            hints.add({
              'name': row['id'],
              'reason': 'Review this item.',
              'uncertainty': 'Check whether it is still needed.',
            });
          }
          hints.add({
            'name': 'unknown-item',
            'reason': 'Unknown',
            'uncertainty': 'Unknown',
          });
        } else {
          sentDirectory = envelope['messages'][1]['content'] as String;
        }
        req.response.write(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({
                    'summary': 'Measured storage overview.',
                    'hints': hints,
                  }),
                },
              },
            ],
          }),
        );
        await req.response.close();
      });
      Future<void> until(bool Function() condition) async {
        final end = DateTime.now().add(const Duration(seconds: 30));
        while (!condition() && DateTime.now().isBefore(end)) {
          await tester.pump(const Duration(milliseconds: 60));
        }
        expect(condition(), isTrue);
      }

      Future<void> tap(Finder f) async {
        await until(() => f.evaluate().isNotEmpty);
        await tester.ensureVisible(f.first);
        await tester.tap(f.first);
        await tester.pumpAndSettle();
      }

      Future<void> models() async {
        await tap(find.byTooltip('More options'));
        await tap(find.text('AI'));
        await until(() => find.text('Add model').evaluate().isNotEmpty);
      }

      Future<void> add(String name, String model) async {
        await tap(find.text('Add model'));
        final fields = find.byType(TextField);
        await until(() => fields.evaluate().length == 4);
        for (final (i, value) in [
          name,
          'http://127.0.0.1:${server.port}/v1',
          model,
          '',
        ].indexed) {
          await tester.enterText(fields.at(i), value);
        }
        await tap(find.text('Save model'));
        await until(() => find.byType(TextField).evaluate().isEmpty);
      }

      try {
        app.main();
        await until(() => find.byType(ListView).evaluate().isNotEmpty);
        await models();
        await add('First model', 'model-a');
        await add('Review model', 'model-b');
        await tap(find.text('Review model'));
        await until(
          () => tester
              .widgetList<SelectionRing>(find.byType(SelectionRing))
              .any((r) => r.name == 'Review model' && r.selected),
        );
        await tester.pumpWidget(const SizedBox());
        await tester.pumpAndSettle();
        app.main();
        await until(() => find.byType(ListView).evaluate().isNotEmpty);
        for (final part in p.split(fixture.path).skip(1)) {
          final list = find.byType(ListView);
          await until(() => list.evaluate().isNotEmpty);
          final target = find.descendant(of: list, matching: find.text(part));
          await tester.scrollUntilVisible(
            target,
            250,
            scrollable: find
                .descendant(of: list, matching: find.byType(Scrollable))
                .first,
            maxScrolls: 400,
          );
          await tester.tap(target);
          await tester.pump();
        }
        await until(
          () => find.text('fixture-review.txt').evaluate().isNotEmpty,
        );
        await models();
        expect(
          tester
              .widgetList<SelectionRing>(find.byType(SelectionRing))
              .singleWhere((r) => r.selected)
              .name,
          'Review model',
        );
        await tap(find.text('Analyze storage'));
        expect(find.textContaining('reviewExamples'), findsOneWidget);
        expect(find.textContaining(fixture.path), findsNothing);
        await tap(find.text('Cancel'));
        expect(requests, isEmpty);
        await tap(find.text('Analyze storage'));
        final text = tester
            .widget<SelectableText>(
              find.descendant(
                of: find.byType(AlertDialog),
                matching: find.byType(SelectableText),
              ),
            )
            .data!;
        final approved = text.substring(text.indexOf('\n\n{') + 2);
        await tap(find.text('Send'));
        await until(
          () => find.text('Measured storage overview.').evaluate().isNotEmpty,
        );
        expect(
          sentOverview == approved,
          isTrue,
          reason: 'Provider received the exact approved snapshot',
        );
        expect(chosenName, isNotNull);
        expect(
          find.byWidgetPredicate(
            (w) =>
                w is SelectableText &&
                p.isAbsolute(w.data ?? '') &&
                p.basename(w.data!) == chosenName,
          ),
          findsOneWidget,
        );
        expect(find.text('unknown-item'), findsNothing);
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tap(find.text('Ask AI'));
        final directoryPreview = tester
            .widget<SelectableText>(
              find.descendant(
                of: find.byType(AlertDialog),
                matching: find.byType(SelectableText),
              ),
            )
            .data!;
        final approvedDirectory = directoryPreview.substring(
          directoryPreview.indexOf('\n\n{') + 2,
        );
        final directory = jsonDecode(approvedDirectory) as Map;
        expect(directory['folder'], fixture.path);
        expect(
          (directory['entries'] as List).single['name'],
          'fixture-review.txt',
        );
        await tap(find.text('Send'));
        await until(
          () => find
              .byKey(const ValueKey('directory-explanation'))
              .evaluate()
              .isNotEmpty,
        );
        expect(sentDirectory, approvedDirectory);
        expect(requests, ['model-b', 'model-b']);
        await models();
        await tap(find.byTooltip('Delete Review model'));
        await tap(find.text('Delete'));
        await until(() => find.text('Review model').evaluate().isEmpty);
        expect((await DirectoryAI().read())?.model, 'model-a');
        await tap(find.byTooltip('Delete First model'));
        await tap(find.text('Delete'));
        await until(() => find.text('First model').evaluate().isEmpty);
        expect(await DirectoryAI().read(), isNull);
        await tester.pageBack();
        await tester.pumpAndSettle();
        await tap(find.text('Ask AI'));
        await add('New model', 'model-c');
        await tap(find.text('Continue with selected model'));
        await until(
          () => find.text('Share directory metadata?').evaluate().isNotEmpty,
        );
        await tap(find.text('Cancel'));
        expect(requests, ['model-b', 'model-b']);
      } finally {
        await tester.pumpWidget(const SizedBox());
        await server.close(force: true);
        await fixture.delete(recursive: true);
      }
    },
    skip: !isolated,
  );
}
