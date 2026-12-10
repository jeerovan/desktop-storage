import 'dart:io';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'filesystem.dart';
import 'recent_storage.dart';

class RecentPage extends StatefulWidget {
  const RecentPage({super.key, required this.fs, required this.current});
  final StorageFs fs;
  final String current;
  @override
  State<RecentPage> createState() => _RecentPageState();
}

class _RecentPageState extends State<RecentPage> {
  late final home = widget.fs.home;
  late String scope = widget.current == widget.fs.root ? home : widget.current;
  int generation = 0;
  RecentJob? job;
  ActivityScan? scan;
  ActivityBaseline? baseline;
  List<RecentItem> rows = [];
  String? message;
  bool busy = false;

  @override
  void initState() {
    super.initState();
    _scan(scope);
  }

  Future<void> _scan(String target) async {
    final ticket = ++generation;
    job?.cancel();
    final current = RecentJob(widget.fs, home);
    job = current;
    setState(() {
      scope = target;
      busy = true;
      message = null;
      rows = [];
      scan = null;
      baseline = null;
    });
    try {
      final snapshot = await current.run(target);
      if (!mounted || ticket != generation) return;
      ActivityBaseline? previous;
      String? notice;
      try {
        previous = await RecentHistory.local(home).compareAndSave(snapshot);
      } on FileSystemException {
        notice =
            'Local history is unavailable. Showing recently modified files only.';
      }
      if (!mounted || ticket != generation) return;
      final ranked = rankRecent(snapshot, previous);
      setState(() {
        scan = snapshot;
        baseline = previous;
        rows = ranked;
        message = notice;
      });
    } on FolderAccessDenied {
      if (mounted && ticket == generation) {
        setState(
          () => message =
              'Access required. Open this folder in the browser to request access, then scan again.',
        );
      }
    } catch (e) {
      if (mounted && ticket == generation) {
        setState(() => message = 'Could not finish this scan. $e');
      }
    } finally {
      if (mounted && ticket == generation) {
        setState(() {
          busy = false;
          job = null;
        });
      }
    }
  }

  void _cancel() {
    generation++;
    job?.cancel();
    setState(() {
      job = null;
      busy = false;
      message = 'Scan cancelled.';
    });
  }

  @override
  void dispose() {
    generation++;
    job?.cancel();
    super.dispose();
  }

  String _date(DateTime value) {
    final local = value.toLocal();
    final material = MaterialLocalizations.of(context);
    return '${material.formatShortDate(local)} · ${material.formatTimeOfDay(TimeOfDay.fromDateTime(local))}';
  }

  Widget _row(RecentItem item) {
    final group = item.group, source = group.source;
    final newest = group.lastModified == 0
        ? null
        : DateTime.fromMillisecondsSinceEpoch(group.lastModified * 1000);
    final delta = item.growth;
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 12),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              Expanded(
                child: Text(
                  p.basename(source.path),
                  style: Theme.of(context).textTheme.titleMedium,
                ),
              ),
              TextButton.icon(
                onPressed: () => Navigator.pop(context, source.path),
                icon: const Icon(Icons.folder_open_outlined),
                label: const Text('Open folder'),
              ),
            ],
          ),
          SelectableText(source.path),
          const SizedBox(height: 4),
          Text(
            source.label == 'Unknown source'
                ? source.label
                : 'Likely source · ${source.label}',
          ),
          Wrap(
            spacing: 16,
            runSpacing: 4,
            children: [
              Text(
                '${formatSize(group.modified)} in recently modified files',
                style: const TextStyle(fontWeight: FontWeight.bold),
              ),
              Text('${formatSize(group.allocated)} on disk'),
              if (delta != null)
                Text(
                  delta == 0
                      ? 'No net change'
                      : '${delta > 0 ? "+" : "−"}${formatSize(delta.abs())} net change',
                ),
            ],
          ),
          if (newest != null) Text('Last file change · ${_date(newest)}'),
          const SizedBox(height: 4),
          Text(source.advice),
        ],
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final scopes = <String, String>{
      home: 'Home',
      widget.fs.root: 'Filesystem root',
    };
    if (!scopes.containsKey(widget.current)) {
      scopes[widget.current] = 'Current folder';
    }
    return Scaffold(
      appBar: AppBar(title: const Text('Recent')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 920),
          child: CustomScrollView(
            slivers: [
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 12, 24, 8),
                sliver: SliverToBoxAdapter(
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'Recent storage activity',
                        style: Theme.of(context).textTheme.headlineSmall,
                      ),
                      const SizedBox(height: 6),
                      Text(
                        'Last 7 days · At least ${formatSize(minimumRecentBytes)} of recent activity. Larger and newer changes rank higher. Likely sources are inferred from folder paths.',
                      ),
                      const SizedBox(height: 12),
                      Wrap(
                        spacing: 8,
                        runSpacing: 6,
                        crossAxisAlignment: WrapCrossAlignment.center,
                        children: [
                          for (final choice in scopes.entries)
                            ChoiceChip(
                              label: Text(choice.value),
                              selected: scope == choice.key,
                              onSelected: (_) {
                                if (scope != choice.key) _scan(choice.key);
                              },
                            ),
                          TextButton.icon(
                            onPressed: busy ? _cancel : () => _scan(scope),
                            icon: Icon(busy ? Icons.close : Icons.refresh),
                            label: Text(busy ? 'Cancel scan' : 'Scan again'),
                          ),
                        ],
                      ),
                      const SizedBox(height: 8),
                      SelectableText(scope),
                      if (busy) ...[
                        const SizedBox(height: 8),
                        const LinearProgressIndicator(),
                        const Text('Measuring folders…'),
                      ],
                      if (message != null) Text(message!),
                      if (scan case final done?) ...[
                        const SizedBox(height: 8),
                        Text(
                          'Scanned ${_date(done.time)} · ${rows.length} qualifying folder groups · ${done.skipped} entries skipped due to access or scan errors.',
                        ),
                        Text(
                          baseline == null
                              ? 'Recently modified bytes show the current space used by changed files. Net growth becomes available after a comparable scan.'
                              : 'Net change compares on-disk usage with ${_date(baseline!.time)}. Recently modified bytes can include rewritten files.',
                        ),
                        if (rows.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 20),
                            child: Text(
                              'No measured folder groups meet the recent activity threshold.',
                            ),
                          ),
                      ],
                    ],
                  ),
                ),
              ),
              SliverPadding(
                padding: const EdgeInsets.fromLTRB(24, 0, 24, 24),
                sliver: SliverList.builder(
                  itemCount: rows.length,
                  itemBuilder: (_, i) => Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [const Divider(height: 1), _row(rows[i])],
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
