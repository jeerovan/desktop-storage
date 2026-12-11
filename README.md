# Desktop Storage

Desktop Storage is a Flutter app for Windows, macOS, and Debian that helps you find which folders use disk space, see what grew recently, and move selected items to Trash.

## Finding leftovers after an uninstall

Uninstalling an app can leave behind settings, caches, and downloaded files. These can be hard to spot in a disk usage view sorted by size, especially when they are spread across several small folders. The **Inactive** tab helps you find possible leftovers by showing folders whose contents have gone unchanged for months.

Open the area you want to inspect in **All**, switch to **Inactive**, and choose an age cutoff. Expand a result and look at its path and filenames for a connection to an app you removed. The same results can include archives and read-only files you still use, because reading a file can leave its modification date unchanged. Use the date to narrow your search and the contents to decide what to keep.

## Using the app

- **All** starts at the system drive root on Windows and `/` on macOS and Debian. Open a folder to inspect its contents, click a breadcrumb to return to an ancestor, or use Home to return to the root. Folder sizes appear as scans finish. Long-press an item for details.
- **Measured Size** totals the file sizes the app could read and displays them in decimal units (1 GB = 1,000,000,000 bytes). A padlock beside a size means some contents could not be measured. Select items with the circles beside their names and confirm before moving them to Trash.
- **Inactive** finds folders below the folder open in All whose newest content modification is older than 1, 3, 5 or 12 calendar months. Expand a result to inspect its contents, sort by size or oldest date, and select folders for Ask AI. In both tabs, a crossed-out trash can beside a gray folder name means you can select it for AI review. Move to Trash acts only on eligible selections. Inactive rechecks each selected folder before moving it and keeps the remaining results in place. Modified dates reflect the last scan. Use Refresh to check for other disk changes. A lock indicates that the folder or some of its contents need permission. Ask AI previews metadata for the selection or, with nothing selected, the matching folders.
- **Recent**, in the three-dot menu, shows folders with at least 100 MiB of recently modified files or measured net growth within seven days. Open a result to inspect the files behind it.
- **AI**, also in the menu, lets you configure multiple models, select one, and import or export model settings. You can ask about the current folder or analyze the overall storage distribution. Review the metadata preview before sending it to your chosen provider. Browsing and cleanup work without a model.

## Run from source

The app has been tested on Windows x64, macOS and Debian 12 x86_64 with Flutter 3.50.2. Use a Flutter SDK with Dart compatible with the constraint in [pubspec.yaml](pubspec.yaml).

**Windows** requires the Flutter Windows desktop toolchain and Visual Studio with the Desktop development with C++ workload. From PowerShell in the project directory, run

```powershell
flutter pub get
flutter run -d windows
```

Selected items go to the Windows Recycle Bin. The app skips protected locations and refuses cleanup when Windows cannot recycle the item. Saved AI credentials use Windows user-account encryption (DPAPI).

**macOS** requires Xcode with its command-line tools and the Flutter macOS desktop toolchain. Run these commands from the repository root.

```sh
flutter pub get
flutter run -d macos
```

**Debian 12** requires a graphical desktop session. Install the build dependencies, then run the app from the repository root.

```sh
sudo apt install clang cmake ninja-build pkg-config libgtk-3-dev libsecret-1-dev libstdc++-12-dev
flutter pub get
flutter run -d linux
```

Saving AI credentials on Linux requires a Secret Service provider such as GNOME Keyring.

## Build a release

| Platform | Build command | Output |
| --- | --- | --- |
| Windows x64 | `flutter build windows --release` | Keep the entire `build/windows/x64/runner/Release/` directory together and launch `desktop_storage.exe`. |
| macOS | `flutter build macos --release` | Copy `build/macos/Build/Products/Release/Desktop Storage.app` into `/Applications`. |
| Debian x86_64 | `flutter build linux --release` | Keep the entire `build/linux/x64/release/bundle/` directory together and launch `desktop_storage` inside it. |

### Build an x86_64 AppImage on Ubuntu 24.04

Install the Flutter Linux SDK and put `flutter` on your PATH. In the project checkout, run:

```sh
sudo apt update
sudo apt install clang cmake ninja-build pkg-config build-essential libgtk-3-dev \
  libsecret-1-dev librsvg2-dev dpkg-dev curl ca-certificates patchelf desktop-file-utils
./build_appimage.sh
```

The script rebuilds the release, downloads and verifies the packaging tools on first use, and writes `build/distribution/Desktop-Storage-<version>-x86_64.AppImage`. Run the executable on a graphical desktop. If FUSE is unavailable, use `./Desktop-Storage-<version>-x86_64.AppImage --appimage-extract-and-run` with the actual filename. The GTK launcher uses X11 or XWayland; saving AI credentials uses the desktop's Secret Service.

Choose the oldest distribution you intend to support as the build host and test the resulting image on each target. An Ubuntu 24.04 build can depend on newer system libraries than Debian 12 or Ubuntu 22.04 provide. [AppImage compatibility guidance](https://docs.appimage.org/reference/best-practices.html)

## Development checks

```sh
flutter analyze
flutter test
```

## License

Desktop Storage is released under the [MIT License](LICENSE).
