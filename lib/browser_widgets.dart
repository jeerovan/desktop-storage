import 'dart:async';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

ThemeData storageTheme() {
  const ink = Color(0xff242424);
  const paper = Color(0xfffafafa);
  const scheme = ColorScheme.light(
    primary: ink,
    onPrimary: Colors.white,
    secondary: Color(0xff505050),
    onSecondary: Colors.white,
    primaryContainer: Color(0xffdddddd),
    onPrimaryContainer: ink,
    secondaryContainer: Color(0xffe5e5e5),
    onSecondaryContainer: ink,
    tertiary: Color(0xff565656),
    onTertiary: Colors.white,
    surface: paper,
    onSurface: ink,
    onSurfaceVariant: Color(0xff555555),
    surfaceContainerLowest: Colors.white,
    surfaceContainerLow: Color(0xfff5f5f5),
    surfaceContainer: Color(0xffeeeeee),
    surfaceContainerHigh: Color(0xffe8e8e8),
    surfaceContainerHighest: Color(0xffdedede),
    surfaceTint: Colors.transparent,
    outline: Color(0xff737373),
    outlineVariant: Color(0xffcccccc),
    inverseSurface: ink,
    onInverseSurface: paper,
    inversePrimary: Colors.white,
    error: Color(0xff333333),
    onError: Colors.white,
    errorContainer: Color(0xffdddddd),
    onErrorContainer: ink,
  );
  return ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    scaffoldBackgroundColor: paper,
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: ink,
      selectionColor: Color(0x40444444),
      selectionHandleColor: ink,
    ),
  );
}

class Breadcrumbs extends StatelessWidget {
  const Breadcrumbs({super.key, required this.path, required this.onOpen});
  final String path;
  final ValueChanged<String>? onOpen;

  @override
  Widget build(BuildContext context) {
    final parts = p.split(path);
    final first = p.style == p.Style.windows ? 0 : 1;
    return Align(
      alignment: Alignment.centerLeft,
      child: SingleChildScrollView(
        scrollDirection: Axis.horizontal,
        reverse: true,
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            for (var i = first; i < parts.length; i++) ...[
              if (i > first) const Icon(Icons.chevron_right, size: 16),
              TextButton(
                onPressed: onOpen == null
                    ? null
                    : () => onOpen!(p.joinAll(parts.take(i + 1))),
                style: TextButton.styleFrom(
                  minimumSize: const Size(32, 36),
                  padding: const EdgeInsets.symmetric(horizontal: 6),
                ),
                child: Text(
                  parts[i],
                  style: TextStyle(
                    fontWeight: i == parts.length - 1
                        ? FontWeight.bold
                        : FontWeight.normal,
                  ),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }
}

class PendingSizeDots extends StatefulWidget {
  const PendingSizeDots({super.key});

  @override
  State<PendingSizeDots> createState() => _PendingSizeDotsState();
}

class _PendingSizeDotsState extends State<PendingSizeDots> {
  Timer? timer;
  int visibleDots = 0;

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    if (MediaQuery.disableAnimationsOf(context) ||
        !TickerMode.valuesOf(context).enabled) {
      timer?.cancel();
      timer = null;
      visibleDots = 0;
    } else {
      timer ??= Timer.periodic(const Duration(milliseconds: 500), (_) {
        setState(() => visibleDots = (visibleDots + 1) % 4);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return Semantics(
      label: 'Folder size pending',
      excludeSemantics: true,
      child: MediaQuery.disableAnimationsOf(context)
          ? const Text('...')
          : Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                for (var i = 0; i < 3; i++)
                  AnimatedOpacity(
                    opacity: i < visibleDots ? 1 : 0,
                    duration: const Duration(milliseconds: 200),
                    curve: Curves.easeInOut,
                    child: const Text('.'),
                  ),
              ],
            ),
    );
  }

  @override
  void dispose() {
    timer?.cancel();
    super.dispose();
  }
}

class EntryName extends StatelessWidget {
  const EntryName(
    this.name, {
    super.key,
    this.trashUnavailable = false,
    this.muted = false,
  });
  final String name;
  final bool trashUnavailable, muted;

  @override
  Widget build(BuildContext context) {
    final scheme = Theme.of(context).colorScheme;
    final label = Text(
      name,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      style: TextStyle(
        color: trashUnavailable || muted ? scheme.onSurfaceVariant : null,
      ),
    );
    if (!trashUnavailable) return label;
    return Row(
      children: [
        Flexible(child: label),
        const SizedBox(width: 4),
        Tooltip(
          message: 'Cannot move to Trash',
          child: Stack(
            alignment: Alignment.center,
            children: [
              Icon(
                Icons.delete_outline,
                size: 16,
                color: scheme.onSurfaceVariant,
              ),
              Transform.rotate(
                angle: 0.78,
                child: Container(
                  width: 17,
                  height: 3,
                  decoration: BoxDecoration(
                    color: scheme.onSurfaceVariant,
                    border: Border.symmetric(
                      horizontal: BorderSide(
                        color: scheme.surface,
                        width: 0.75,
                      ),
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}

class SelectionCount extends StatelessWidget {
  const SelectionCount({super.key, required this.count, required this.onClear});
  final int count;
  final VoidCallback? onClear;

  @override
  Widget build(BuildContext context) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      Text('$count selected'),
      IconButton(
        tooltip: 'Clear selection',
        onPressed: onClear,
        visualDensity: VisualDensity.compact,
        icon: const Icon(Icons.close, size: 18),
      ),
    ],
  );
}

class SelectionRing extends StatelessWidget {
  const SelectionRing({
    super.key,
    required this.name,
    required this.selected,
    required this.onPressed,
  });
  final String name;
  final bool selected;
  final VoidCallback? onPressed;

  @override
  Widget build(BuildContext context) {
    final ink = onPressed == null
        ? Theme.of(context).disabledColor
        : Theme.of(context).colorScheme.onSurface;
    return Semantics(
      checked: selected,
      label: 'Select $name',
      child: IconButton(
        onPressed: onPressed,
        padding: EdgeInsets.zero,
        constraints: const BoxConstraints.tightFor(width: 36, height: 36),
        icon: Container(
          width: 18,
          height: 18,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            shape: BoxShape.circle,
            border: Border.all(color: ink, width: 1.5),
          ),
          child: selected
              ? Container(
                  width: 10,
                  height: 10,
                  decoration: BoxDecoration(shape: BoxShape.circle, color: ink),
                )
              : null,
        ),
      ),
    );
  }
}

class StorageGuide extends StatelessWidget {
  const StorageGuide({super.key});
  @override
  Widget build(BuildContext context) {
    const sections = [
      (
        'Browsing storage',
        'Home opens the system drive root. Click a folder or mounted volume to open it. Click any part of the breadcrumb to revisit that directory. Refresh reads the current directory again.',
      ),
      (
        'Recent storage activity',
        'Recent scans the selected location for files modified in the past seven days, using allocated space on disk. File groups are assigned once. App and service labels are inferred from folder names. Review unfamiliar data with its owner. The scan skips links, other volumes and locked areas. To include a protected folder, first open it in the browser. A private daily snapshot lets later scans compare growth over matching coverage.',
      ),
      (
        'Reading sizes',
        'Rows are sorted by logical size, largest first. Every folder waiting for a size shows one, two, then three dots fading into its size column. The dots fade out together before the sequence repeats. The dots stop for each folder as its result arrives. With reduced motion, three dots stay visible until its size arrives. Measurements are reused while the app is open. Moving an item to Trash updates its ancestor folders. Use Refresh to check for changes made outside the app. A lock in place of a size means you can open the folder to request access. A lock beside a measured size means the folder opens normally and some items inside need access. Measured Size adds up the logical sizes measured in this directory. Storage sizes use decimal units (1 GB = 1,000,000,000 bytes). “At least” means some contents are still unmeasured. Available space is the free space on the volume.',
      ),
      (
        'Gray folders and item details',
        'A lock in the size column marks a folder that needs access. Open it to request permission. A partially measured folder appears gray. Its size includes the files the scanner could read. Press and hold a row to see its details and any scan error. Links and other mounted filesystems are excluded from folder totals.',
      ),
      (
        'Selecting and moving items to Trash',
        'Click a ring to select an item. A filled center marks a selection. Move to Trash uses the system trash, where you can restore the item. A crossed-out trash can beside a gray folder name means you can select it for Ask AI. Only eligible selections appear in the Trash action. Moving an item to Trash may leave available space unchanged.',
      ),
      (
        'Inactive folders',
        'Inactive scans below the folder open in All. Choose 1, 3, 5 or 12 calendar months. A folder qualifies when its newest content modification is older than the cutoff. Links are not followed, and empty, zero-byte or partially scanned folders are excluded. Expand a folder to explore its contents. Sort by size or oldest modification, select folders with the rings, and confirm Move to Trash. Ask AI previews metadata about the selection or the matching folders. An old modification date does not show when a file was last used.',
      ),
      (
        'Asking AI',
        'Choose AI from the three-dot menu to add and select named models or analyze measured storage across folders. Review the destination and size distribution before sending an analysis. Ask AI previews the current path and the entries you selected. With nothing selected it previews the directory listing. File contents stay on this device. Suggestions are advisory. You choose which items to move to Trash.',
      ),
    ];
    return Scaffold(
      appBar: AppBar(title: const Text('Guide')),
      body: Align(
        alignment: Alignment.topCenter,
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 720),
          child: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 24, vertical: 16),
            children: [
              for (final (title, body) in sections) ...[
                Text(
                  title,
                  style: Theme.of(context).textTheme.titleMedium?.copyWith(
                    fontWeight: FontWeight.bold,
                  ),
                ),
                const SizedBox(height: 4),
                Text(body),
                const SizedBox(height: 20),
              ],
            ],
          ),
        ),
      ),
    );
  }
}
