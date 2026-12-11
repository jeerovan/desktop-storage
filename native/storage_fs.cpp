// A short-lived, unprivileged worker. NUL framing preserves tabs and newlines in names.
#include <algorithm>
#include <cstdint>
#include <cerrno>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <dirent.h>

#include <fcntl.h>
#include <iostream>
#include <map>
#include <memory>
#include <set>
#include <string>
#include <sys/stat.h>
#include <sys/statvfs.h>
#include <unistd.h>
#ifdef __APPLE__
#import <Foundation/Foundation.h>
#include <sys/mount.h>
#else
#include <gio/gio.h>
#include <mntent.h>
#endif

using std::string;
static void field(const string& value) { std::cout << value << '\0'; }
static int fail(const string& message) { std::cerr << message; return 1; }

#include "provider_store.h"

static std::map<string, bool> mounts() {
  std::map<string, bool> result;
#ifdef __APPLE__
  struct statfs* entries;
  int count = getmntinfo(&entries, MNT_NOWAIT);
  for (int i = 0; i < count; ++i) {
    string path(entries[i].f_mntonname);
    result[path] = path == "/" || path == "/System/Volumes/Data" || path.find("/Volumes/") == 0;
  }
#else
  FILE* input = setmntent("/proc/self/mounts", "r");
  if (input) {
    while (mntent* entry = getmntent(input)) {
      string path(entry->mnt_dir);
      string source(entry->mnt_fsname);
      string type(entry->mnt_type);
      result[path] = path == "/" || source.front() == '/' || type == "nfs" ||
                     type == "nfs4" || type == "cifs" || path.find("/media/") == 0 ||
                     path.find("/mnt/") == 0 || path.find("/run/media/") == 0;
    }
    endmntent(input);
  }
#endif
  return result;
}

static bool within(const string& path, const string& base) {
  return path == base || path.compare(0, base.size() + 1, base + "/") == 0;
}

static bool protectedPath(const string& path, const std::map<string, bool>& volumes) {
  if (volumes.count(path) || path == "/" || path.empty()) return true;
  for (const auto& mount : volumes) {
    if (within(mount.first, path)) return true;
  }
  static const std::set<string> system = {
    "/bin","/boot","/dev","/etc","/lib","/lib64","/proc","/root","/run","/sbin",
    "/sys","/usr","/var","/opt","/System","/Library","/Applications","/private",
    "/snap","/nix","/cores","/lost+found"
  };
  // On APFS, user data has a second path below the Data volume.
  const string data = "/System/Volumes/Data";
  string effective = within(path, data) ? path.substr(data.size()) : path;
  if (effective == "/home" || effective == "/Users" || effective == "/Volumes" ||
      effective == "/media" || effective == "/mnt") return true;
  const char* home = getenv("HOME");
  if (home && (effective == home || within(effective, string(home) + "/.Trash") ||
               within(effective, string(home) + "/.local/share/Trash"))) return true;
  if (effective.find("/.Trashes/") != string::npos || effective.find("/.Trash-") != string::npos) return true;
  for (const auto& root : system) if (within(effective, root)) return true;
  return false;
}

static string kind(mode_t mode) {
  if (S_ISREG(mode)) return "file";
  if (S_ISDIR(mode)) return "folder";
  if (S_ISLNK(mode)) return "link";
  return "special";
}

#include "folder_scan.h"

static int list(const string& path, const std::map<string, bool>& volumes, const std::set<string>& grants,
                const char* expectedDevice, const char* expectedInode) {
  const bool dated = expectedDevice != nullptr;
  int fd = open(path.c_str(), O_DIRECTORY | O_RDONLY | O_CLOEXEC | (dated ? O_NOFOLLOW : 0));
  DIR* dir = fd < 0 ? nullptr : fdopendir(fd);
  if (fd >= 0 && !dir) { int saved = errno; close(fd); errno = saved; }
  if (!dir) { int error=errno; fail(strerror(error)); return error==EPERM || error==EACCES ? 77 : 1; }
  struct stat parent {};
  if (fstat(dirfd(dir), &parent)) { closedir(dir); return fail("Unable to identify directory"); }
  if (dated && (std::to_string(parent.st_dev) != expectedDevice || std::to_string(parent.st_ino) != expectedInode)) {
    closedir(dir); return fail("Folder changed before expansion");
  }
  int error = 0;
  for (;;) {
    errno = 0;
    dirent* entry = readdir(dir);
    if (!entry) { error = errno; break; }
    string name(entry->d_name);
    if (name == "." || name == "..") continue;
    string child = (path == "/" ? "" : path) + "/" + name;
    if ((entry->d_type == DT_DIR || entry->d_type == DT_UNKNOWN) &&
        privacyBoundary(child,volumes) && !grants.count(child)) {
      field(name); field(volumes.count(child) ? "locked-mount" : "locked-folder");
      field("0"); field(std::to_string(entry->d_ino)); field("0"); field("0"); field("no");
      if (dated) field("");
      continue;
    }
    struct stat st {};
    bool valid = fstatat(dirfd(dir), name.c_str(), &st, AT_SYMLINK_NOFOLLOW) == 0;
    bool boundary = valid && (volumes.count(child) || st.st_dev != parent.st_dev);
    bool denied = !valid && (errno == EPERM || errno == EACCES) && entry->d_type == DT_DIR;
    if (valid && S_ISDIR(st.st_mode) && faccessat(dirfd(dir), name.c_str(), R_OK | X_OK, 0) != 0)
      denied = errno == EPERM || errno == EACCES;
    field(name);
    field(denied ? (boundary ? "locked-mount" : "locked-folder") :
          !valid ? "unavailable" : boundary && S_ISDIR(st.st_mode) ? "mount" : kind(st.st_mode));
    field(std::to_string(st.st_dev)); field(std::to_string(st.st_ino));
    field(std::to_string(st.st_size)); field(std::to_string(st.st_blocks * 512LL));
    field(valid && !denied && !boundary && !protectedPath(child, volumes) && kind(st.st_mode) != "special" ? "yes" : "no");
    if (dated) field(valid ? std::to_string(st.st_mtime) : "");
  }
  closedir(dir);
  if (!error) return 0;
  fail(strerror(error));
  return error == EACCES || error == EPERM ? 77 : 1;
}

static int trash(const string& path) {
#ifdef __APPLE__
  @autoreleasepool {
    NSURL* url = [NSURL fileURLWithFileSystemRepresentation:path.c_str() isDirectory:NO relativeToURL:nil];
    NSError* error = nil;
    if (![[NSFileManager defaultManager] trashItemAtURL:url resultingItemURL:nil error:&error])
      return fail(error.localizedDescription.UTF8String);
  }
#else
  GFile* file = g_file_new_for_path(path.c_str());
  GError* error = nullptr;
  bool success = g_file_trash(file, nullptr, &error);
  g_object_unref(file);
  if (!success) {
    string message(error->message); g_error_free(error); return fail(message);
  }
#endif
  return 0;
}

int main(int argc, char** argv) {
  if (argc < 2) return fail("Missing operation");
  string operation(argv[1]);
  if (operation == "provider-read" || operation == "provider-save") return providerStore(operation == "provider-save");
  auto volumes = mounts();
  if (!volumes.count("/")) return fail("Unable to read mounted filesystems");
  if (operation == "volumes") {
    for (const auto& volume : volumes) if (volume.second) field(volume.first);
    return 0;
  }
  if (argc < 3 || argv[2][0] != '/') return fail("Expected an absolute path");
  string path(argv[2]);
  std::set<string> grants;
  bool listing = operation == "list" || operation == "list-dated";
  if (listing || operation == "scan" || operation == "recent" || operation == "inactive") {
    const bool dated = operation == "list-dated";
    if (dated && argc < 5) return fail("Missing folder identity");
    int first = dated || operation == "scan" ? 5 : listing ? 3 : 4;
    for (int i=first;i<argc;i++) grants.insert(argv[i]);
    if (privacyBoundary(path,volumes) && !grants.count(path)) {
      fail("Folder access required"); return 77;
    }
    if (listing) return list(path,volumes,grants,dated ? argv[3] : nullptr, dated ? argv[4] : nullptr);
  }
  if (operation == "inactive") {
    if (argc < 4) return fail("Missing inactivity cutoff");
    char* end = nullptr;
    long long cutoff = strtoll(argv[3], &end, 10);
    struct stat st {};
    if (*end || cutoff <= 0 || lstat(path.c_str(), &st) || !S_ISDIR(st.st_mode))
      return fail("Invalid inactivity scan");
    FolderScan scan(volumes, grants, false);
    scan.inactiveBefore = cutoff;
    auto total = scan.walk(AT_FDCWD, path, path, st);
    if (total.denied) { fail("Folder access required"); return 77; }
    field(""); field(""); field(""); field("0"); field("0");
    field(total.issue.empty() ? "complete" : "partial");
    return 0;
  }
  if (operation == "recent") {
    if (argc < 4) return fail("Missing scan time");
    char* end = nullptr;
    long long now = strtoll(argv[3], &end, 10);
    if (*end || now <= 0) return fail("Invalid scan time");
    struct stat st {};
    if (lstat(path.c_str(), &st) || !S_ISDIR(st.st_mode)) return fail("Folder unavailable");
    RecentWalk recent(now);
    FolderScan scan(volumes, grants, false);
    scan.recent = &recent;
    auto result = scan.walk(AT_FDCWD, path, path, st);
    if (!recent.entered || result.denied) {
      fail("Could not read the selected folder"); return result.denied ? 77 : 1;
    }
    field(""); field(std::to_string(st.st_dev)); field(std::to_string(st.st_ino));
    field(std::to_string(recent.coverage)); field(std::to_string(recent.unreadable));
    return 0;
  }
  if (operation == "space") {
    struct statvfs space {};
    if (statvfs(path.c_str(), &space)) return fail(strerror(errno));
    field(std::to_string(space.f_bavail * space.f_frsize)); return 0;
  }
  if (argc < 5 || (operation != "scan" && argc != 5)) return fail("Missing file identity");
  struct stat st {};
  if (lstat(path.c_str(), &st)) return fail(strerror(errno));
  if (std::to_string(st.st_dev) != argv[3] || std::to_string(st.st_ino) != argv[4])
    return fail("Entry was replaced");
  if (operation == "size" || operation == "scan") {
    FolderScan scan(volumes, grants, operation == "scan");
    if (scan.stream && !scan.readCache()) return fail("Incomplete size cache");
    auto result = scan.walk(AT_FDCWD,path,path,st);
    if (!scan.stream) { field(std::to_string(result.bytes)); field(std::to_string(result.allocated)); field(result.issue); }
    return 0;
  }
  if (operation != "trash") return fail("Unknown operation");
  auto slash = path.rfind('/');
  string name = path.substr(slash + 1);
  std::unique_ptr<char, decltype(&free)> parent(realpath((slash ? path.substr(0, slash) : "/").c_str(), nullptr), free);
  if (!parent || name.empty() || name == "." || name == "..") return fail("Invalid target");
  string canonical = (string(parent.get()) == "/" ? "" : string(parent.get())) + "/" + name;
  if (protectedPath(path, volumes) || protectedPath(canonical, volumes) || kind(st.st_mode) == "special")
    return fail("Protected location");
  struct stat check {}, parentInfo {};
  if (stat(parent.get(), &parentInfo) || lstat(canonical.c_str(), &check) ||
      check.st_dev != st.st_dev || check.st_ino != st.st_ino || check.st_dev != parentInfo.st_dev)
    return fail("Entry is a mount or changed before cleanup");
  return trash(canonical);
}
