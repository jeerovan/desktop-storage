import 'package:desktop_storage/browser_widgets.dart';
import 'package:material_ui/material_ui.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:path/path.dart' as p;

class BrowserNavigation {
  BrowserNavigation(this.tester);
  final WidgetTester tester;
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
}
