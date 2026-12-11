import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'browser_widgets.dart';
import 'filesystem.dart';
import 'provider.dart';

class InactivePage extends StatefulWidget {
  const InactivePage({
    super.key,
    required this.fs,
    required this.scope,
    required this.active,
    required this.ai,
    required this.configure,
    required this.invalidate,
    required this.onBusy,
    required this.revision,
  });
  final StorageFs fs;
  final String scope;
  final bool active;
  final int revision;
  final DirectoryAI ai;
  final Future<bool?> Function() configure;
  final void Function(String) invalidate;
  final ValueChanged<bool> onBusy;
  @override
  State<InactivePage> createState() => _InactivePageState();
}

class _InactivePageState extends State<InactivePage> {
  int months = 3;
  bool byDate = false, deleting = false, asking = false;
  int adviceTicket = 0;
  InactiveScan? scan;
  DateTime asOf = DateTime.now();
  InactiveInventory? snapshot;
  List<StorageEntry> roots = [];
  final children = <String, List<StorageEntry>>{};
  final expanded = <String>{}, loadingChildren = <String>{};
  final selected = <String, StorageEntry>{};
  String? feedback, error;
  Advice? advice;

  @override
  void didUpdateWidget(InactivePage old) {
    super.didUpdateWidget(old);
    if (!widget.active ||
        widget.scope != old.scope ||
        widget.revision != old.revision) {
      scan?.cancel();
      scan = null;
      _clearAdvice();
      if (widget.scope != old.scope || widget.revision != old.revision) {
        snapshot = null;
        selected.clear();
        feedback = null;
      }
    }
    if (widget.active &&
        snapshot == null &&
        scan == null &&
        (!old.active ||
            old.scope != widget.scope ||
            old.revision != widget.revision)) {
      _load();
    }
  }

  @override
  void initState() {
    super.initState();
    if (widget.active) _load();
  }

  @override
  void dispose() {
    scan?.cancel();
    if (asking) widget.ai.close();
    super.dispose();
  }

  void _clearAdvice() {
    adviceTicket++;
    if (asking) widget.ai.close();
    asking = false;
    advice = null;
  }

  Future<void> _load() async {
    scan?.cancel();
    final job = widget.fs.startInactiveScan();
    setState(() {
      scan = job;
      asOf = DateTime.now();
      _clearAdvice();
      snapshot = null;
      roots = [];
      expanded.clear();
      children.clear();
      loadingChildren.clear();
      error = null;
    });
    try {
      final data = await job.read(
        widget.fs,
        widget.scope,
        inactivityCutoff(asOf, 1),
      );
      if (!mounted || scan != job) return;
      setState(() {
        snapshot = data;
        _filter();
      });
    } catch (e) {
      if (mounted && scan == job) setState(() => error = e.toString());
    } finally {
      if (mounted && scan == job) setState(() => scan = null);
    }
  }

  int _compare(StorageEntry a, StorageEntry b) {
    final cmp = byDate
        ? (a.modified?.millisecondsSinceEpoch ?? 0).compareTo(
            b.modified?.millisecondsSinceEpoch ?? 0,
          )
        : (b.bytes ?? 0).compareTo(a.bytes ?? 0);
    return cmp != 0 ? cmp : a.path.compareTo(b.path);
  }

  bool _hasAncestor(String path, bool Function(String) included) {
    var ancestor = p.dirname(path);
    while (ancestor != widget.scope && p.isWithin(widget.scope, ancestor)) {
      if (included(ancestor)) return true;
      ancestor = p.dirname(ancestor);
    }
    return false;
  }

  void _filter() {
    final cutoff = inactivityCutoff(asOf, months);
    final matches = <String, StorageEntry>{
      for (final e in snapshot?.folders.values ?? <StorageEntry>[])
        if (e.path != widget.scope &&
            (e.bytes ?? 0) > 0 &&
            e.modified!.isBefore(cutoff))
          e.path: e,
    };
    roots =
        matches.values
            .where((e) => !_hasAncestor(e.path, matches.containsKey))
            .toList()
          ..sort(_compare);
    selected.removeWhere((path, e) => matches[path]?.id != e.id);
    selected.updateAll((path, _) => matches[path]!);
    for (final rows in children.values) {
      rows.sort(_compare);
    }
  }

  Future<void> _expand(StorageEntry e) async {
    if (expanded.contains(e.path)) {
      setState(() => expanded.remove(e.path));
      return;
    }
    if (children.containsKey(e.path)) {
      setState(() => expanded.add(e.path));
      return;
    }
    final data = snapshot;
    if (data == null || !loadingChildren.add(e.path)) return;
    setState(() {});
    try {
      final entries = await widget.fs.listDated(e);
      if (!mounted ||
          !identical(snapshot?.folders, data.folders) ||
          data.folders[e.path] != e) {
        return;
      }
      final rows = <StorageEntry>[];
      for (final child in entries) {
        if (!child.folder) {
          rows.add(child);
          continue;
        }
        final measured = data.folders[child.path];
        if (measured != null &&
            measured.id == child.id &&
            !child.requiresAccess) {
          rows.add(measured);
        }
      }
      setState(() {
        children[e.path] = rows..sort(_compare);
        expanded.add(e.path);
      });
    } catch (err) {
      if (mounted && identical(snapshot?.folders, data.folders)) {
        setState(() => feedback = err.toString());
      }
    } finally {
      if (mounted && identical(snapshot?.folders, data.folders)) {
        setState(() => loadingChildren.remove(e.path));
      }
    }
  }

  void _toggle(StorageEntry e) => setState(() {
    _clearAdvice();
    if (selected.remove(e.path) == null) {
      if (e.canTrash) {
        selected.removeWhere(
          (path, child) => child.canTrash && p.isWithin(e.path, path),
        );
      }
      selected[e.path] = e;
    }
  });

  Iterable<StorageEntry> get trashSelection =>
      selected.values.where((e) => e.canTrash);

  void _updateTrashResults(StorageEntry entry, {InactiveInventory? rechecked}) {
    final inventory = snapshot!;
    final folders = inventory.folders;
    bool inSubtree(String path) =>
        path == entry.path || p.isWithin(entry.path, path);

    folders.removeWhere((path, _) => inSubtree(path));
    children.removeWhere((path, _) => inSubtree(path));
    expanded.removeWhere(inSubtree);

    // Ancestor sizes and dates describe the original inventory. Subtract the
    // bytes that the same inventory attributed to the removed subtree.
    var parent = p.dirname(entry.path);
    while (parent == widget.scope || p.isWithin(widget.scope, parent)) {
      final ancestor = folders[parent];
      if (ancestor != null) {
        if (rechecked != null) {
          // A changed subtree makes this ancestor's cached result unreliable.
          folders.remove(parent);
        } else {
          ancestor.bytes = ancestor.bytes! - entry.bytes!;
          if (ancestor.bytes! <= 0) folders.remove(parent);
        }
      }
      if (parent == widget.scope) break;
      parent = p.dirname(parent);
    }
    if (rechecked != null) {
      folders.addAll(rechecked.folders);
      if (rechecked.partial) snapshot = (folders: folders, partial: true);
    }

    children.removeWhere((path, _) => !folders.containsKey(path));
    expanded.removeWhere((path) => !folders.containsKey(path));
    for (final rows in children.values) {
      rows.removeWhere((child) => child.folder && folders[child.path] != child);
    }
    _filter();
  }

  Future<void> _trash() async {
    final items = trashSelection.toList();
    if (items.isEmpty || deleting) return;
    final ok = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Move folders to Trash?'),
        content: Text(
          'Move ${items.length} selected folder(s) and all their contents to Trash?',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Confirm'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted || !widget.active) return;
    widget.onBusy(true);
    setState(() {
      deleting = true;
      _clearAdvice();
    });
    final failures = <String>[];
    var moved = 0;
    try {
      for (final e in items) {
        try {
          final data = await widget.fs.startInactiveScan().read(
            widget.fs,
            e.path,
            inactivityCutoff(asOf, 1),
          );
          if (!mounted) return;
          final current = data.folders[e.path];
          if (data.partial ||
              current == null ||
              !current.modified!.isBefore(
                inactivityCutoff(DateTime.now(), months),
              ) ||
              current.id != e.id ||
              !current.canTrash) {
            setState(() {
              selected.remove(e.path);
              _updateTrashResults(e, rechecked: data);
            });
            throw StateError('Folder changed or is no longer eligible');
          }
          await widget.fs.trash(current);
          if (!mounted) return;
          widget.invalidate(e.path);
          setState(() => _updateTrashResults(e));
          moved++;
        } catch (err) {
          failures.add('${e.path}: $err');
        }
      }
      if (mounted) {
        setState(
          () => feedback = ['Moved $moved to Trash.', ...failures].join('\n'),
        );
      }
    } finally {
      if (mounted) {
        setState(() => deleting = false);
        widget.onBusy(false);
      }
    }
  }

  Future<void> _ask() async {
    final ticket = ++adviceTicket;
    bool current() => mounted && widget.active && ticket == adviceTicket;
    final items = selected.isEmpty ? List.of(roots) : selected.values.toList()
      ..sort(_compare);
    final subset = selected.isNotEmpty;
    setState(() => asking = true);
    try {
      var config = await widget.ai.read();
      if (!current()) return;
      if (config == null) {
        if (await widget.configure() != true || !current()) return;
        config = await widget.ai.read();
      }
      if (!mounted || !current() || config == null) return;
      final result = await widget.ai.askInactive(
        context,
        widget.scope,
        months,
        inactivityCutoff(asOf, months),
        items,
        subset,
        snapshot!.partial,
        config: config,
        current: current,
      );
      if (current() && result != null) setState(() => advice = result);
    } catch (e) {
      if (current()) setState(() => feedback = e.toString());
    } finally {
      if (current()) setState(() => asking = false);
    }
  }

  Widget _row(StorageEntry e, int depth) {
    final covered =
        e.canTrash &&
        _hasAncestor(e.path, (path) => selected[path]?.canTrash == true);
    final label = depth == 0 ? p.relative(e.path, from: widget.scope) : e.name;
    final date =
        e.modified?.toLocal().toIso8601String().split('T').first ?? '—';
    return Padding(
      padding: EdgeInsets.only(left: (depth.clamp(0, 6) * 12).toDouble()),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              if (e.folder)
                SelectionRing(
                  name: e.name,
                  selected: covered || selected.containsKey(e.path),
                  onPressed: !covered && !deleting ? () => _toggle(e) : null,
                )
              else
                const SizedBox(width: 36),
              Expanded(
                child: InkWell(
                  onTap: e.folder && !deleting ? () => _expand(e) : null,
                  child: Tooltip(
                    message: e.path,
                    child: Row(
                      children: [
                        Icon(
                          e.folder
                              ? (expanded.contains(e.path)
                                    ? Icons.expand_more
                                    : Icons.chevron_right)
                              : Icons.description_outlined,
                          size: 18,
                        ),
                        const SizedBox(width: 4),
                        Expanded(
                          child: EntryName(
                            label,
                            trashUnavailable: e.folder && !e.canTrash,
                          ),
                        ),
                        if (loadingChildren.contains(e.path))
                          const SizedBox.square(
                            dimension: 14,
                            child: CircularProgressIndicator(strokeWidth: 1),
                          ),
                      ],
                    ),
                  ),
                ),
              ),
              SizedBox(
                width: 76,
                child: Text(
                  e.bytes == null ? '—' : formatSize(e.bytes!),
                  textAlign: TextAlign.end,
                ),
              ),
              SizedBox(width: 105, child: Text(date, textAlign: TextAlign.end)),
            ],
          ),
          if (advice?.hints[e.id] case final String hint) Text(hint),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    if (!widget.active) return const SizedBox.shrink();
    final visible = <(StorageEntry, int)>[];
    void append(StorageEntry e, int depth) {
      visible.add((e, depth));
      if (expanded.contains(e.path)) {
        for (final child in children[e.path] ?? <StorageEntry>[]) {
          append(child, depth + 1);
        }
      }
    }

    for (final e in roots) {
      append(e, 0);
    }
    final busy = scan != null;
    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Wrap(
          spacing: 8,
          crossAxisAlignment: WrapCrossAlignment.center,
          children: [
            const Text('Older than (months)'),
            for (final n in [1, 3, 5, 12])
              ChoiceChip(
                label: Text('$n'),
                selected: n == months,
                onSelected: deleting
                    ? null
                    : (_) => setState(() {
                        months = n;
                        _clearAdvice();
                        _filter();
                      }),
              ),
            IconButton(
              tooltip: 'Refresh inactive folders',
              onPressed: deleting ? null : _load,
              icon: const Icon(Icons.refresh),
            ),
            OutlinedButton.icon(
              icon: const Icon(Icons.auto_awesome_outlined),
              onPressed: asking
                  ? () => setState(_clearAdvice)
                  : !deleting && !busy && roots.isNotEmpty
                  ? _ask
                  : null,
              label: Text(asking ? 'Cancel request' : 'Ask AI'),
            ),
          ],
        ),
        Tooltip(
          message: widget.scope,
          child: Text(
            'Folders under ${widget.scope}',
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        Row(
          children: [
            const Expanded(child: Text('Folder')),
            TextButton(
              onPressed: deleting
                  ? null
                  : () => setState(() {
                      byDate = false;
                      _filter();
                    }),
              child: Text(byDate ? 'Size' : 'Size ↓'),
            ),
            TextButton(
              onPressed: deleting
                  ? null
                  : () => setState(() {
                      byDate = true;
                      _filter();
                    }),
              child: Text(byDate ? 'Modified date ↑' : 'Modified date'),
            ),
          ],
        ),
        if (advice != null || feedback != null)
          ConstrainedBox(
            constraints: const BoxConstraints(maxHeight: 84),
            child: SingleChildScrollView(
              child: SelectableText([?feedback, ?advice?.summary].join('\n')),
            ),
          ),
        if (snapshot?.partial == true)
          const Text(
            'Some locations could not be fully scanned. Their totals are excluded.',
          ),
        Expanded(
          key: const ValueKey('inactive-results'),
          child: busy
              ? const Center(child: Text('Scanning folder contents…'))
              : error != null
              ? Center(child: Text(error!))
              : roots.isEmpty
              ? const Center(
                  child: Text('No inactive folders for this period.'),
                )
              : ListView.builder(
                  itemCount: visible.length,
                  itemBuilder: (_, i) => _row(visible[i].$1, visible[i].$2),
                ),
        ),
        if (selected.isNotEmpty || deleting)
          Wrap(
            spacing: 12,
            crossAxisAlignment: WrapCrossAlignment.center,
            children: [
              SelectionCount(
                count: selected.length,
                onClear: deleting
                    ? null
                    : () => setState(() {
                        selected.clear();
                        _clearAdvice();
                      }),
              ),
              if (trashSelection.isNotEmpty)
                FilledButton.icon(
                  onPressed: deleting || busy || snapshot == null
                      ? null
                      : _trash,
                  icon: const Icon(Icons.delete_outline),
                  label: Text(
                    deleting
                        ? 'Moving to Trash…'
                        : trashSelection.length == selected.length
                        ? 'Move to Trash'
                        : 'Move ${trashSelection.length} to Trash',
                  ),
                ),
            ],
          ),
      ],
    );
  }
}
