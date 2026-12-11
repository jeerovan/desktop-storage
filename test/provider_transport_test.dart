import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'package:desktop_storage/filesystem.dart';
import 'package:desktop_storage/provider.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:material_ui/material_ui.dart' show BuildContext;

StorageEntry sample(String name, bool eligible) =>
    StorageEntry('/private-fixture/$name', 'file', '1', name, 5, 512, eligible);

class PreviewReceipt extends DirectoryAI {
  String? approved;
  @override
  Future<bool> confirm(
    BuildContext context,
    ProviderSettings config,
    String metadata, {
    required String title,
    required String note,
  }) async {
    approved = metadata;
    return true;
  }
}

class UnusedDialogContext extends Fake implements BuildContext {}

void main() {
  test(
    'inactive analysis sends the approved metadata and maps full-path hints only to eligible folders',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final entries = [
        for (final name in ['one', 'two'])
          StorageEntry(
            '/work/$name/archive',
            'folder',
            'dev',
            name,
            501,
            null,
            name == 'two',
          )..modified = DateTime.utc(2020, 1, 1),
      ];
      final receipt = server.first.then((req) async {
        final envelope = jsonDecode(await utf8.decoder.bind(req).join());
        final metadata = envelope['messages'][1]['content'];
        final response = {
          'summary': 'Review the selected archives.',
          'hints': [
            for (final path in [
              entries.first.path,
              entries.last.path,
              'archive',
              '/missing',
            ])
              {
                'name': path,
                'reason': 'Inspect its owner.',
                'uncertainty': 'Its purpose is unknown.',
              },
          ],
        };
        req.response.write(
          jsonEncode({
            'choices': [
              {
                'message': {'content': jsonEncode(response)},
              },
            ],
          }),
        );
        await req.response.close();
        return metadata;
      });
      final ai = PreviewReceipt();
      final result = await ai.askInactive(
        UnusedDialogContext(),
        '/work',
        5,
        DateTime.utc(2026, 1),
        entries,
        false,
        true,
        config: ProviderSettings(
          'http://127.0.0.1:${server.port}/v1',
          'fixture',
          '',
        ),
        current: () => true,
      );
      expect(await receipt, ai.approved);
      final data = jsonDecode(ai.approved!);
      expect(data['partialCoverage'], true);
      expect(data['olderThanCalendarMonths'], 5);
      expect(data['folders'][1]['path'], entries.last.path);
      expect(result!.hints.keys, [entries.last.id]);
    },
  );
  test(
    'Gemma responses use only the final JSON after a closed thought block',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      const thought =
          '<thought>{"summary":"Discard this draft","hints":[]}</thought>';
      final replies = [
        '$thought```json\n{"summary":"One text file.","hints":[]}\n```',
        thought,
        '<thought>{"summary":"Unfinished draft","hints":[]}',
      ].iterator;
      server.listen((req) async {
        await req.drain<void>();
        replies.moveNext();
        req.response.write(
          jsonEncode({
            'choices': [
              {
                'message': {'content': replies.current},
              },
            ],
          }),
        );
        await req.response.close();
      });
      final ai = DirectoryAI();
      final settings = ProviderSettings(
        'http://127.0.0.1:${server.port}/v1',
        'fixture',
        '',
      );
      expect((await ai.request(settings, '{}', [])).summary, 'One text file.');
      await expectLater(ai.request(settings, '{}', []), throwsFormatException);
      await expectLater(ai.request(settings, '{}', []), throwsFormatException);
    },
  );

  test(
    'compatible provider response maps advice only to eligible snapshot entries',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      final entries = [sample('cache', true), sample('system', false)];
      final receipt = server.first.then((req) async {
        final envelope = jsonDecode(await utf8.decoder.bind(req).join());
        req.response.write(
          jsonEncode({
            'choices': [
              {
                'message': {
                  'content': jsonEncode({
                    'summary': 'Temporary files',
                    'hints': [
                      for (final name in ['cache', 'system', 'invented'])
                        {
                          'name': name,
                          'reason': 'Possible cache',
                          'uncertainty': 'Check if in use',
                        },
                    ],
                  }),
                },
              },
            ],
          }),
        );
        await req.response.close();
        return (req.uri.path, envelope['model']);
      });
      final advice = await DirectoryAI().request(
        ProviderSettings('http://127.0.0.1:${server.port}/v1', 'fixture', ''),
        '{}',
        entries,
      );
      expect(await receipt, ('/v1/chat/completions', 'fixture'));
      expect(advice.summary, 'Temporary files');
      expect(advice.hints.keys, [entries.first.id]);
    },
  );
  test(
    'slow response times out and a later request to the same provider recovers',
    () async {
      final server = await HttpServer.bind(InternetAddress.loopbackIPv4, 0);
      addTearDown(() => server.close(force: true));
      var count = 0;
      server.listen((req) async {
        await req.drain<void>();
        count++;
        if (count == 1) return;
        req.response.write(
          count == 2
              ? '{"broken":true}'
              : '{"choices":[{"message":{"content":"{\\"summary\\":\\"Recovered\\",\\"hints\\":[]}"}}]}',
        );
        await req.response.close();
      });
      final ai = DirectoryAI(responseTimeout: const Duration(seconds: 1));
      final settings = ProviderSettings(
        'http://127.0.0.1:${server.port}/v1',
        'recovery-fixture',
        '',
      );
      final elapsed = Stopwatch()..start();
      await expectLater(
        ai.request(settings, '{}', []),
        throwsA(isA<TimeoutException>()),
      );
      expect(elapsed.elapsed, greaterThanOrEqualTo(const Duration(seconds: 1)));
      await expectLater(ai.request(settings, '{}', []), throwsFormatException);
      expect((await ai.request(settings, '{}', [])).summary, 'Recovered');
    },
  );
}
