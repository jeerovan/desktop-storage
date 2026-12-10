import 'package:material_ui/material_ui.dart';
import 'browser_widgets.dart';
import 'model_config.dart';
import 'provider.dart';
import 'storage_overview.dart';

class AIPage extends StatefulWidget {
  const AIPage({
    super.key,
    required this.ai,
    required this.snapshot,
    required this.onProfileChanged,
    this.forFolder = false,
    this.configFiles = const ModelConfigFiles(),
  });
  final DirectoryAI ai;
  final StorageOverview Function() snapshot;
  final VoidCallback onProfileChanged;
  final bool forFolder;
  final ModelConfigFiles configFiles;

  @override
  State<AIPage> createState() => _AIPageState();
}

class _AIPageState extends State<AIPage> {
  ModelProfiles? book;
  String? error;
  Advice? report;
  bool saving = false, analyzing = false, transferring = false;
  int generation = 0;

  @override
  void initState() {
    super.initState();
    _load();
  }

  Future<void> _load() async {
    setState(() => error = null);
    try {
      final profiles = await widget.ai.store.load();
      if (mounted) setState(() => book = profiles);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> _save(ModelProfiles next) async {
    setState(() => saving = true);
    try {
      await widget.ai.store.save(next);
      if (!mounted) return;
      setState(() {
        book = next;
        report = null;
        error = null;
      });
      widget.onProfileChanged();
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  Future<void> _change(ModelProfiles next) async {
    if (saving || analyzing) return;
    try {
      await _save(next);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    }
  }

  Future<void> _transfer({required bool exporting}) async {
    final current = book;
    if (current == null || transferring || saving || analyzing) return;
    setState(() {
      transferring = true;
      error = null;
    });
    try {
      final completed = exporting
          ? await _exportConfig(current)
          : await _importConfig(current);
      if (!completed) return;
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text(
              exporting
                  ? 'Model configuration exported.'
                  : 'Model configuration imported.',
            ),
          ),
        );
      }
    } on FormatException catch (e) {
      if (mounted) setState(() => error = e.message);
    } catch (_) {
      if (mounted) {
        setState(
          () => error = exporting
              ? 'Could not export the configuration. Check the destination and try again.'
              : 'Could not import the configuration. Check file access and the desktop keyring, then try again.',
        );
      }
    } finally {
      if (mounted) setState(() => transferring = false);
    }
  }

  Future<bool> _exportConfig(ModelProfiles current) async {
    var includeKeys = false;
    if (current.profiles.any((p) => p.key.isNotEmpty)) {
      final choice = await showDialog<bool>(
        context: context,
        builder: (c) => AlertDialog(
          title: const Text('Export model configuration'),
          content: const Text(
            'Save all models and the selected model to JSON. If you include API keys, anyone who can read the file can use them.',
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(c),
              child: const Text('Cancel'),
            ),
            TextButton(
              onPressed: () => Navigator.pop(c, true),
              child: const Text('Include API keys'),
            ),
            FilledButton(
              onPressed: () => Navigator.pop(c, false),
              child: const Text('Export without keys'),
            ),
          ],
        ),
      );
      if (choice == null || !mounted) return false;
      includeKeys = choice;
    }
    final path = await widget.configFiles.chooseExport();
    if (path == null || !mounted) return false;
    await widget.configFiles.write(
      path,
      encodeModelConfig(current, includeKeys: includeKeys),
    );
    return true;
  }

  Future<bool> _importConfig(ModelProfiles current) async {
    final path = await widget.configFiles.chooseImport();
    if (path == null || !mounted) return false;
    final raw = await widget.configFiles.read(path);
    final preview = previewModelConfig(raw, current);
    if (!mounted) return false;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: const Text('Import model configuration?'),
        scrollable: true,
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              '${preview.incoming.length - preview.updated} new · ${preview.updated} matching profiles to update',
            ),
            Text('Selected model: ${preview.merged.selected}'),
            const SizedBox(height: 10),
            for (final profile in preview.incoming)
              ListTile(
                contentPadding: EdgeInsets.zero,
                title: Text(profile.name),
                subtitle: Text('${profile.model} · ${profile.base}'),
              ),
            const Text(
              'Other saved models are kept. A profile imported without a key keeps its saved key only if its name and endpoint match.',
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Import models'),
          ),
        ],
      ),
    );
    if (confirmed != true || !mounted) return false;
    await _save(preview.merged);
    return true;
  }

  void _edit([ProviderSettings? previous]) {
    Navigator.push<void>(
      context,
      MaterialPageRoute(
        builder: (_) => _ModelEditor(
          previous: previous,
          save: (profile) => _save(book!.put(profile, previous: previous)),
        ),
      ),
    );
  }

  Future<void> _delete(ProviderSettings profile) async {
    final remove = await showDialog<bool>(
      context: context,
      builder: (c) => AlertDialog(
        title: Text('Delete ${profile.name}?'),
        content: const Text(
          'This removes the saved profile and its API key from this app.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(c),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(c, true),
            child: const Text('Delete'),
          ),
        ],
      ),
    );
    if (mounted && remove == true) await _change(book!.remove(profile));
  }

  Future<void> _analyze() async {
    final profile = book?.active;
    if (profile == null || analyzing || saving) return;
    final snapshot = widget.snapshot();
    if (!snapshot.hasData) {
      setState(
        () => error =
            'No storage measurements yet. Browse a folder and try again.',
      );
      return;
    }
    final ticket = ++generation;
    setState(() => error = null);
    try {
      final approved = await widget.ai.confirm(
        context,
        profile,
        snapshot.metadata,
        title: 'Share storage measurements?',
        note:
            'Includes measured sizes by area and up to 12 measured folders and 12 files from browsed listings.',
      );
      if (!approved || !mounted || generation != ticket) return;
      setState(() => analyzing = true);
      final advice = await widget.ai.analyze(profile, snapshot);
      if (mounted && generation == ticket) setState(() => report = advice);
    } catch (e) {
      if (mounted && generation == ticket) setState(() => error = e.toString());
    } finally {
      if (mounted && generation == ticket) setState(() => analyzing = false);
    }
  }

  void _cancel() {
    generation++;
    widget.ai.close();
    setState(() => analyzing = false);
  }

  @override
  void dispose() {
    generation++;
    if (analyzing) widget.ai.close();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final profiles = book;
    final enabled = !saving && !analyzing && !transferring;
    final heading = Theme.of(context).textTheme.titleLarge;
    return PopScope(
      canPop: !saving && !transferring,
      child: Scaffold(
        appBar: AppBar(title: const Text('AI')),
        body: Align(
          alignment: Alignment.topCenter,
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 760),
            child: ListView(
              padding: const EdgeInsets.fromLTRB(24, 16, 24, 32),
              children: [
                if (error != null) SelectableText(error!),
                if (profiles == null)
                  if (error == null)
                    const Center(child: CircularProgressIndicator())
                  else
                    Align(
                      alignment: Alignment.centerLeft,
                      child: TextButton(
                        onPressed: _load,
                        child: const Text('Retry'),
                      ),
                    )
                else ...[
                  Wrap(
                    alignment: WrapAlignment.spaceBetween,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    spacing: 12,
                    runSpacing: 8,
                    children: [
                      Text('Models', style: heading),
                      Wrap(
                        spacing: 8,
                        runSpacing: 4,
                        children: [
                          TextButton.icon(
                            onPressed: enabled
                                ? () => _transfer(exporting: false)
                                : null,
                            icon: const Icon(Icons.file_open_outlined),
                            label: const Text('Import config'),
                          ),
                          TextButton.icon(
                            onPressed: enabled && profiles.profiles.isNotEmpty
                                ? () => _transfer(exporting: true)
                                : null,
                            icon: const Icon(Icons.save_alt),
                            label: const Text('Export config'),
                          ),
                          OutlinedButton.icon(
                            onPressed: enabled ? () => _edit() : null,
                            icon: const Icon(Icons.add),
                            label: const Text('Add model'),
                          ),
                        ],
                      ),
                    ],
                  ),
                  if (profiles.profiles.isEmpty)
                    const Padding(
                      padding: EdgeInsets.symmetric(vertical: 16),
                      child: Text(
                        'Add a model or import a configuration to use AI.',
                      ),
                    ),
                  for (final profile in profiles.profiles)
                    ListTile(
                      contentPadding: EdgeInsets.zero,
                      leading: SelectionRing(
                        name: profile.name,
                        selected: profile.name == profiles.selected,
                        onPressed: enabled ? () => _select(profile) : null,
                      ),
                      title: Text(profile.name),
                      subtitle: Text(
                        '${profile.model} · ${profile.base}',
                        maxLines: 2,
                        overflow: TextOverflow.ellipsis,
                      ),
                      onTap: enabled ? () => _select(profile) : null,
                      trailing: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          IconButton(
                            tooltip: 'Edit ${profile.name}',
                            onPressed: enabled ? () => _edit(profile) : null,
                            icon: const Icon(Icons.edit_outlined),
                          ),
                          IconButton(
                            tooltip: 'Delete ${profile.name}',
                            onPressed: enabled ? () => _delete(profile) : null,
                            icon: const Icon(Icons.delete_outline),
                          ),
                        ],
                      ),
                    ),
                  if (widget.forFolder && profiles.active != null)
                    Align(
                      alignment: Alignment.centerLeft,
                      child: FilledButton(
                        onPressed: enabled
                            ? () => Navigator.pop(context, true)
                            : null,
                        child: const Text('Continue with selected model'),
                      ),
                    ),
                  const Divider(height: 36),
                  Text('Storage analysis', style: heading),
                  const SizedBox(height: 8),
                  const Text(
                    'Review where space is used and which files or folders may be worth cleaning up. Analysis uses sizes measured so far in this session.',
                  ),
                  const SizedBox(height: 12),
                  Align(
                    alignment: Alignment.centerLeft,
                    child: FilledButton.icon(
                      onPressed: analyzing
                          ? _cancel
                          : profiles.active != null && enabled
                          ? _analyze
                          : null,
                      icon: Icon(
                        analyzing ? Icons.close : Icons.auto_awesome_outlined,
                      ),
                      label: Text(
                        analyzing ? 'Cancel analysis' : 'Analyze storage',
                      ),
                    ),
                  ),
                  if (analyzing)
                    const Padding(
                      padding: EdgeInsets.only(top: 12),
                      child: LinearProgressIndicator(),
                    ),
                  if (report case final result?) ...[
                    const SizedBox(height: 20),
                    SelectableText(result.summary),
                    if (result.hints.isEmpty)
                      const Padding(
                        padding: EdgeInsets.only(top: 8),
                        child: Text(
                          'No specific cleanup candidates suggested.',
                        ),
                      ),
                    for (final item in result.hints.entries)
                      Padding(
                        padding: const EdgeInsets.only(top: 12),
                        child: Column(
                          crossAxisAlignment: CrossAxisAlignment.start,
                          children: [
                            SelectableText(
                              item.key,
                              style: Theme.of(context).textTheme.titleSmall,
                            ),
                            SelectableText(item.value),
                          ],
                        ),
                      ),
                  ],
                ],
              ],
            ),
          ),
        ),
      ),
    );
  }

  void _select(ProviderSettings profile) {
    if (profile.name != book!.selected) {
      _change(ModelProfiles(book!.profiles, profile.name));
    }
  }
}

class _ModelEditor extends StatefulWidget {
  const _ModelEditor({required this.previous, required this.save});
  final ProviderSettings? previous;
  final Future<void> Function(ProviderSettings) save;
  @override
  State<_ModelEditor> createState() => _ModelEditorState();
}

class _ModelEditorState extends State<_ModelEditor> {
  late final name = TextEditingController(text: widget.previous?.name);
  late final base = TextEditingController(text: widget.previous?.base);
  late final model = TextEditingController(text: widget.previous?.model);
  late final keyField = TextEditingController(text: widget.previous?.key);
  String? error;
  bool saving = false;

  @override
  void dispose() {
    for (final input in [name, base, model, keyField]) {
      input.dispose();
    }
    super.dispose();
  }

  Future<void> _submit() async {
    if (saving) return;
    final url = base.text.trim();
    if (name.text.trim().isEmpty ||
        model.text.trim().isEmpty ||
        !validModelBase(url)) {
      setState(
        () => error =
            'Enter a profile name, an HTTP or HTTPS base URL, and a model ID.',
      );
      return;
    }
    setState(() {
      saving = true;
      error = null;
    });
    try {
      await widget.save(
        ProviderSettings(
          Uri.parse(url).toString(),
          model.text.trim(),
          keyField.text.trim(),
          name: name.text.trim(),
        ),
      );
      if (mounted) Navigator.pop(context);
    } catch (e) {
      if (mounted) setState(() => error = e.toString());
    } finally {
      if (mounted) setState(() => saving = false);
    }
  }

  @override
  Widget build(BuildContext context) => PopScope(
    canPop: !saving,
    child: Scaffold(
      appBar: AppBar(
        title: Text(widget.previous == null ? 'Add model' : 'Edit model'),
      ),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 620),
          child: ListView(
            padding: const EdgeInsets.all(24),
            children: [
              TextField(
                controller: name,
                enabled: !saving,
                autofocus: true,
                decoration: const InputDecoration(labelText: 'Profile name'),
              ),
              TextField(
                controller: base,
                enabled: !saving,
                onChanged: (_) {
                  if (keyField.text == widget.previous?.key) keyField.clear();
                },
                decoration: const InputDecoration(
                  labelText: 'OpenAI-compatible base URL',
                  hintText: 'https://example.com/v1',
                ),
              ),
              TextField(
                controller: model,
                enabled: !saving,
                decoration: const InputDecoration(labelText: 'Model ID'),
              ),
              TextField(
                controller: keyField,
                enabled: !saving,
                obscureText: true,
                decoration: const InputDecoration(
                  labelText: 'API key (optional)',
                ),
              ),
              if (error != null)
                Padding(
                  padding: const EdgeInsets.only(top: 12),
                  child: Text(error!),
                ),
              const SizedBox(height: 20),
              Align(
                alignment: Alignment.centerLeft,
                child: FilledButton(
                  onPressed: saving ? null : _submit,
                  child: const Text('Save model'),
                ),
              ),
            ],
          ),
        ),
      ),
    ),
  );
}
