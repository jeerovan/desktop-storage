#pragma once
#include <windows.h>

#include <filesystem>
#include <memory>
#include <stdexcept>
#include <string>
#include <vector>

namespace fs = std::filesystem;
using std::string;
using std::wstring;

struct CloseFile {
  void operator()(void* value) const { CloseHandle(value); }
};
using FileHandle = std::unique_ptr<void, CloseFile>;
inline FileHandle fileHandle(HANDLE h) {
  return FileHandle(h == INVALID_HANDLE_VALUE ? nullptr : h);
}
struct WinFailure : std::runtime_error {
  DWORD code;
  WinFailure(const char* message, DWORD error = GetLastError())
      : std::runtime_error(message), code(error) {}
};
struct Item {
  DWORD attributes, links;
  string volume, id;
  unsigned long long logical, allocated;
  long long modified;
  bool directory() const {
    return (attributes & FILE_ATTRIBUTE_DIRECTORY) != 0;
  }
  bool reparse() const {
    return (attributes & FILE_ATTRIBUTE_REPARSE_POINT) != 0;
  }
};
inline wstring environmentValue(const wchar_t* name) {
  DWORD size = GetEnvironmentVariableW(name, nullptr, 0);
  if (!size) return {};
  wstring result(size, 0);
  DWORD read = GetEnvironmentVariableW(name, result.data(), size);
  if (!read || read >= size) throw WinFailure("Environment value unavailable");
  result.resize(read);
  return result;
}
const std::vector<fs::path>& volumeFolders();
Item inspect(HANDLE file);
FileHandle openItem(const fs::path& path, DWORD access = FILE_READ_ATTRIBUTES,
                    bool allowMove = true, bool followMount = false);
bool canRecycle(const fs::path& path, HANDLE file, const Item& item);
void recycle(const fs::path& path, const Item& expected);
void profiles(bool save);
