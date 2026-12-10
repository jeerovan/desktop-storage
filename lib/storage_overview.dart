import 'dart:convert';
import 'package:path/path.dart' as p;
import 'filesystem.dart';
import 'size_cache.dart';

class StorageOverview {
  const StorageOverview(this.metadata, this.candidates, this.hasData);
  final String metadata;
  // The provider sees item IDs. Full paths are used only for local results.
  final Map<String, String> candidates;
  final bool hasData;
}

class _Listing {
  _Listing(this.files, this.bytesByDevice, this.mounts);
  final List<StorageEntry> files;
  final Map<String, int> bytesByDevice;
  final List<String> mounts;
}

typedef _Example = ({String path, int bytes, String kind});

class StorageIndex {
  final _listings = <String, _Listing>{};
  static const exampleLimit = 12;

  void remember(String directory, List<StorageEntry> rows) {
    final files = rows.where((e) => e.kind == 'file');
    final bytesByDevice = <String, int>{};
    for (final file in files) {
      bytesByDevice.update(
        file.device,
        (v) => v + (file.bytes ?? 0),
        ifAbsent: () => file.bytes ?? 0,
      );
    }
    // The browser already sorts listings by size.
    _listings[directory] = _Listing(
      files
          .where((e) => e.eligible && !e.requiresAccess)
          .take(exampleLimit)
          .toList(),
      bytesByDevice,
      [
        for (final row in rows)
          if (row.kind == 'mount') row.path,
      ],
    );
  }

  void invalidate(String path) {
    _listings.removeWhere(
      (dir, _) =>
          dir == path || p.isWithin(path, dir) || dir == p.dirname(path),
    );
  }

  StorageOverview snapshot(SizeCache cache) {
    final areas = <String, int>{};
    final covered = <String, String>{};
    final mounts = {for (final list in _listings.values) ...list.mounts};
    final folders = <_Example>[], files = <_Example>[];
    var measured = 0, partial = 0;
    void rank(List<_Example> items, _Example next) {
      if (next.bytes <= 0 ||
          items.length == exampleLimit && next.bytes <= items.last.bytes) {
        return;
      }
      final i = items.indexWhere((e) => e.bytes < next.bytes);
      items.insert(i < 0 ? items.length : i, next);
      if (items.length > exampleLimit) items.removeLast();
    }

    String area(String path) =>
        p.split(path).skip(1).firstOrNull ?? 'Root files';
    void addBytes(String group, int bytes) =>
        areas.update(group, (v) => v + bytes, ifAbsent: () => bytes);

    cache.visitMeasurements(mounts, (path, size, independent) {
      measured++;
      if (independent) {
        covered[path] = size.device;
        addBytes(area(path), size.bytes);
        if (size.issue != null) partial++;
      }
      if (size.reviewable && size.issue == null) {
        rank(folders, (path: path, bytes: size.bytes, kind: 'folder'));
      }
    });
    bool counted(String dir, String device) {
      for (var path = dir; ; path = p.dirname(path)) {
        if (covered.containsKey(path)) return covered[path] == device;
        if (mounts.contains(path) || p.dirname(path) == path) return false;
      }
    }

    for (final item in _listings.entries) {
      for (final device in item.value.bytesByDevice.entries) {
        if (!counted(item.key, device.key)) {
          addBytes(area(item.key), device.value);
        }
      }
      for (final file in item.value.files) {
        rank(files, (path: file.path, bytes: file.bytes ?? 0, kind: 'file'));
      }
    }
    final groups = areas.entries.toList()
      ..sort((a, b) => b.value.compareTo(a.value));
    final candidates = <String, String>{};
    final examples = <Map<String, Object>>[];
    for (final e in [...folders, ...files]) {
      final id = 'item-${candidates.length + 1}';
      candidates[id] = e.path;
      examples.add({
        'id': id,
        'name': p.basename(e.path),
        'area': area(e.kind == 'file' ? p.dirname(e.path) : e.path),
        'type': e.kind,
        'logicalBytes': e.bytes,
      });
    }
    return StorageOverview(
      const JsonEncoder.withIndent('  ').convert({
        'scope':
            'Measured areas this session, grouped by top-level directory. Sizes are logical bytes. Aliases may overlap. File examples come from browsed listings. Examples are included in area and parent sizes.',
        'measuredFolders': measured,
        'partiallyMeasuredGroups': partial,
        'areas': [
          for (final g in groups.take(32))
            {'name': g.key, 'logicalBytes': g.value},
        ],
        'omittedAreas': groups.length > 32 ? groups.length - 32 : 0,
        'reviewExamples': examples,
      }),
      candidates,
      groups.isNotEmpty,
    );
  }
}
