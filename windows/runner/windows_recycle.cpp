#include <shlobj.h>
#include <shobjidl.h>
#include <wrl/client.h>

#include <cwctype>
#include <vector>

#include "storage_windows.h"

using Microsoft::WRL::ComPtr;

static wstring lower(wstring s) {
  for (auto& ch : s) ch = static_cast<wchar_t>(towlower(ch));
  return s;
}
static bool inside(const wstring& path, const wstring& base) {
  return path == base || (path.size() > base.size() &&
                          path.compare(0, base.size(), base) == 0 &&
                          path[base.size()] == L'\\');
}
static wstring env(const wchar_t* key) { return lower(environmentValue(key)); }
static bool safeLocation(const fs::path& path) {
  if (!path.is_absolute() || path.parent_path() == path.root_path() ||
      path == path.root_path() ||
      GetDriveTypeW(path.root_path().c_str()) != DRIVE_FIXED)
    return false;
  const auto full = lower(path.native());
  const auto root = path.root_path();
  for (auto name : {L"Windows", L"Program Files", L"Program Files (x86)",
                    L"ProgramData", L"System Volume Information", L"Recovery",
                    L"Boot", L"EFI", L"WindowsApps", L"WpSystem", L"Config.Msi",
                    L"Documents and Settings"}) {
    if (inside(full, lower((root / name).native()))) return false;
  }
  for (auto key :
       {L"SystemRoot", L"ProgramFiles", L"ProgramFiles(x86)", L"ProgramData"}) {
    const auto base = env(key);
    if (!base.empty() && inside(full, base)) return false;
  }
  for (const auto& part : path.relative_path()) {
    const auto n = part.native();
    if (n.empty() || n[0] == L'$' || n.back() == L'.' || n.back() == L' ' ||
        n.find(L':') != wstring::npos || n == L"..")
      return false;
  }
  const auto home = env(L"USERPROFILE");
  const auto users = lower((root / L"Users").native());
  if (inside(full, users) && (home.empty() || !inside(full, home)))
    return false;
  if (!home.empty() && inside(home, full)) return false;
  const auto local = env(L"LOCALAPPDATA");
  return local.empty() || !inside(full, local + L"\\desktopstorage");
}
bool canRecycle(const fs::path& path, HANDLE file, const Item& item) {
  if (item.id == "0" || item.reparse() ||
      item.attributes & FILE_ATTRIBUTE_SYSTEM || !safeLocation(path))
    return false;
  if (item.directory()) {
    const auto base = lower(path.native());
    for (const auto& mount : volumeFolders())
      if (inside(lower(mount.native()), base)) return false;
  }
  wchar_t buffer[32768];
  DWORD count = GetFinalPathNameByHandleW(
      file, buffer, 32768, FILE_NAME_NORMALIZED | VOLUME_NAME_DOS);
  if (!count || count >= 32768) return false;
  wstring canonical(buffer, count);
  if (canonical.rfind(L"\\\\?\\", 0) != 0) return false;
  canonical.erase(0, 4);
  return _wcsicmp(path.c_str(), canonical.c_str()) == 0 &&
         safeLocation(canonical);
}
static void check(HRESULT hr) {
  if (FAILED(hr))
    throw std::runtime_error(
        "Windows could not move this item to the Recycle Bin");
}

// Veto the shell's permanent-delete fallback before it touches the source.
class RecycleSink final : public IFileOperationProgressSink {
 public:
  RecycleSink(fs::path path, Item expected)
      : path_(std::move(path)), expected_(std::move(expected)) {}
  HRESULT outcome = E_ABORT;
  bool checkedIdentity = false;
  IFACEMETHODIMP QueryInterface(REFIID iid, void** out) override {
    if (!out) return E_POINTER;
    *out = nullptr;
    if (iid != IID_IUnknown && iid != __uuidof(IFileOperationProgressSink))
      return E_NOINTERFACE;
    *out = static_cast<IFileOperationProgressSink*>(this);
    AddRef();
    return S_OK;
  }
  IFACEMETHODIMP_(ULONG) AddRef() override {
    return InterlockedIncrement(&refs_);
  }
  IFACEMETHODIMP_(ULONG) Release() override {
    auto remaining = InterlockedDecrement(&refs_);
    if (!remaining) delete this;
    return remaining;
  }
  IFACEMETHODIMP PreDeleteItem(DWORD flags, IShellItem* target) override {
    if (!(flags & TSF_DELETE_RECYCLE_IF_POSSIBLE)) return E_ABORT;
    PWSTR raw = nullptr;
    if (!target || FAILED(target->GetDisplayName(SIGDN_FILESYSPATH, &raw)))
      return E_ABORT;
    fs::path actual(raw);
    CoTaskMemFree(raw);
    if (_wcsicmp(actual.c_str(), path_.c_str())) return E_ABORT;
    try {
      auto h = openItem(actual);
      auto current = inspect(h.get());
      if (current.volume == expected_.volume && current.id == expected_.id &&
          canRecycle(actual, h.get(), current)) {
        checkedIdentity = true;
        return S_OK;
      }
    } catch (...) {
    }
    return E_ABORT;
  }
  IFACEMETHODIMP PostDeleteItem(DWORD, IShellItem*, HRESULT hr,
                                IShellItem*) override {
    outcome = hr;
    return S_OK;
  }
  IFACEMETHODIMP StartOperations() override { return S_OK; }
  IFACEMETHODIMP FinishOperations(HRESULT) override { return S_OK; }
  IFACEMETHODIMP PreRenameItem(DWORD, IShellItem*, LPCWSTR) override {
    return E_ABORT;
  }
  IFACEMETHODIMP PostRenameItem(DWORD, IShellItem*, LPCWSTR, HRESULT,
                                IShellItem*) override {
    return S_OK;
  }
  IFACEMETHODIMP PreMoveItem(DWORD, IShellItem*, IShellItem*,
                             LPCWSTR) override {
    return E_ABORT;
  }
  IFACEMETHODIMP PostMoveItem(DWORD, IShellItem*, IShellItem*, LPCWSTR, HRESULT,
                              IShellItem*) override {
    return S_OK;
  }
  IFACEMETHODIMP PreCopyItem(DWORD, IShellItem*, IShellItem*,
                             LPCWSTR) override {
    return E_ABORT;
  }
  IFACEMETHODIMP PostCopyItem(DWORD, IShellItem*, IShellItem*, LPCWSTR, HRESULT,
                              IShellItem*) override {
    return S_OK;
  }
  IFACEMETHODIMP PreNewItem(DWORD, IShellItem*, LPCWSTR) override {
    return E_ABORT;
  }
  IFACEMETHODIMP PostNewItem(DWORD, IShellItem*, LPCWSTR, LPCWSTR, DWORD,
                             HRESULT, IShellItem*) override {
    return S_OK;
  }
  IFACEMETHODIMP UpdateProgress(UINT, UINT) override { return S_OK; }
  IFACEMETHODIMP ResetTimer() override { return S_OK; }
  IFACEMETHODIMP PauseTimer() override { return S_OK; }
  IFACEMETHODIMP ResumeTimer() override { return S_OK; }

 private:
  LONG refs_ = 1;
  fs::path path_;
  Item expected_;
};
void recycle(const fs::path& path, const Item& expected) {
  auto handle = openItem(path);
  if (!canRecycle(path, handle.get(), expected))
    throw std::runtime_error(
        "Protected location or unsupported recycle destination");
  // Prevent directory replacement while the shell resolves the target path.
  std::vector<FileHandle> parents;
  for (auto p = path.parent_path(); p != p.root_path(); p = p.parent_path()) {
    auto parent = openItem(p, FILE_READ_ATTRIBUTES, false);
    if (inspect(parent.get()).reparse())
      throw std::runtime_error("Linked parent is protected");
    parents.push_back(std::move(parent));
  }
  check(CoInitializeEx(nullptr, COINIT_APARTMENTTHREADED));
  struct EndCom {
    ~EndCom() { CoUninitialize(); }
  } end;
  ComPtr<IFileOperation> op;
  check(CoCreateInstance(CLSID_FileOperation, nullptr, CLSCTX_INPROC_SERVER,
                         IID_PPV_ARGS(&op)));
  check(op->SetOperationFlags(FOFX_RECYCLEONDELETE | FOF_ALLOWUNDO | FOF_NO_UI |
                              FOFX_EARLYFAILURE));
  ComPtr<IShellItem> item;
  check(
      SHCreateItemFromParsingName(path.c_str(), nullptr, IID_PPV_ARGS(&item)));
  ComPtr<RecycleSink> sink;
  sink.Attach(new RecycleSink(path, expected));
  check(op->DeleteItem(item.Get(), sink.Get()));
  check(op->PerformOperations());
  BOOL aborted = TRUE;
  check(op->GetAnyOperationsAborted(&aborted));
  if (aborted || !sink->checkedIdentity || FAILED(sink->outcome))
    throw std::runtime_error("Windows declined to recycle the item");
  // The shell can return COPYENGINE_S_DONT_PROCESS_CHILDREN after a successful
  // recycle. Confirm that the source disappeared before updating the UI totals.
  const DWORD attributes = GetFileAttributesW(path.c_str());
  const DWORD error = GetLastError();
  if (attributes != INVALID_FILE_ATTRIBUTES ||
      (error != ERROR_FILE_NOT_FOUND && error != ERROR_PATH_NOT_FOUND))
    throw std::runtime_error(
        "The source is still present or cannot be verified");
}
