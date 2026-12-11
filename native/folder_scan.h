// Directory privacy boundaries are checked by name before probing a child.
// Never use a permission prompt as a background accessibility test.
static bool privacyBoundary(string path, const std::map<string, bool>& volumes) {
#ifdef __APPLE__
  if (path != "/" && volumes.count(path)) return true;
  const string data = "/System/Volumes/Data";
  if (path.compare(0, data.size()+1, data+"/") == 0) path.erase(0, data.size());
  if (path == "/Network" || path == "/private/var/folders" || path == "/private/var/db" ||
      path == "/private/var/root" || path == "/Library/Application Support") return true;
  const auto slash = path.rfind('/');
  const string name = path.substr(slash + 1);
  if (name == ".Trash" || name == ".Trashes" ||
      (name.size() >= 14 && name.compare(name.size()-14,14,".photoslibrary") == 0)) return true;
  // Container access is decided per application even after opening Containers.
  const string parent = path.substr(0,slash);
  for (const string suffix : {"/Library/Containers","/Library/Group Containers",
                              "/Library/Application Support","/Library/Application Scripts"}) {
    if (parent.size() >= suffix.size() && parent.compare(parent.size()-suffix.size(),suffix.size(),suffix)==0) return true;
  }
  string relative;
  const char* home = getenv("HOME");
  if (home && within(path, home) && path.size() > strlen(home)) {
    relative = path.substr(strlen(home)+1);
  } else if (path.rfind("/Users/",0)==0) {
    auto end = path.find('/',7);
    if (end != string::npos) relative = path.substr(end+1);
  }
  static const std::set<string> personal = {"Desktop","Documents","Downloads","Pictures","Music","Movies","Library"};
  if (personal.count(relative)) return true;
  if (relative.rfind("Library/",0)==0 && relative.find('/',8)==string::npos) return true;
#else
  (void)path; (void)volumes;
#endif
  return false;
}

struct Measurement {
  long long bytes = 0, allocated = 0;
  string issue;
  bool denied = false;
  bool containsLockedItems = false;
  long long latestContent = INT64_MIN;
  void add(const Measurement& child) {
    latestContent = std::max(latestContent, child.latestContent);
    bytes += child.bytes;
    allocated += child.allocated;
    containsLockedItems |= child.denied || child.containsLockedItems;
    if (issue.empty()) issue = child.issue;
  }
};

struct SavedFolder {
  string device, inode;
  Measurement measurement;
};

// Recent reads metadata during the same no-follow, single-device traversal.
struct RecentWalk {
  explicit RecentWalk(long long now) : now(now) {}
  long long now;
  uint64_t coverage = 0;
  size_t unreadable = 0;
  bool entered = false;
  std::set<ino_t> hardLinks;
  void skip(const string& path, bool boundary = false) {
    uint64_t hash = boundary ? 1 : 2;
    for (unsigned char ch : path) hash = (hash ^ ch) * UINT64_C(1099511628211);
    coverage += hash; // Independent of readdir order.
    if (!boundary) ++unreadable;
  }
  bool count(const struct stat& st) {
    return st.st_nlink < 2 || hardLinks.insert(st.st_ino).second;
  }
};

class FolderScan {
 public:
  const std::map<string,bool>& volumes;
  const std::set<string>& grants;
  const bool stream;
  RecentWalk* recent = nullptr;
  long long inactiveBefore = 0;
  std::map<string,SavedFolder> saved;

  FolderScan(const std::map<string,bool>& mounts, const std::set<string>& allowed, bool emit)
    : volumes(mounts), grants(allowed), stream(emit) {}

  // A cached frontier can include newline characters in POSIX paths.
  bool readCache() {
    string path, device, inode, bytes, allocated, issue, denied;
    while (std::getline(std::cin,path,'\0')) {
      if (!std::getline(std::cin,device,'\0') || !std::getline(std::cin,inode,'\0') ||
          !std::getline(std::cin,bytes,'\0') || !std::getline(std::cin,allocated,'\0') ||
          !std::getline(std::cin,issue,'\0') || !std::getline(std::cin,denied,'\0')) return false;
      saved[path] = {device,inode,{atoll(bytes.c_str()),atoll(allocated.c_str()),issue,denied=="1",denied=="3"}};
    }
    return true;
  }

  Measurement walk(int parent, const string& name, const string& path, const struct stat& identity) {
    Measurement result;
    auto hit = saved.find(path);
    if (privacyBoundary(path,volumes) && !grants.count(path)) {
      result.issue = "Folder access required";
      result.denied = true;
      if (recent) recent->skip(path);
    } else if (hit != saved.end() && hit->second.device == std::to_string(identity.st_dev) &&
               hit->second.inode == std::to_string(identity.st_ino)) {
      return hit->second.measurement;
    } else {
      int fd = openat(parent,name.c_str(),O_DIRECTORY | O_RDONLY | O_NOFOLLOW | O_CLOEXEC);
      if (fd < 0) {
        const int error = errno;
        if (recent) recent->skip(path);
        result.denied = error == EACCES || error == EPERM;
        result.issue = strerror(error);
      } else {
        DIR* directory = fdopendir(fd);
        if (!directory) {
          const int error = errno;
          result.denied = error == EACCES || error == EPERM;
          result.issue = strerror(error);
          if (recent) recent->skip(path);
          close(fd);
        }
        else {
          struct stat actual {};
          if (fstat(fd,&actual) || actual.st_ino != identity.st_ino || actual.st_dev != identity.st_dev) {
            result.issue = "Folder changed during scan";
            if (recent) recent->skip(path);
          }
          else readDirectory(directory,path,identity.st_dev,result);
          closedir(directory);
        }
      }
    }
    if (inactiveBefore && result.bytes > 0 && result.issue.empty() &&
        result.latestContent < inactiveBefore) {
      field(path); field(std::to_string(identity.st_dev)); field(std::to_string(identity.st_ino));
      field(std::to_string(result.bytes)); field(std::to_string(result.latestContent));
      field(protectedPath(path, volumes) ? "no" : "yes");
    }
    if (stream) {
      field(path); field(std::to_string(identity.st_dev)); field(std::to_string(identity.st_ino));
      field(std::to_string(result.bytes)); field(std::to_string(result.allocated)); field(result.issue);
      // The status distinguishes a denied directory (1), a review candidate (2),
      // and a readable directory with inaccessible descendants (3).
      bool reviewable = !result.denied && result.issue.empty() && result.bytes > 0 &&
                        !protectedPath(path, volumes);
      field(result.denied ? "1" : result.containsLockedItems ? "3" : reviewable ? "2" : "0");
    }
    return result;
  }

 private:
  void readDirectory(DIR* dir, const string& parent, dev_t device, Measurement& result) {
    long long direct = 0, modified = 0, latest = 0, files = 0;
    if (recent) recent->entered = true;
    for (;;) {
      errno = 0;
      dirent* entry = readdir(dir);
      if (!entry) {
        const int error = errno;
        if (error) { result.denied = error == EACCES || error == EPERM; result.issue = strerror(error); }
        if (recent) {
          if (error) recent->skip(parent);
          if (files) {
            field(parent); field(std::to_string(direct)); field(std::to_string(modified));
            field(std::to_string(latest)); field(std::to_string(files));
          }
        }
        return;
      }
      string name(entry->d_name);
      if (name=="." || name==".." || (!inactiveBefore && entry->d_type==DT_LNK)) continue;
      string path = (parent=="/" ? "" : parent)+"/"+name;
      if (volumes.count(path)) { if (inactiveBefore) result.issue = "Contains a mount"; if (recent) recent->skip(path, true); continue; }
      if ((entry->d_type == DT_DIR || entry->d_type == DT_UNKNOWN) &&
          privacyBoundary(path,volumes) && !grants.count(path)) {
        if (recent) recent->skip(path);
        result.containsLockedItems = true;
        result.issue = "Contains a folder requiring access";
        continue;
      }
      struct stat st {};
      if (fstatat(dirfd(dir),name.c_str(),&st,AT_SYMLINK_NOFOLLOW)) {
        const int error = errno;
        result.containsLockedItems |= error == EACCES || error == EPERM;
        result.issue=strerror(error); if (recent) recent->skip(path); continue;
      }
      if (st.st_dev!=device) { if (inactiveBefore) result.issue = "Contains a mount"; if (recent) recent->skip(path, true); continue; }
      if (inactiveBefore) result.latestContent = std::max(result.latestContent, static_cast<long long>(st.st_mtime));
      if (S_ISDIR(st.st_mode)) result.add(walk(dirfd(dir),name,path,st));
      else if (S_ISREG(st.st_mode)) {
        const long long bytes = st.st_blocks * 512LL;
        result.bytes += st.st_size;
        result.allocated += bytes;
        if (recent && recent->count(st)) {
          direct += bytes; ++files;
          if (bytes && st.st_mtime >= recent->now - 7 * 86400 && st.st_mtime <= recent->now) {
            modified += bytes;
            latest = std::max(latest, static_cast<long long>(st.st_mtime));
          }
        }
      }
    }
  }
};
