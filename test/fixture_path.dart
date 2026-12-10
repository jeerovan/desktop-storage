import 'dart:io';
import 'package:path/path.dart' as p;

/// Give the same synthetic directory tree native roots and separators on each OS.
String fixturePath(String path) => Platform.isWindows
    ? p.windows.joinAll([r'C:\', ...p.posix.split(path).skip(1)])
    : path;
