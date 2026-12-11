import 'dart:async';
import 'dart:io';
import 'package:path/path.dart' as p;
import 'size_cache.dart';
import 'ai_page.dart';
import 'recent_page.dart';
import 'inactive_page.dart';
import 'storage_overview.dart';

import 'package:material_ui/material_ui.dart';
import 'browser_widgets.dart';

import 'filesystem.dart';
import 'provider.dart';

void main() => runApp(StorageApp(fs: StorageFs()));

class StorageApp extends StatelessWidget {
  const StorageApp({super.key, required this.fs});
  final StorageFs fs;
  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'Desktop Storage',
    debugShowCheckedModeBanner: false,
    theme: storageTheme(),
    home: Browser(fs: fs),
  );
}

class Browser extends StatefulWidget {
  const Browser({super.key, required this.fs, this.ai});
  final DirectoryAI? ai;
  final StorageFs fs;
  @override
  State<Browser> createState() => _BrowserState();
}

class _BrowserState extends State<Browser> {
  final sizes = SizeCache();
  final storageIndex = StorageIndex();
  bool accessDenied = false;
  bool inactive = false, inactiveBusy = false;
  int inactiveRevision = 0;
  void _tab(int index) {
    final next = index == 1;
    if (next == inactive || deleting || inactiveBusy) return;
    adviceGeneration++;
    ai.close();
    session.cancel();
    setState(() {
      inactive = next;
      asking = false;
    });
    if (!next) _open(path, same: true, keep: Set.of(selected));
  }

  final scroll = ScrollController();
  final selected = <String>{};
  final hints = <String, String>{};
  late final ai = widget.ai ?? DirectoryAI();
  late String path = widget.fs.root;
  String? error, feedback, explanation;
  List<StorageEntry> rows = [];
  bool loading = true, deleting = false, asking = false;
  int? free;
  ScanSession session = ScanSession();
  int generation = 0;
  int adviceGeneration = 0;

  @override
  void initState() {
    super.initState();
    _open(widget.fs.root);
  }

  @override
  void dispose() {
    generation++;
    session.cancel();
    ai.close();
    scroll.dispose();
    super.dispose();
  }

  void _sort() {
    rows.sort((a, b) {
      final cmp = (b.bytes ?? -1).compareTo(a.bytes ?? -1);
      return cmp != 0 ? cmp : a.name.compareTo(b.name);
    });
  }

  Future<void> _open(
    String target, {
    Set<String> keep = const {},
    bool same = false,
  }) async {
    final ticket = ++generation;
    adviceGeneration++;
    ai.close();
    session.cancel();
    final scan = session = widget.fs.startScan()..cache = sizes;
    if (!same && scroll.hasClients) scroll.jumpTo(0);
    setState(() {
      path = target;
      loading = true;
      error = null;
      accessDenied = false;
      asking = false;
      explanation = null;
      hints.clear();
      selected.clear();
      if (!same) {
        rows = [];
        feedback = null;
      }
      free = null;
    });
    try {
      final contents = await widget.fs.list(target);
      if (ticket != generation) return;
      final pending = <StorageEntry>[];
      for (final item in contents.where((e) => e.folder && !e.requiresAccess)) {
        final cached = sizes.lookup(item.path, item.device, item.inode);
        if (cached == null) {
          pending.add(item);
        } else {
          item.restore(cached);
        }
      }
      setState(() {
        rows = contents;
        _sort();
        storageIndex.remember(target, rows);
        loading = false;
        selected.addAll(
          contents
              .where((e) => e.selectable && keep.contains(e.id))
              .map((e) => e.id),
        );
      });
      unawaited(_space(target, ticket));
      for (final item in pending) {
        if (inactive) return;
        if (ticket != generation || scan.cancelled) return;
        try {
          await scan.measure(widget.fs, item);
        } catch (e) {
          item.issue = e.toString();
        }
        if (ticket != generation || scan.cancelled) return;
        if (item.bytes != null) sizes.put(item.path, item.measurement);
        if (!item.selectable) selected.remove(item.id);
        _sortWithAnchor();
      }
    } catch (e) {
      if (ticket == generation) {
        setState(() {
          accessDenied = e is FolderAccessDenied;
          if (accessDenied) {
            widget.fs.grants.remove(target);
            _invalidate(target);
          }
          error = accessDenied
              ? 'Access to this folder was denied. You can try again after changing its permissions.'
              : e.toString();
          rows = [];
          loading = false;
        });
      }
    }
  }

  void _invalidate(String target, {FolderSize? removed}) {
    if (!inactive) inactiveRevision++;
    sizes.invalidate(target, removed: removed);
    storageIndex.invalidate(target);
    if (Platform.isMacOS && target != '/') {
      const data = '/System/Volumes/Data';
      final alias = p.isWithin(data, target)
          ? target.substring(data.length)
          : '$data$target';
      // The alias may cross a mount excluded from its parent measurement.
      sizes.invalidate(alias);
      storageIndex.invalidate(alias);
    }
  }

  Future<void> _requestAccess(String target) async {
    final allowed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Open ${p.basename(target)}?'),
        content: const Text(
          'Desktop Storage needs permission to read this folder. Your system may ask you to allow access.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Request access'),
          ),
        ],
      ),
    );
    if (allowed != true || !mounted) return;
    widget.fs.grants.add(target);
    _invalidate(target);
    await _open(target);
  }

  Future<void> _space(String target, int ticket) async {
    try {
      final value = await widget.fs.freeSpace(target);
      if (ticket == generation) setState(() => free = value);
    } on Exception {
      /* Free space can be unavailable on remote filesystems. */
    }
  }

  static const extent = 36.0;
  void _sortWithAnchor() {
    final offset = scroll.hasClients ? scroll.offset : 0.0;
    final index = (offset / extent).floor().clamp(0, rows.length - 1);
    final anchor = rows[index];
    setState(_sort);
    if (offset <= 0 ||
        !scroll.hasClients ||
        scroll.position.isScrollingNotifier.value) {
      return;
    }
    final next = rows.indexOf(anchor) * extent + offset % extent;
    scroll.jumpTo(next.clamp(0, scroll.position.maxScrollExtent));
  }

  void _clearAdvice() {
    adviceGeneration++;
    if (asking) ai.close();
    asking = false;
    explanation = null;
    hints.clear();
  }

  void _toggle(StorageEntry item) => setState(() {
    _clearAdvice();
    if (!selected.remove(item.id)) selected.add(item.id);
  });

  Iterable<StorageEntry> get trashSelection =>
      rows.where((e) => selected.contains(e.id) && e.canTrash);

  Future<void> _trash() async {
    final items = trashSelection.toList();
    if (deleting || items.isEmpty) return;
    session.cancel();
    setState(() => deleting = true);
    final failures = <String>[];
    final retry = Set.of(selected);
    var moved = 0;
    for (final item in items) {
      try {
        await widget.fs.trash(item);
        final known =
            item.bytes != null && item.allocated != null && item.issue == null;
        _invalidate(item.path, removed: known ? item.measurement : null);
        retry.remove(item.id);
        moved++;
      } catch (e) {
        failures.add('${item.name}: $e');
      }
    }
    if (!mounted) return;
    setState(() {
      feedback =
          'Moved $moved to Trash.${failures.isEmpty ? '' : ' ${failures.join('\n')}'}';
    });
    final refresh = _open(path, same: true, keep: retry);
    setState(() => deleting = false);
    await refresh;
  }

  void _cancelAdvice() {
    adviceGeneration++;
    ai.close();
    setState(() => asking = false);
  }

  Future<bool?> _models({bool forFolder = false}) => Navigator.push<bool>(
    context,
    MaterialPageRoute(
      builder: (_) => AIPage(
        ai: ai,
        forFolder: forFolder,
        snapshot: () => storageIndex.snapshot(sizes),
        onProfileChanged: () {
          if (mounted) {
            setState(() {
              explanation = null;
              hints.clear();
              if (!forFolder) inactiveRevision++;
            });
          }
        },
      ),
    ),
  );

  Future<void> _ask() async {
    final ticket = ++adviceGeneration;
    setState(() => asking = true);
    try {
      var config = await ai.read();
      if (!mounted || ticket != adviceGeneration) return;
      if (config == null) {
        if (await _models(forFolder: true) != true ||
            !mounted ||
            ticket != adviceGeneration) {
          return;
        }
        config = await ai.read();
      }
      if (!mounted || ticket != adviceGeneration || config == null) return;
      final result = await ai.ask(
        context,
        path,
        selected.isEmpty
            ? List.of(rows)
            : rows.where((e) => selected.contains(e.id)).toList(),
        selectedOnly: selected.isNotEmpty,
        config: config,
        current: () => mounted && ticket == adviceGeneration,
      );
      if (result != null && mounted && ticket == adviceGeneration) {
        setState(() {
          explanation = result.summary;
          hints.clear();
          hints.addAll(result.hints);
        });
      }
    } catch (e) {
      if (mounted && ticket == adviceGeneration) {
        setState(() => feedback = e.toString());
      }
    } finally {
      if (mounted && ticket == adviceGeneration) setState(() => asking = false);
    }
  }

  String sizeLabel(StorageEntry e) {
    if (e.requiresAccess) return 'Folder access required';
    if (e.issue != null) {
      return (e.bytes ?? 0) == 0 ? '—' : formatSize(e.bytes!);
    }
    if (e.bytes != null) return formatSize(e.bytes!);
    return e.folder ? 'Measurement in progress' : '—';
  }

  String get totalSize {
    if (loading || error != null) return '—';
    var bytes = 0;
    var incomplete = false;
    for (final e in rows) {
      bytes += e.bytes ?? 0;
      incomplete |=
          e.requiresAccess ||
          e.issue != null ||
          (e.folder && e.bytes == null) ||
          e.kind == 'unavailable';
    }
    if (incomplete && bytes == 0) return 'Unmeasured';
    return incomplete ? 'At least ${formatSize(bytes)}' : formatSize(bytes);
  }

  void _details(StorageEntry e) {
    showDialog<void>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text(e.name),
        content: SelectableText(
          [
            e.kind,
            'Logical size: ${sizeLabel(e)}',
            if (e.allocated != null)
              'Size on disk: ${formatSize(e.allocated!)}',
            if (e.issue != null) 'Incomplete measurement: ${e.issue}',
            ?hints[e.id],
            if (!e.eligible || e.requiresAccess) 'Unavailable for cleanup',
          ].join('\n'),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Close'),
          ),
        ],
      ),
    );
  }

  Future<void> _recent() async {
    final keep = Set.of(selected);
    session.cancel();
    final target = await Navigator.push<String>(
      context,
      MaterialPageRoute(
        builder: (_) => RecentPage(fs: widget.fs, current: path),
      ),
    );
    if (!mounted) return;
    if (target == null || target == path) {
      await _open(path, same: true, keep: keep);
    } else {
      await _open(target);
    }
  }

  void _menuAction(String choice) {
    switch (choice) {
      case 'AI':
        _models();
      case 'Recent':
        _recent();
      case 'Guide':
        Navigator.push(
          context,
          MaterialPageRoute<void>(builder: (_) => const StorageGuide()),
        );
    }
  }

  @override
  Widget build(BuildContext context) {
    const totalsStyle = TextStyle(fontWeight: FontWeight.bold);
    final actions = !loading && !deleting;
    final media = MediaQuery.sizeOf(context);
    return DefaultTabController(
      length: 2,
      child: Scaffold(
        body: SafeArea(
          child: Padding(
            padding: EdgeInsets.all(media.width < 600 ? 12 : 24),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.stretch,
              children: [
                Wrap(
                  alignment: WrapAlignment.spaceBetween,
                  crossAxisAlignment: WrapCrossAlignment.center,
                  children: [
                    Text(
                      'Desktop Storage',
                      style: Theme.of(context).textTheme.headlineSmall,
                    ),
                    Row(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        if (!inactive)
                          OutlinedButton.icon(
                            onPressed: asking
                                ? _cancelAdvice
                                : actions && error == null
                                ? _ask
                                : null,
                            icon: const Icon(Icons.auto_awesome_outlined),
                            label: Text(asking ? 'Cancel request' : 'Ask AI'),
                          ),
                        PopupMenuButton<String>(
                          tooltip: 'More options',
                          icon: const Icon(Icons.more_vert),
                          enabled: !inactiveBusy,
                          onSelected: _menuAction,
                          itemBuilder: (_) => [
                            PopupMenuItem(
                              value: 'AI',
                              enabled: actions && !asking,
                              child: const Text('AI'),
                            ),
                            PopupMenuItem(
                              value: 'Recent',
                              enabled: actions && !asking,
                              child: const Text('Recent'),
                            ),
                            const PopupMenuItem(
                              value: 'Guide',
                              child: Text('Guide'),
                            ),
                          ],
                        ),
                      ],
                    ),
                  ],
                ),
                IgnorePointer(
                  ignoring: deleting || inactiveBusy,
                  child: TabBar(
                    onTap: _tab,
                    tabs: const [
                      Tab(text: 'All'),
                      Tab(text: 'Inactive'),
                    ],
                  ),
                ),
                const SizedBox(height: 8),
                Expanded(
                  child: IndexedStack(
                    index: inactive ? 1 : 0,
                    children: [
                      Column(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: [
                          Row(
                            children: [
                              IconButton(
                                tooltip: 'Home',
                                onPressed: deleting
                                    ? null
                                    : () => _open(widget.fs.root),
                                icon: const Icon(Icons.home_outlined),
                              ),
                              Expanded(
                                child: Breadcrumbs(
                                  path: path,
                                  onOpen: deleting
                                      ? null
                                      : (value) => _open(value),
                                ),
                              ),
                              IconButton(
                                tooltip: 'Refresh',
                                onPressed: deleting
                                    ? null
                                    : () {
                                        if (accessDenied) {
                                          _requestAccess(path);
                                          return;
                                        }
                                        _invalidate(path);
                                        _open(
                                          path,
                                          same: true,
                                          keep: Set.of(selected),
                                        );
                                      },
                                icon: const Icon(Icons.refresh),
                              ),
                            ],
                          ),
                          if (explanation != null)
                            _notice(
                              explanation!,
                              () => setState(() => explanation = null),
                              key: const ValueKey('directory-explanation'),
                            ),
                          if (feedback != null)
                            _notice(
                              feedback!,
                              () => setState(() => feedback = null),
                            ),
                          const Divider(),
                          Expanded(
                            child: loading
                                ? const Center(
                                    child: CircularProgressIndicator(),
                                  )
                                : error != null
                                ? Center(
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        SelectableText(error!),
                                        if (accessDenied)
                                          TextButton(
                                            onPressed: () =>
                                                _requestAccess(path),
                                            child: const Text('Retry access'),
                                          ),
                                      ],
                                    ),
                                  )
                                : rows.isEmpty
                                ? const Center(child: Text('Empty folder'))
                                : ListView.builder(
                                    controller: scroll,
                                    itemExtent: extent,
                                    itemCount: rows.length,
                                    findChildIndexCallback: (key) {
                                      final i = rows.indexWhere(
                                        (e) => ValueKey(e.id) == key,
                                      );
                                      return i < 0 ? null : i;
                                    },
                                    itemBuilder: (context, i) {
                                      final e = rows[i];
                                      final awaitingSize =
                                          e.folder &&
                                          !e.requiresAccess &&
                                          e.bytes == null &&
                                          e.issue == null;
                                      final hint = hints[e.id];
                                      final muted = e.folder && e.issue != null
                                          ? const Color(0xff686868)
                                          : null;
                                      return InkWell(
                                        key: ValueKey(e.id),
                                        onLongPress: () => _details(e),
                                        onTap: !actions
                                            ? null
                                            : () {
                                                if (e.folder ||
                                                    e.kind == 'mount') {
                                                  if (e.requiresAccess) {
                                                    _requestAccess(e.path);
                                                  } else {
                                                    _open(e.path);
                                                  }
                                                } else if (e.canTrash) {
                                                  _toggle(e);
                                                }
                                              },
                                        child: Row(
                                          children: [
                                            SelectionRing(
                                              name: e.name,
                                              selected: selected.contains(e.id),
                                              onPressed: actions && e.selectable
                                                  ? () => _toggle(e)
                                                  : null,
                                            ),
                                            Icon(
                                              e.folder
                                                  ? Icons.folder_outlined
                                                  : e.kind == 'mount'
                                                  ? Icons.storage
                                                  : e.kind == 'link'
                                                  ? Icons.link
                                                  : Icons.description_outlined,
                                              size: 18,
                                              color: muted,
                                            ),
                                            const SizedBox(width: 8),
                                            Expanded(
                                              child: EntryName(
                                                e.name,
                                                muted: muted != null,
                                                trashUnavailable:
                                                    (e.folder ||
                                                        e.kind == 'mount') &&
                                                    !e.canTrash,
                                              ),
                                            ),
                                            if (hint != null)
                                              Tooltip(
                                                message: hint,
                                                triggerMode:
                                                    TooltipTriggerMode.manual,
                                                child: const Icon(
                                                  Icons
                                                      .tips_and_updates_outlined,
                                                  size: 18,
                                                ),
                                              ),
                                            Padding(
                                              padding:
                                                  const EdgeInsets.symmetric(
                                                    horizontal: 8,
                                                  ),
                                              child: Row(
                                                mainAxisSize: MainAxisSize.min,
                                                children: [
                                                  if (awaitingSize &&
                                                      !session.cancelled)
                                                    const PendingSizeDots()
                                                  else if (!awaitingSize &&
                                                      !e.requiresAccess)
                                                    Text(sizeLabel(e)),
                                                  if (e.containsLockedItems &&
                                                      !e.requiresAccess)
                                                    const SizedBox(width: 4),
                                                  if (e.requiresAccess ||
                                                      e.containsLockedItems)
                                                    Tooltip(
                                                      message: e.requiresAccess
                                                          ? 'Folder access required'
                                                          : 'Contains items that require access',
                                                      child: const Icon(
                                                        Icons.lock_outline,
                                                        size: 16,
                                                      ),
                                                    ),
                                                ],
                                              ),
                                            ),
                                          ],
                                        ),
                                      );
                                    },
                                  ),
                          ),
                          const Divider(),
                          Wrap(
                            alignment: WrapAlignment.spaceBetween,
                            crossAxisAlignment: WrapCrossAlignment.center,
                            children: [
                              Text(
                                loading || error != null
                                    ? 'Items: —'
                                    : '${rows.length} items',
                                style: totalsStyle,
                              ),
                              Text(
                                'Measured Size: $totalSize',
                                style: totalsStyle,
                              ),
                              if (selected.isNotEmpty)
                                SelectionCount(
                                  count: selected.length,
                                  onClear: actions
                                      ? () => setState(() {
                                          selected.clear();
                                          _clearAdvice();
                                        })
                                      : null,
                                ),
                              if (free != null)
                                Text('${formatSize(free!)} available'),
                              if (trashSelection.isNotEmpty)
                                FilledButton.icon(
                                  icon: const Icon(Icons.delete_outline),
                                  label: Text(
                                    trashSelection.length == selected.length
                                        ? 'Move to Trash'
                                        : 'Move ${trashSelection.length} to Trash',
                                  ),
                                  onPressed: actions ? _trash : null,
                                ),
                            ],
                          ),
                        ],
                      ),
                      InactivePage(
                        fs: widget.fs,
                        scope: path,
                        active: inactive,
                        revision: inactiveRevision,
                        ai: ai,
                        configure: () => _models(forFolder: true),
                        invalidate: (target) => _invalidate(target),
                        onBusy: (value) => setState(() => inactiveBusy = value),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  Widget _notice(String message, VoidCallback close, {Key? key}) => Row(
    key: key,
    children: [
      Expanded(
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxHeight: 95),
          child: SingleChildScrollView(child: SelectableText(message)),
        ),
      ),
      IconButton(
        tooltip: 'Dismiss',
        icon: const Icon(Icons.close),
        onPressed: close,
      ),
    ],
  );
}
