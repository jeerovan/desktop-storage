#include <fcntl.h>
#include <io.h>

#include <algorithm>
#include <cstdint>
#include <iostream>
#include <map>
#include <set>
#include <vector>

#include "storage_windows.h"

static string utf8(const wstring& text) {
  if (text.empty()) return {};
  int n = WideCharToMultiByte(CP_UTF8, WC_ERR_INVALID_CHARS, text.data(),
                              static_cast<int>(text.size()), nullptr, 0,
                              nullptr, nullptr);
  if (!n) throw WinFailure("Invalid Unicode path");
  string bytes(n, 0);
  WideCharToMultiByte(CP_UTF8, 0, text.data(), static_cast<int>(text.size()),
                      bytes.data(), n, nullptr, nullptr);
  return bytes;
}
static void field(const string& s) { std::cout << s << '\0'; }
static void number(uint64_t n) { field(std::to_string(n)); }
static uint64_t pair64(DWORD hi, DWORD lo) { return (uint64_t(hi) << 32) | lo; }
FileHandle openItem(const fs::path& path, DWORD access, bool allowMove,
                    bool followMount) {
  auto h = fileHandle(CreateFileW(
      path.c_str(), access,
      FILE_SHARE_READ | FILE_SHARE_WRITE | (allowMove ? FILE_SHARE_DELETE : 0),
      nullptr, OPEN_EXISTING,
      FILE_FLAG_BACKUP_SEMANTICS |
          (followMount ? 0 : FILE_FLAG_OPEN_REPARSE_POINT),
      nullptr));
  if (!h) throw WinFailure("Cannot access this item");
  return h;
}
Item inspect(HANDLE file) {
  BY_HANDLE_FILE_INFORMATION info{};
  FILE_STANDARD_INFO size{};
  if (!GetFileInformationByHandle(file, &info) ||
      !GetFileInformationByHandleEx(file, FileStandardInfo, &size,
                                    sizeof(size)))
    throw WinFailure("Cannot read item metadata");
  return {info.dwFileAttributes,
          info.nNumberOfLinks,
          std::to_string(info.dwVolumeSerialNumber),
          std::to_string(pair64(info.nFileIndexHigh, info.nFileIndexLow)),
          static_cast<uint64_t>(size.EndOfFile.QuadPart),
          static_cast<uint64_t>(size.AllocationSize.QuadPart),
          static_cast<long long>(pair64(info.ftLastWriteTime.dwHighDateTime,
                                        info.ftLastWriteTime.dwLowDateTime) /
                                 10000000) -
              11644473600LL};
}
static bool denied(DWORD error) {
  return error == ERROR_ACCESS_DENIED || error == ERROR_PRIVILEGE_NOT_HELD ||
         error == ERROR_SHARING_VIOLATION;
}
static std::vector<fs::path> drives() {
  wchar_t buffer[512];
  DWORD len = GetLogicalDriveStringsW(512, buffer);
  if (!len || len >= 512) throw WinFailure("Cannot enumerate drives");
  std::vector<fs::path> result;
  for (const wchar_t* p = buffer; *p; p += wcslen(p) + 1)
    result.emplace_back(p);
  return result;
}
// A directory junction and a mounted volume share a reparse tag. Use the
// mount manager's volume paths to identify actual mounted filesystems.
const std::vector<fs::path>& volumeFolders() {
  static const auto folders = [] {
    std::vector<fs::path> result;
    wchar_t volume[MAX_PATH];
    HANDLE search = FindFirstVolumeW(volume, MAX_PATH);
    if (search == INVALID_HANDLE_VALUE)
      throw WinFailure("Cannot enumerate volumes");
    struct End {
      HANDLE h;
      ~End() { FindVolumeClose(h); }
    } end{search};
    do {
      DWORD size = 0;
      GetVolumePathNamesForVolumeNameW(volume, nullptr, 0, &size);
      std::vector<wchar_t> paths(size);
      if (size &&
          GetVolumePathNamesForVolumeNameW(volume, paths.data(), size, &size)) {
        for (auto name = paths.data(); *name; name += wcslen(name) + 1) {
          fs::path path(name);
          if (path != path.root_path()) result.push_back(path.parent_path());
        }
      }
    } while (FindNextVolumeW(search, volume, MAX_PATH));
    if (GetLastError() != ERROR_NO_MORE_FILES)
      throw WinFailure("Volume enumeration interrupted");
    return result;
  }();
  return folders;
}
static bool isVolumeFolder(const fs::path& path) {
  const auto& folders = volumeFolders();
  return std::any_of(folders.begin(), folders.end(),
                     [&](const fs::path& mount) {
                       return !_wcsicmp(path.c_str(), mount.c_str());
                     });
}
template <class Visitor>
static void children(const fs::path& path, Visitor visit) {
  WIN32_FIND_DATAW data{};
  HANDLE search = FindFirstFileExW((path / L"*").c_str(), FindExInfoBasic,
                                   &data, FindExSearchNameMatch, nullptr,
                                   FIND_FIRST_EX_LARGE_FETCH);
  if (search == INVALID_HANDLE_VALUE) {
    if (GetLastError() == ERROR_FILE_NOT_FOUND) return;
    throw WinFailure("Cannot list directory");
  }
  struct CloseSearch {
    HANDLE handle;
    ~CloseSearch() { FindClose(handle); }
  } close{search};
  do {
    if (wcscmp(data.cFileName, L".") && wcscmp(data.cFileName, L".."))
      visit(data);
  } while (FindNextFileW(search, &data));
  if (GetLastError() != ERROR_NO_MORE_FILES)
    throw WinFailure("Directory listing interrupted");
}
static void list(const fs::path& path, bool followMount, const wchar_t* volumeId, const wchar_t* fileId) {
  const bool dated = volumeId != nullptr;
  auto parent = openItem(path, FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES,
                         false, followMount);
  const auto identity = inspect(parent.get());
  if (dated && (identity.volume != utf8(volumeId) || identity.id != utf8(fileId)))
    throw std::runtime_error("Folder changed before expansion");
  if (identity.reparse())
    throw std::runtime_error("Link targets are excluded");
  children(path, [&](const WIN32_FIND_DATAW& data) {
    auto child = path / data.cFileName;
    string kind, volume, id, modified;
    uint64_t size = 0, allocated = 0;
    bool eligible = false;
    try {
      auto h = openItem(child);
      auto item = inspect(h.get());
      kind = item.reparse() ? "link" : item.directory() ? "folder" : "file";
      if (item.reparse() && item.directory() && isVolumeFolder(child))
        kind = "locked-mount";
      if (kind == "folder") {
        try {
          openItem(child, FILE_LIST_DIRECTORY);
        } catch (const WinFailure& e) {
          kind = denied(e.code) ? "locked-folder" : "unavailable";
        }
      }
      volume = item.volume;
      id = item.id;
      if (dated) modified = std::to_string(item.modified);
      size = item.logical;
      allocated = item.allocated;
      eligible = kind != "locked-folder" && kind != "unavailable" &&
                 canRecycle(child, h.get(), item);
    } catch (const WinFailure& e) {
      kind =
          denied(e.code) && (data.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)
              ? "locked-folder"
              : "unavailable";
    }
    field(utf8(data.cFileName));
    field(kind);
    field(volume);
    field(id);
    number(size);
    number(allocated);
    field(eligible ? "yes" : "no");
    if (dated) field(modified);
  });
  if (path == path.root_path()) {
    for (const auto& drive : drives()) {
      if (!_wcsicmp(drive.c_str(), path.c_str())) continue;
      field(utf8(drive));
      field("locked-mount");
      field("");
      field("");
      number(0);
      number(0);
      field("no");
      if (dated) field("");
    }
  }
}
struct Total {
  uint64_t logical = 0, allocated = 0;
  string issue;
  bool locked = false, containsLocked = false;
  long long latestContent = INT64_MIN;
  void skip(string reason, bool access) {
    if (issue.empty()) issue = std::move(reason);
    containsLocked |= access;
  }
};
struct Cached {
  string volume, id;
  Total total;
};
class Walker {
 public:
  bool stream = false;
  bool entered = false;
  long long now = 0, inactiveBefore = 0;
  uint64_t coverage = 0, skipped = 0;
  std::map<string, Cached> cache;
  std::set<string> counted;
  void readCache() {
    string path, f[6];
    while (std::getline(std::cin, path, '\0')) {
      for (auto& s : f)
        if (!std::getline(std::cin, s, '\0'))
          throw std::runtime_error("Incomplete size cache");
      cache[path] = {f[0],
                     f[1],
                     {std::stoull(f[2]), std::stoull(f[3]), f[4], f[5] == "1",
                      f[5] == "3"}};
    }
  }
  void gap(const fs::path& path, bool boundary) {
    if (!now) return;
    uint64_t hash = boundary ? 1 : 2;
    for (unsigned char byte : utf8(path))
      hash = (hash ^ byte) * 1099511628211ULL;
    coverage += hash;
    if (!boundary) ++skipped;
  }
  Total walk(const fs::path& path, const Item& item, bool followMount = false) {
    const string name = utf8(path);
    auto cached = cache.find(name);
    if (cached != cache.end() && item.volume == cached->second.volume &&
        item.id == cached->second.id)
      return cached->second.total;
    Total total;
    uint64_t direct = 0, modified = 0, files = 0;
    long long latest = 0;
    bool eligible = false;
    try {
      auto dir = openItem(path, FILE_LIST_DIRECTORY | FILE_READ_ATTRIBUTES,
                          false, followMount);
      auto current = inspect(dir.get());
      if (current.reparse() || current.volume != item.volume ||
          current.id != item.id)
        throw WinFailure("Folder changed during scan", ERROR_FILE_INVALID);
      entered = true;
      eligible = !now && !inactiveBefore && canRecycle(path, dir.get(), current);
      children(path, [&](const WIN32_FIND_DATAW& data) {
        auto child = path / data.cFileName;
        if (data.dwFileAttributes & FILE_ATTRIBUTE_REPARSE_POINT) {
          if (inactiveBefore) {
            total.latestContent = std::max(total.latestContent,
                static_cast<long long>(pair64(data.ftLastWriteTime.dwHighDateTime,
                                             data.ftLastWriteTime.dwLowDateTime) / 10000000) - 11644473600LL);
            if (isVolumeFolder(child)) total.skip("Contains a mount", false);
          }
          gap(child, true);
          return;
        }
        try {
          auto h = openItem(child);
          auto entry = inspect(h.get());
          if (entry.reparse() || entry.volume != item.volume) {
            if (inactiveBefore) total.skip("Volume or entry changed", false);
            gap(child, true);
            return;
          }
          if (inactiveBefore) total.latestContent = std::max(total.latestContent, entry.modified);
          if (entry.directory()) {
            Total part = walk(child, entry);
            total.latestContent = std::max(total.latestContent, part.latestContent);
            total.logical += part.logical;
            total.allocated += part.allocated;
            if (!part.issue.empty())
              total.skip(part.issue, part.locked || part.containsLocked);
          } else {
            total.logical += entry.logical;
            total.allocated += entry.allocated;
            if (now && (entry.links <= 1 || counted.insert(entry.id).second)) {
              direct += entry.allocated;
              ++files;
              if (entry.allocated && entry.modified >= now - 7 * 86400 &&
                  entry.modified <= now) {
                modified += entry.allocated;
                latest = std::max(latest, entry.modified);
              }
            }
          }
        } catch (const WinFailure& e) {
          total.skip(e.what(), denied(e.code));
          gap(child, false);
        }
      });
      if (inactiveBefore && total.logical && total.issue.empty() && total.latestContent < inactiveBefore) {
        field(name); field(item.volume); field(item.id); number(total.logical);
        field(std::to_string(total.latestContent));
        field(canRecycle(path, dir.get(), current) ? "yes" : "no");
      }
    } catch (const WinFailure& e) {
      total.locked = denied(e.code);
      total.skip(e.what(), false);
      gap(path, false);
    }
    if (now && files) {
      field(name);
      number(direct);
      number(modified);
      number(latest);
      number(files);
    }
    if (stream) {
      field(name);
      field(item.volume);
      field(item.id);
      number(total.logical);
      number(total.allocated);
      field(total.issue);
      field(total.locked                                       ? "1"
            : total.containsLocked                             ? "3"
            : eligible && total.logical && total.issue.empty() ? "2"
                                                               : "0");
    }
    return total;
  }
};

int wmain(int argc, wchar_t** argv) {
  _setmode(_fileno(stdin), _O_BINARY);
  _setmode(_fileno(stdout), _O_BINARY);
  SetErrorMode(SEM_FAILCRITICALERRORS | SEM_NOOPENFILEERRORBOX);
  try {
    if (argc < 2) throw std::runtime_error("Missing operation");
    wstring op = argv[1];
    if (op == L"provider-read" || op == L"provider-save") {
      profiles(op == L"provider-save");
      return 0;
    }
    if (op == L"volumes") {
      for (auto& p : drives()) field(utf8(p));
      return 0;
    }
    if (argc < 3) throw std::runtime_error("Missing path");
    fs::path path(argv[2]);
    if (!path.is_absolute() || path != path.lexically_normal() ||
        path.native().rfind(L"\\\\?", 0) == 0 ||
        path.native().rfind(L"\\\\.", 0) == 0)
      throw std::runtime_error("Expected a normalized absolute path");
    bool followMount = false;
    const bool listing = op == L"list" || op == L"list-dated";
    const bool dated = op == L"list-dated";
    if (dated && argc < 5) throw std::runtime_error("Missing folder identity");
    if ((listing || op == L"recent" || op == L"inactive") && isVolumeFolder(path)) {
      const int first = dated ? 5 : listing ? 3 : 4;
      for (int i = first; i < argc; ++i)
        if (!_wcsicmp(argv[i], path.c_str())) followMount = true;
      if (!followMount)
        throw WinFailure("Open the mounted volume to allow access",
                         ERROR_ACCESS_DENIED);
    }
    if (listing) {
      list(path, followMount, dated ? argv[3] : nullptr, dated ? argv[4] : nullptr);
      return 0;
    }
    if (op == L"space") {
      ULARGE_INTEGER space{};
      if (!GetDiskFreeSpaceExW(path.c_str(), &space, nullptr, nullptr))
        throw WinFailure("Cannot read free space");
      number(space.QuadPart);
      return 0;
    }
    auto handle = openItem(path, FILE_READ_ATTRIBUTES, true, followMount);
    auto item = inspect(handle.get());
    Walker walker;
    if (op == L"inactive" && argc >= 4) {
      walker.inactiveBefore = std::stoll(argv[3]);
      if (walker.inactiveBefore <= 0 || !item.directory() || item.reparse())
        throw std::runtime_error("Invalid inactivity scan");
      auto total = walker.walk(path, item, followMount);
      if (total.locked) return 77;
      if (!walker.entered) throw std::runtime_error(total.issue);
      field(""); field(""); field(""); number(0); number(0);
      field(total.issue.empty() ? "complete" : "partial");
      return 0;
    }
    if (op == L"recent" && argc >= 4) {
      walker.now = std::stoll(argv[3]);
      if (walker.now <= 0 || !item.directory() || item.reparse())
        throw std::runtime_error("Invalid recent scan");
      auto total = walker.walk(path, item, followMount);
      if (total.locked) return 77;
      if (!walker.entered) throw std::runtime_error(total.issue);
      field("");
      field(item.volume);
      field(item.id);
      number(walker.coverage);
      number(walker.skipped);
      return 0;
    }
    if (argc < 5 || item.volume != utf8(argv[3]) || item.id != utf8(argv[4]))
      throw std::runtime_error("Entry was replaced or its identity is missing");
    if (op == L"trash") {
      recycle(path, item);
      return 0;
    }
    if ((op != L"scan" && op != L"size") || !item.directory() || item.reparse())
      throw std::runtime_error("Unsupported operation or directory");
    walker.stream = op == L"scan";
    if (walker.stream) walker.readCache();
    auto result = walker.walk(path, item);
    if (!walker.stream) {
      number(result.logical);
      number(result.allocated);
      field(result.issue);
    }
    return 0;
  } catch (const WinFailure& e) {
    std::cerr << e.what() << " (" << e.code << ")";
    return denied(e.code) ? 77 : 1;
  } catch (const std::exception& e) {
    std::cerr << e.what();
    return 1;
  }
}
