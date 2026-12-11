import 'package:desktop_storage/filesystem.dart';
import 'dart:convert';
import 'package:desktop_storage/inactive_page.dart';
import 'package:desktop_storage/provider.dart';
import 'package:desktop_storage/main.dart';
import 'package:desktop_storage/browser_widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class ArchiveFs extends StorageFs {
  @override
  String get root => p.absolute('volume');
  String at(String name) => p.join(root, name);
  final protected = <String>{};
  final extra = <StorageEntry>[];
  StorageEntry folder(String name, int bytes, int months) => StorageEntry(
    at(name),
    'folder',
    'dev',
    name,
    bytes,
    null,
    !protected.contains(name),
  )..modified = inactivityCutoff(DateTime.now(), months);
  var moved = <String>[];
  final scanScopes = <String>[];
  int get scans => scanScopes.length;
  final newlyModified = <String>{};
  final failOnce = <String>{};
  @override
  Future<List<StorageEntry>> list(String path) async => [];
  @override
  Future<int> freeSpace(String path) async => 0;
  @override
  InactiveScan startInactiveScan() => ArchiveScan(this);
  @override
  Future<List<StorageEntry>> listDated(StorageEntry folder) async => [
    ...extra.where((e) => p.dirname(e.path) == folder.path),
    StorageEntry(
      p.join(folder.path, 'receipt.txt'),
      'file',
      'dev',
      'receipt',
      4,
      4,
      true,
    ),
  ];
  @override
  Future<void> trash(StorageEntry e) async {
    if (failOnce.remove(e.name)) throw StateError('Temporary failure');
    moved.add(e.path);
  }
}

class ArchiveScan extends InactiveScan {
  ArchiveScan(this.fs);
  final ArchiveFs fs;
  @override
  Future<InactiveInventory> read(
    StorageFs source,
    String scope,
    DateTime before,
  ) async {
    fs.scanScopes.add(scope);
    final rows =
        [
          fs.folder('big', 500, fs.newlyModified.contains('big') ? 0 : 4),
          fs.folder('oldest', 100, 15),
          fs.folder('newer', 600, 2),
          ...fs.extra,
        ].where(
          (e) =>
              !fs.moved.contains(e.path) &&
              e.modified!.isBefore(before) &&
              (e.path == scope || p.isWithin(scope, e.path)),
        );
    return (folders: {for (final e in rows) e.path: e}, partial: false);
  }
}

class PreviewAI extends DirectoryAI {
  @override
  Future<ProviderSettings?> read() async =>
      const ProviderSettings('https://example.test/v1', 'test', '');
}

void main() {
  testWidgets(
    'Trash keeps the remaining Inactive rows expanded without rescanning the scope',
    (tester) async {
      final fs = ArchiveFs();
      await tester.pumpWidget(StorageApp(fs: fs));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Inactive'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Modified date'));
      await tester.tap(find.text('big'));
      await tester.pumpAndSettle();
      expect(find.text('receipt.txt'), findsOneWidget);
      await tester.tap(
        find.byWidgetPredicate((w) => w is SelectionRing && w.name == 'oldest'),
      );
      await tester.pump();
      await tester.tap(find.text('Move to Trash'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pumpAndSettle();
      expect(fs.scanScopes, [fs.root, fs.at('oldest')]);
      expect(find.text('oldest'), findsNothing);
      expect(find.text('receipt.txt'), findsOneWidget);
      expect(find.text('Modified date ↑'), findsOneWidget);
      await tester.tap(find.text('1'));
      await tester.pumpAndSettle();
      expect(find.text('newer'), findsOneWidget);
      expect(find.text('oldest'), findsNothing);
      await tester.tap(find.byTooltip('Refresh inactive folders'));
      await tester.pumpAndSettle();
      expect(fs.scanScopes.last, fs.root);
      expect(fs.scans, 3);
    },
  );
  testWidgets(
    'Moving an expanded child updates its visible parent at the current scroll offset',
    (tester) async {
      final fs = ArchiveFs();
      fs.extra.addAll([
        fs.folder(p.join('big', 'child'), 100, 4),
        for (var i = 0; i < 60; i++) fs.folder('other-$i', 600 + i, 6),
      ]);
      await tester.pumpWidget(StorageApp(fs: fs));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Inactive'));
      await tester.pumpAndSettle();
      final scroll = find.descendant(
        of: find.byType(ListView),
        matching: find.byType(Scrollable),
      );
      await tester.scrollUntilVisible(
        find.text('big'),
        240,
        scrollable: scroll,
      );
      await tester.tap(find.text('big'));
      await tester.pumpAndSettle();
      await tester.scrollUntilVisible(
        find.text('child'),
        100,
        scrollable: scroll,
      );
      await tester.tap(
        find.byWidgetPredicate((w) => w is SelectionRing && w.name == 'child'),
      );
      await tester.pumpAndSettle();
      final position = tester.state<ScrollableState>(scroll).position;
      final offset = position.pixels;
      expect(offset, greaterThan(0));
      await tester.tap(find.text('Move to Trash'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pumpAndSettle();
      expect(find.text('child'), findsNothing);
      expect(
        tester.state<ScrollableState>(scroll).position.pixels,
        offset.clamp(
          0.0,
          tester.state<ScrollableState>(scroll).position.maxScrollExtent,
        ),
        reason: 'Retain scroll offset after the confirmation and status update',
      );
      expect(find.text('400 B'), findsOneWidget);
      expect(find.text('receipt.txt'), findsOneWidget);
      expect(fs.scanScopes, [fs.root, fs.at(p.join('big', 'child'))]);
    },
  );
  testWidgets('Clear selection resets every ring in Inactive', (tester) async {
    final fs = ArchiveFs()..protected.add('big');
    await tester.pumpWidget(StorageApp(fs: fs));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inactive'));
    await tester.pumpAndSettle();
    for (final name in ['big', 'oldest']) {
      await tester.tap(
        find.byWidgetPredicate((w) => w is SelectionRing && w.name == name),
      );
      await tester.pump();
    }
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear selection'));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Clear selection'), findsNothing);
    expect(find.text('2 selected'), findsNothing);
    expect(find.textContaining('to Trash'), findsNothing);
    expect(
      tester
          .widgetList<SelectionRing>(find.byType(SelectionRing))
          .any((ring) => ring.selected),
      isFalse,
    );
    expect(fs.moved, isEmpty);
  });
  test('calendar thresholds clamp to the last day of shorter months', () {
    expect(
      inactivityCutoff(DateTime(2024, 3, 31, 15), 1),
      DateTime(2024, 2, 29, 15),
    );
    expect(inactivityCutoff(DateTime(2025, 1, 31), 3), DateTime(2024, 10, 31));
  });
  testWidgets('Trash rechecks activity and retains failed folders for retry', (
    tester,
  ) async {
    final fs = ArchiveFs();
    await tester.pumpWidget(StorageApp(fs: fs));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Inactive'));
    await tester.pumpAndSettle();
    for (final name in ['big', 'oldest']) {
      await tester.tap(
        find.byWidgetPredicate((w) => w is SelectionRing && w.name == name),
      );
      await tester.pump();
    }
    expect(find.text('2 selected'), findsOneWidget);
    fs.newlyModified.add('big');
    fs.failOnce.add('oldest');
    Future<void> confirmMove() async {
      await tester.tap(find.text('Move to Trash'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pumpAndSettle();
    }

    await confirmMove();
    expect(fs.moved, isEmpty);
    expect(find.text('1 selected'), findsOneWidget);
    expect(find.text('big'), findsNothing);
    await confirmMove();
    expect(fs.moved, [fs.at('oldest')]);
  });
  testWidgets(
    'Ask AI previews just the selected folder with scope, date and size',
    (tester) async {
      final fs = ArchiveFs()..protected.add('big');
      final ai = PreviewAI();
      await tester.pumpWidget(
        MaterialApp(
          home: Scaffold(
            body: InactivePage(
              fs: fs,
              scope: fs.root,
              active: true,
              ai: ai,
              revision: 0,
              configure: () async => false,
              invalidate: (_) {},
              onBusy: (_) {},
            ),
          ),
        ),
      );
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SelectionRing).first);
      expect(find.byTooltip('Cannot move to Trash'), findsOneWidget);
      expect(find.text('Move to Trash'), findsNothing);
      await tester.tap(find.text('Ask AI'));
      await tester.pumpAndSettle();
      final text = tester
          .widget<SelectableText>(
            find.descendant(
              of: find.byType(AlertDialog),
              matching: find.byType(SelectableText),
            ),
          )
          .data!;
      final data = jsonDecode(text.substring(text.indexOf('{')));
      expect(data['subset'], 'selected folders');
      expect(data['olderThanCalendarMonths'], 3);
      expect(data['scope'], fs.root);
      final folder = (data['folders'] as List).single;
      expect(folder['path'], fs.at('big'));
      expect(folder['logicalBytes'], 500);
      expect(folder['eligibleForTrash'], false);
      expect(
        DateTime.parse(
          folder['latestContentModification'],
        ).isBefore(DateTime.parse(data['modifiedBefore'])),
        isTrue,
      );
      await tester.tap(find.text('Cancel'));
      await tester.pumpAndSettle();
      expect(ai.client, isNull);
      await tester.tap(
        find.byWidgetPredicate((w) => w is SelectionRing && w.name == 'oldest'),
      );
      await tester.pump();
      await tester.tap(find.text('Move 1 to Trash'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pumpAndSettle();
      expect(fs.moved, [fs.at('oldest')]);
      expect(find.text('1 selected'), findsOneWidget);
      expect(find.text('Move to Trash'), findsNothing);
    },
  );
  testWidgets(
    'Inactive filters recursive dates, sorts, expands and moves selected folders to Trash',
    (tester) async {
      final fs = ArchiveFs();
      await tester.pumpWidget(StorageApp(fs: fs));
      await tester.pumpAndSettle();
      expect(fs.scans, 0);
      await tester.tap(find.text('Inactive'));
      await tester.pumpAndSettle();
      expect(find.text('newer'), findsNothing);
      expect(
        tester.getTopLeft(find.text('big')).dy,
        lessThan(tester.getTopLeft(find.text('oldest')).dy),
      );
      await tester.tap(find.text('Modified date'));
      await tester.pumpAndSettle();
      expect(
        tester.getTopLeft(find.text('oldest')).dy,
        lessThan(tester.getTopLeft(find.text('big')).dy),
      );
      await tester.tap(find.text('12'));
      await tester.pumpAndSettle();
      expect(find.text('big'), findsNothing);
      expect(fs.scans, 1);
      await tester.tap(find.text('oldest'));
      await tester.pumpAndSettle();
      expect(find.text('receipt.txt'), findsOneWidget);
      await tester.tap(find.byType(SelectionRing));
      await tester.pump();
      await tester.tap(find.text('Move to Trash'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(FilledButton, 'Confirm'));
      await tester.pumpAndSettle();
      expect(fs.moved, [fs.at('oldest')]);
      expect(find.text('oldest'), findsNothing);
      await tester.tap(find.text('All'));
      await tester.pumpAndSettle();
      expect(find.byTooltip('Home'), findsOneWidget);
    },
  );
}
