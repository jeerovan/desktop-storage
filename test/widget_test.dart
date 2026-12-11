import 'fixture_path.dart';
import 'provider_test.dart' show PreviewProvider;
import 'dart:convert';
import 'dart:async';
import 'package:desktop_storage/filesystem.dart';
import 'package:desktop_storage/main.dart';
import 'package:desktop_storage/browser_widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';

class FixtureScan extends ScanSession {
  @override
  Future<void> measure(StorageFs fs, StorageEntry entry) async {
    entry.bytes = 20;
  }
}

class Fixture extends StorageFs {
  @override
  String get root => fixturePath('/');
  @override
  ScanSession startScan() => FixtureScan();
  @override
  Future<List<String>> volumes() async => [
    fixturePath('/'),
    fixturePath('/media/test'),
  ];
  @override
  Future<int> freeSpace(String path) async => 1024;
  @override
  Future<List<StorageEntry>> list(String path) async => path == fixturePath('/')
      ? [
          StorageEntry(
            fixturePath('/samples'),
            'folder',
            '1',
            '2',
            null,
            null,
            true,
          ),
        ]
      : [
          StorageEntry(
            fixturePath('/samples/notes'),
            'file',
            '1',
            '3',
            20,
            512,
            true,
          ),
        ];
}

class ReviewTree extends MixedTrash {
  @override
  Future<List<StorageEntry>> list(String path) async => [
    StorageEntry(fixturePath('/protected'), 'folder', '1', 'p', 10, 512, false),
    ...await super.list(path),
  ];
  final moved = <String>[];
  @override
  Future<void> trash(StorageEntry entry) async {
    moved.add(entry.name);
    await super.trash(entry);
  }
}

class MixedTrash extends Fixture {
  final remaining = {'a', 'b'};
  bool allowB = false;

  @override
  Future<List<StorageEntry>> list(String path) async => [
    for (final name in remaining)
      StorageEntry(fixturePath('/$name'), 'file', '1', name, 10, 512, true),
  ];

  @override
  Future<void> trash(StorageEntry entry) async {
    if (entry.name == 'b' && !allowB) throw StateError('Volume has no trash');
    remaining.remove(entry.name);
  }
}

class DeferredScan extends ScanSession {
  final result = Completer<void>();
  @override
  Future<void> measure(StorageFs fs, StorageEntry entry) async {
    await result.future;
    entry.bytes = 200;
  }
}

class DeferredTree extends Fixture {
  final scan = DeferredScan();
  @override
  ScanSession startScan() => scan;
  @override
  Future<List<StorageEntry>> list(String path) async => path == fixturePath('/')
      ? [
          StorageEntry(fixturePath('/first'), 'file', '1', '1', 10, 512, true),
          StorageEntry(
            fixturePath('/later'),
            'folder',
            '1',
            '2',
            null,
            null,
            true,
          ),
        ]
      : [
          StorageEntry(
            fixturePath('/later/child'),
            'file',
            '1',
            '3',
            200,
            512,
            true,
          ),
        ];
}

class QueuedTree extends Fixture {
  final sizes = {'alpha': Completer<int>(), 'beta': Completer<int>()};
  @override
  ScanSession startScan() => QueuedScan(sizes);
  @override
  Future<List<StorageEntry>> list(String path) async => [
    for (final name in sizes.keys)
      StorageEntry(
        fixturePath('/$name'),
        'folder',
        '1',
        name,
        null,
        null,
        true,
      ),
    StorageEntry(fixturePath('/locked'), 'folder', '1', '4', null, null, false)
      ..requiresAccess = true,
    StorageEntry(fixturePath('/note'), 'file', '1', '5', 3, 512, true),
  ];
}

class QueuedScan extends ScanSession {
  QueuedScan(this.sizes);
  final Map<String, Completer<int>> sizes;
  @override
  Future<void> measure(StorageFs fs, StorageEntry entry) async {
    entry.bytes = await sizes[entry.name]!.future;
  }
}

class PartialTree extends Fixture {
  @override
  ScanSession startScan() => PartialScan();
  @override
  Future<List<StorageEntry>> list(String path) async => [
    StorageEntry(fixturePath('/private'), 'folder', '1', '2', null, null, true),
    StorageEntry(fixturePath('/note'), 'file', '1', '3', 5, 512, true),
  ];
}

class PartialScan extends ScanSession {
  @override
  Future<void> measure(StorageFs fs, StorageEntry entry) async {
    entry.bytes = 10;
    entry.issue = 'Permission denied';
    entry.containsLockedItems = true;
  }
}

class AccessTree extends Fixture {
  final opened = <String>[];
  bool allowRead = false;
  @override
  Future<List<StorageEntry>> list(String path) async {
    opened.add(path);
    if (path == fixturePath('/')) {
      return [
        StorageEntry(
          fixturePath('/vault'),
          'folder',
          '1',
          '4',
          null,
          null,
          false,
        )..requiresAccess = true,
      ];
    }
    if (!grants.contains(path) || !allowRead) throw const FolderAccessDenied();
    return [
      StorageEntry(
        fixturePath('/vault/record'),
        'file',
        '1',
        '5',
        7,
        512,
        true,
      ),
    ];
  }
}

class CountingTree extends Fixture {
  final visits = <String, int>{};
  bool removed = false;
  StorageEntry dir(String path) =>
      StorageEntry(path, 'folder', '1', path, null, null, true);
  @override
  ScanSession startScan() => CountingScan(this);
  @override
  Future<List<StorageEntry>> list(String path) async => switch (path) {
    final value when value == fixturePath('/') => [
      dir(fixturePath('/a')),
      dir(fixturePath('/ab')),
    ],
    final value when value == fixturePath('/a') => [dir(fixturePath('/a/b'))],
    final value when value == fixturePath('/a/b') && !removed => [
      StorageEntry(fixturePath('/a/b/n'), 'file', '1', '7', 13, 512, true),
    ],
    _ => [],
  };
  @override
  Future<void> trash(StorageEntry entry) async {
    removed = true;
  }
}

class CountingScan extends ScanSession {
  CountingScan(this.tree);
  final CountingTree tree;
  @override
  Future<void> measure(StorageFs fs, StorageEntry entry) async {
    tree.visits.update(entry.path, (n) => n + 1, ifAbsent: () => 1);
    entry.bytes = entry.path == fixturePath('/ab')
        ? 20
        : tree.removed
        ? 0
        : 13;
    entry.allocated = tree.removed && entry.path != fixturePath('/ab')
        ? 0
        : 512;
  }
}

void main() {
  testWidgets('Clear selection resets every ring in All', (tester) async {
    final fs = ReviewTree();
    await tester.pumpWidget(StorageApp(fs: fs));
    await tester.pumpAndSettle();
    for (final name in ['protected', 'a']) {
      await tester.tap(
        find.byWidgetPredicate((w) => w is SelectionRing && w.name == name),
      );
      await tester.pump();
    }
    expect(find.text('2 selected'), findsOneWidget);
    await tester.tap(find.byTooltip('Clear selection'));
    await tester.pumpAndSettle();
    expect(find.text('2 selected'), findsNothing);
    expect(find.byTooltip('Clear selection'), findsNothing);
    expect(find.textContaining('to Trash'), findsNothing);
    expect(
      tester
          .widgetList<SelectionRing>(find.byType(SelectionRing))
          .any((ring) => ring.selected),
      isFalse,
    );
    expect(fs.moved, isEmpty);
  });
  testWidgets(
    'All previews a protected selection and moves only eligible items',
    (tester) async {
      final fs = ReviewTree(), ai = PreviewProvider();
      await tester.pumpWidget(
        MaterialApp(
          home: Browser(fs: fs, ai: ai),
        ),
      );
      await tester.pumpAndSettle();
      Finder ring(String name) =>
          find.byWidgetPredicate((w) => w is SelectionRing && w.name == name);
      await tester.tap(ring('protected'));
      await tester.pump();
      expect(find.byTooltip('Cannot move to Trash'), findsOneWidget);
      expect(find.byTooltip('Folder access required'), findsNothing);
      expect(find.text('Move to Trash'), findsNothing);
      await tester.tap(find.text('Ask AI'));
      await tester.pumpAndSettle();
      await tester.tap(find.text('Send'));
      await tester.pumpAndSettle();
      final payload = jsonDecode(ai.sent!);
      expect(payload['subset'], 'selected entries');
      final entry = (payload['entries'] as List).single;
      expect(entry['path'], fixturePath('/protected'));
      expect(entry['eligibleForTrash'], false);
      await tester.tap(ring('a'));
      await tester.pump();
      await tester.tap(find.text('Move 1 to Trash'));
      await tester.pumpAndSettle();
      expect(fs.moved, ['a']);
      expect(tester.widget<SelectionRing>(ring('protected')).selected, isTrue);
      expect(find.text('Move to Trash'), findsNothing);
    },
  );
  test('storage values use decimal units at disk capacity boundaries', () {
    expect(formatSize(999), '999 B');
    expect(formatSize(1_000), '1.0 kB');
    expect(formatSize(1_000_000), '1.0 MB');
    expect(formatSize(1_000_000_000), '1.0 GB');
    expect(formatSize(245_107_000_000), '245.1 GB');
    expect(formatSize(1_000_000_000_000), '1.0 TB');
  });

  testWidgets(
    'queued folders animate together and stop as each result arrives',
    (tester) async {
      final tree = QueuedTree();
      await tester.pumpWidget(StorageApp(fs: tree));
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 500));
      Finder pending(String name) => find.descendant(
        of: find
            .ancestor(of: find.text(name), matching: find.byType(InkWell))
            .first,
        matching: find.byType(PendingSizeDots),
      );
      for (final name in ['alpha', 'beta']) {
        expect(pending(name), findsOneWidget);
        expect(
          tester.getTopRight(pending(name)).dx,
          tester.getTopRight(find.text('3 B')).dx,
        );
      }
      expect(pending('locked'), findsNothing);
      expect(pending('note'), findsNothing);
      tree.sizes['alpha']!.complete(42);
      await tester.pump();
      expect(pending('alpha'), findsNothing);
      expect(find.text('42 B'), findsOneWidget);
      expect(pending('beta'), findsOneWidget);
      tree.sizes['beta']!.completeError(Exception('Folder unavailable'));
      await tester.pumpAndSettle();
      expect(find.byType(PendingSizeDots), findsNothing);
      expect(find.byTooltip('Folder access required'), findsOneWidget);
    },
  );

  testWidgets(
    'revisits reuse measurements and nested trash updates each ancestor',
    (tester) async {
      final tree = CountingTree();
      await tester.pumpWidget(StorageApp(fs: tree));
      await tester.pumpAndSettle();
      expect(find.text('Measured Size: 33 B'), findsOneWidget);
      Future<void> enter(String name) async {
        await tester.tap(
          find.descendant(of: find.byType(ListView), matching: find.text(name)),
        );
        await tester.pumpAndSettle();
      }

      await enter('a');
      await tester.tap(find.byTooltip('Home'));
      await tester.pumpAndSettle();
      await enter('a');
      await enter('b');
      await tester.tap(find.byType(SelectionRing));
      await tester.pump();
      await tester.tap(find.text('Move to Trash'));
      await tester.pumpAndSettle();
      await tester.tap(find.widgetWithText(TextButton, 'a'));
      await tester.pumpAndSettle();
      expect(find.text('Measured Size: 0 B'), findsOneWidget);
      await tester.tap(find.byTooltip('Home'));
      await tester.pumpAndSettle();
      expect(find.text('Measured Size: 20 B'), findsOneWidget);
      expect(tree.visits, {
        fixturePath('/a'): 1,
        fixturePath('/ab'): 1,
        fixturePath('/a/b'): 1,
      });
    },
  );

  testWidgets('locked folders ask on open and support cancellation and retry', (
    tester,
  ) async {
    final fs = AccessTree();
    await tester.pumpWidget(StorageApp(fs: fs));
    await tester.pumpAndSettle();
    expect(find.byTooltip('Folder access required'), findsOneWidget);
    expect(find.text('/'), findsNothing);
    expect(find.byTooltip('Cannot move to Trash'), findsOneWidget);
    await tester.tap(find.byType(SelectionRing));
    await tester.pump();
    expect(find.text('1 selected'), findsOneWidget);
    expect(find.text('Move to Trash'), findsNothing);
    expect(fs.opened, [fixturePath('/')]);
    await tester.tap(find.text('vault'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Cancel'));
    await tester.pumpAndSettle();
    expect(fs.opened, [fixturePath('/')]);
    await tester.tap(find.text('vault'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Request access'));
    await tester.pumpAndSettle();
    expect(find.text('Retry access'), findsOneWidget);
    fs.allowRead = true;
    await tester.tap(find.text('Retry access'));
    await tester.pumpAndSettle();
    await tester.tap(find.text('Request access'));
    await tester.pumpAndSettle();
    expect(find.text('record'), findsOneWidget);
  });
  testWidgets(
    'incomplete size is muted and long press explains it without opening the folder',
    (tester) async {
      await tester.pumpWidget(StorageApp(fs: PartialTree()));
      await tester.pumpAndSettle();
      final name = find.text('private');
      final color = tester.widget<Text>(name).style!.color!;
      expect(color.r, color.g);
      expect(color.g, color.b);
      expect(find.textContaining('Partial'), findsNothing);
      expect(
        find.byTooltip('Contains items that require access'),
        findsOneWidget,
      );
      expect(find.text('10 B'), findsOneWidget);
      expect(find.text('Measured Size: At least 15 B'), findsOneWidget);
      await tester.longPress(name);
      await tester.pumpAndSettle();
      expect(find.textContaining('Permission denied'), findsOneWidget);
      await tester.tap(find.text('Close'));
      await tester.pumpAndSettle();
      expect(find.text('2 items'), findsOneWidget);
      expect(find.text('Move to Trash'), findsNothing);
    },
  );
  testWidgets('guide opens from More and returns to the current directory', (
    tester,
  ) async {
    await tester.pumpWidget(StorageApp(fs: Fixture()));
    await tester.pumpAndSettle();
    await tester.tap(find.text('samples'));
    await tester.pumpAndSettle();
    await tester.tap(find.byTooltip('More options'));
    await tester.pumpAndSettle();
    expect(find.text('AI'), findsOneWidget);
    expect(find.text('Recent'), findsOneWidget);
    expect(find.text('About'), findsNothing);
    await tester.tap(find.text('Guide'));
    await tester.pumpAndSettle();
    expect(find.text('Reading sizes'), findsOneWidget);
    await tester.pageBack();
    await tester.pumpAndSettle();
    expect(find.text('notes'), findsOneWidget);
  });

  testWidgets('size updates reorder rows and preserve the selected file', (
    tester,
  ) async {
    final fs = DeferredTree();
    await tester.pumpWidget(StorageApp(fs: fs));
    await tester.pump();
    final label = find.byType(PendingSizeDots);
    final name = find.text('later');
    final originalPosition = tester.getTopLeft(name);
    final fades = find.descendant(
      of: label,
      matching: find.byType(FadeTransition),
    );
    List<double> opacity() => tester
        .widgetList<FadeTransition>(fades)
        .map((dot) => dot.opacity.value)
        .toList();
    expect(opacity(), [0, 0, 0]);
    final sizeEdge = tester.getTopRight(find.text('10 B')).dx;
    expect(tester.getTopRight(label).dx, sizeEdge);
    for (var count = 1; count <= 3; count++) {
      await tester.pump(Duration(milliseconds: count == 1 ? 500 : 300));
      await tester.pump(const Duration(milliseconds: 100));
      expect(opacity()[count - 1], allOf(greaterThan(0), lessThan(1)));
      await tester.pump(const Duration(milliseconds: 100));
      expect(opacity(), [for (var i = 0; i < 3; i++) i < count ? 1.0 : 0.0]);
      expect(tester.getTopLeft(name), originalPosition);
      expect(tester.getTopRight(label).dx, sizeEdge);
    }
    await tester.pump(const Duration(milliseconds: 300));
    await tester.pump(const Duration(milliseconds: 200));
    expect(opacity(), [0, 0, 0]);
    await tester.tap(find.byType(SelectionRing).first);
    await tester.pump();
    expect(
      tester.getTopLeft(find.text('first')).dy,
      lessThan(tester.getTopLeft(find.text('later')).dy),
    );
    fs.scan.result.complete();
    await tester.pumpAndSettle();
    expect(label, findsNothing);
    expect(find.text('200 B'), findsOneWidget);
    expect(
      tester.getTopLeft(find.text('later')).dy,
      lessThan(tester.getTopLeft(find.text('first')).dy),
    );
    expect(
      tester.widget<SelectionRing>(find.byType(SelectionRing).last).selected,
      isTrue,
    );
  });

  testWidgets(
    'reduced motion shows three steady periods until the size arrives',
    (tester) async {
      tester.platformDispatcher.accessibilityFeaturesTestValue =
          const FakeAccessibilityFeatures(disableAnimations: true);
      addTearDown(
        tester.platformDispatcher.clearAccessibilityFeaturesTestValue,
      );
      final fs = DeferredTree();
      await tester.pumpWidget(StorageApp(fs: fs));
      await tester.pump();
      final dots = find.descendant(
        of: find.byType(PendingSizeDots),
        matching: find.text('...'),
      );
      expect(dots, findsOneWidget);
      await tester.pump(const Duration(milliseconds: 500));
      expect(dots, findsOneWidget);
      expect(
        tester.getTopRight(dots).dx,
        tester.getTopRight(find.text('10 B')).dx,
      );
      fs.scan.result.complete();
      await tester.pumpAndSettle();
      expect(dots, findsNothing);
      expect(find.text('200 B'), findsOneWidget);
    },
  );

  testWidgets('leaving a folder during a scan discards its late results', (
    tester,
  ) async {
    final fs = DeferredTree();
    await tester.pumpWidget(StorageApp(fs: fs));
    await tester.pump();
    await tester.tap(find.text('later'));
    await tester.pumpAndSettle();
    fs.scan.result.complete();
    await tester.pumpAndSettle();
    expect(find.text('child'), findsOneWidget);
    expect(find.text('first'), findsNothing);
    expect(
      find.descendant(of: find.byType(ListView), matching: find.text('later')),
      findsNothing,
    );
  });

  testWidgets(
    'mixed trash preserves the failed selection and retry refreshes the listing',
    (tester) async {
      final fs = MixedTrash();
      await tester.pumpWidget(StorageApp(fs: fs));
      await tester.pumpAndSettle();
      await tester.tap(find.byType(SelectionRing).first);
      await tester.tap(find.byType(SelectionRing).last);
      await tester.pump();
      await tester.tap(find.text('Move to Trash'));
      await tester.pumpAndSettle();
      expect(find.text('a'), findsNothing);
      expect(find.text('b'), findsOneWidget);
      expect(
        tester.widget<SelectionRing>(find.byType(SelectionRing)).selected,
        isTrue,
      );
      expect(find.textContaining('Volume has no trash'), findsOneWidget);
      fs.allowB = true;
      await tester.tap(find.text('Move to Trash'));
      await tester.pumpAndSettle();
      expect(find.text('Empty folder'), findsOneWidget);
      expect(find.text('Move to Trash'), findsNothing);
    },
  );

  testWidgets('open folder, select file, and return to root', (tester) async {
    await tester.pumpWidget(StorageApp(fs: Fixture()));
    await tester.pump();
    await tester.tap(find.text('samples'));
    await tester.pumpAndSettle();
    await tester.tap(find.byType(SelectionRing).first);
    await tester.pump();
    expect(find.text('Move to Trash'), findsOneWidget);
    await tester.tap(find.byTooltip('Home'));
    await tester.pump();
    expect(find.text('samples'), findsOneWidget);
    expect(find.text('Move to Trash'), findsNothing);
    await tester.pumpWidget(const SizedBox());
  });
}
