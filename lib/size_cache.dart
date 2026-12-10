import 'package:path/path.dart' as p;

typedef FolderSize = ({
  String device,
  String inode,
  int bytes,
  int allocated,
  String? issue,
  bool denied,
  bool containsLockedItems,
  bool reviewable,
});

class _Branch {
  FolderSize? size;
  final children = <String, _Branch>{};
}

/// Measurements live for one browser session. Index by path components so an
/// edit in /a/b leaves /a/backup and its entire measured subtree intact.
class SizeCache {
  final _root = _Branch();
  _Branch? _find(String path) {
    _Branch? branch = _root;
    for (final part in p.split(path)) {
      branch = branch?.children[part];
      if (branch == null) break;
    }
    return branch;
  }

  FolderSize? lookup(String path, String device, String inode) {
    final size = _find(path)?.size;
    return size?.device == device && size?.inode == inode ? size : null;
  }

  void put(String path, FolderSize size) {
    var branch = _root;
    for (final part in p.split(path)) {
      branch = branch.children.putIfAbsent(part, _Branch.new);
    }
    branch.size = size;
  }

  Iterable<(String, FolderSize)> descendants(String path) sync* {
    final branch = _find(path);
    if (branch != null) yield* _frontier(path, branch);
  }

  Iterable<(String, FolderSize)> _frontier(String path, _Branch parent) sync* {
    for (final child in parent.children.entries) {
      final subpath = p.join(path, child.key);
      final size = child.value.size;
      if (size != null) {
        yield (subpath, size);
      } else {
        yield* _frontier(subpath, child.value);
      }
    }
  }

  /// A measured ancestor already includes same-volume children, but stops at mounts.
  void visitMeasurements(
    Set<String> mounts,
    void Function(String, FolderSize, bool) visit,
  ) {
    void walk(String path, _Branch branch, String? coveredDevice) {
      if (mounts.contains(path)) coveredDevice = null;
      final size = branch.size;
      if (size != null && !size.denied) {
        visit(path, size, coveredDevice != size.device);
        coveredDevice = size.device;
      }
      for (final child in branch.children.entries) {
        walk(p.join(path, child.key), child.value, coveredDevice);
      }
    }

    for (final entry in _root.children.entries) {
      walk(entry.key, entry.value, null);
    }
  }

  void invalidate(String path, {FolderSize? removed}) {
    final parts = p.split(path);
    var branch = _root;
    for (final part in parts.take(parts.length - 1)) {
      final next = branch.children[part];
      if (next == null) return;
      final old = next.size;
      if (old != null && removed != null && old.device != removed.device) {
        // A mounted filesystem contributes no bytes to this ancestor.
        branch = next;
        continue;
      }
      if (old != null &&
          removed != null &&
          old.issue == null &&
          old.bytes >= removed.bytes &&
          old.allocated >= removed.allocated) {
        next.size = (
          device: old.device,
          inode: old.inode,
          bytes: old.bytes - removed.bytes,
          allocated: old.allocated - removed.allocated,
          issue: null,
          denied: false,
          containsLockedItems: false,
          reviewable: old.reviewable,
        );
      } else {
        next.size = null;
      }
      branch = next;
    }
    branch.children.remove(parts.last);
  }
}
