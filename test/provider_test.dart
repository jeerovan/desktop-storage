import 'dart:convert';
import 'package:desktop_storage/filesystem.dart';
import 'package:desktop_storage/provider.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

StorageEntry sample(String name, bool eligible) => StorageEntry(
  '/private-fixture/example/$name',
  'file',
  '1',
  name,
  5,
  512,
  eligible,
);

class PreviewProvider extends DirectoryAI {
  final config = const ProviderSettings(
    'https://example.test/v1',
    'sample',
    '',
  );
  String? sent;
  @override
  Future<ProviderSettings?> read() async => config;
  @override
  Future<Advice> request(
    ProviderSettings config,
    String metadata,
    List<StorageEntry> snapshot,
  ) async {
    sent = metadata;
    return (summary: 'done', hints: <String, String>{});
  }
}

void main() {
  testWidgets(
    'cancel sends nothing and approval shares only the previewed listing',
    (tester) async {
      final provider = PreviewProvider();
      await tester.pumpWidget(
        MaterialApp(
          home: Builder(
            builder: (context) => TextButton(
              onPressed: () => provider.ask(
                context,
                '/private-fixture/example',
                [sample('notes', true)],
                config: provider.config,
                current: () => true,
              ),
              child: const Text('Ask'),
            ),
          ),
        ),
      );
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      expect(find.textContaining('/private-fixture/example'), findsOneWidget);
      expect(
        find.textContaining('/private-fixture/example/notes'),
        findsNothing,
      );
      expect(find.textContaining('notes'), findsOneWidget);
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(provider.sent, isNull);
      await tester.tap(find.text('Ask'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      expect(jsonDecode(provider.sent!), {
        'folder': '/private-fixture/example',
        'entries': [
          {'name': 'notes', 'type': 'file', 'logicalBytes': 5},
        ],
      });
    },
  );
}
