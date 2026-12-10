#include "storage_windows.h"

#include <dpapi.h>

#include <fstream>
#include <iostream>
#include <iterator>

void profiles(bool save) {
  const auto local = environmentValue(L"LOCALAPPDATA");
  if (local.empty() || !fs::path(local).is_absolute())
    throw std::runtime_error("Local app data unavailable");
  const auto dir = fs::path(local) / L"DesktopStorage";
  const auto path = dir / L"models.dpapi";
  std::string bytes;
  if (save)
    bytes.assign(std::istreambuf_iterator<char>(std::cin), {});
  else {
    if (!fs::exists(path)) return;
    if (fs::file_size(path) > 131072)
      throw std::runtime_error("Invalid model store");
    std::ifstream f(path, std::ios::binary);
    if (!f) throw std::runtime_error("Cannot read model store");
    bytes.assign(std::istreambuf_iterator<char>(f), {});
  }
  if (save && bytes.size() > 65536)
    throw std::runtime_error("Model profiles too large");
  DATA_BLOB input{static_cast<DWORD>(bytes.size()),
                  reinterpret_cast<BYTE*>(bytes.data())},
      output{};
  BOOL ok = save
                ? CryptProtectData(&input, L"Desktop Storage", nullptr, nullptr,
                                   nullptr, CRYPTPROTECT_UI_FORBIDDEN, &output)
                : CryptUnprotectData(&input, nullptr, nullptr, nullptr, nullptr,
                                     CRYPTPROTECT_UI_FORBIDDEN, &output);
  if (!ok) throw WinFailure("Cannot access protected model profiles");
  struct Clear {
    DATA_BLOB& b;
    ~Clear() {
      SecureZeroMemory(b.pbData, b.cbData);
      LocalFree(b.pbData);
    }
  } clear{output};
  if (!save) {
    std::cout.write(reinterpret_cast<char*>(output.pbData), output.cbData);
    return;
  }
  fs::create_directories(dir);
  wchar_t temp[MAX_PATH];
  if (!GetTempFileNameW(dir.c_str(), L"mdl", 0, temp))
    throw WinFailure("Cannot create model record");
  struct Cleanup {
    const wchar_t* p;
    ~Cleanup() { DeleteFileW(p); }
  } cleanup{temp};
  {
    std::ofstream f(temp, std::ios::binary | std::ios::trunc);
    f.write(reinterpret_cast<char*>(output.pbData), output.cbData);
    f.close();
    if (!f) throw std::runtime_error("Cannot save encrypted model profiles");
  }
  if (!MoveFileExW(temp, path.c_str(),
                   MOVEFILE_REPLACE_EXISTING | MOVEFILE_WRITE_THROUGH))
    throw WinFailure("Cannot replace model record");
}
