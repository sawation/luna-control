#include "vault_sources.h"

#include <bcrypt.h>
#include <array>
#include <filesystem>
#include <memory>
#include <stdexcept>
#include <vector>

namespace {

struct CloseFile {
  void operator()(void* file) const { CloseHandle(file); }
};

struct CloseAlgorithm {
  void operator()(void* object) const { BCryptCloseAlgorithmProvider(object, 0); }
};

struct CloseHash {
  void operator()(void* object) const { BCryptDestroyHash(object); }
};

void Check(NTSTATUS status) {
  if (status < 0) throw std::runtime_error("Hash computation failed");
}

std::string HashSource(HANDLE file) {
  BCRYPT_ALG_HANDLE provider = nullptr;
  Check(BCryptOpenAlgorithmProvider(&provider, BCRYPT_SHA256_ALGORITHM, nullptr, 0));
  const std::unique_ptr<void, CloseAlgorithm> algorithm(provider);
  DWORD object_bytes = 0, returned = 0;
  Check(BCryptGetProperty(provider, BCRYPT_OBJECT_LENGTH,
      reinterpret_cast<PUCHAR>(&object_bytes), sizeof(object_bytes), &returned, 0));
  std::vector<UCHAR> storage(object_bytes);
  BCRYPT_HASH_HANDLE context = nullptr;
  Check(BCryptCreateHash(provider, &context, storage.data(), object_bytes, nullptr, 0, 0));
  const std::unique_ptr<void, CloseHash> hash(context);
  std::array<UCHAR, 65536> buffer{};
  DWORD read = 0, total = 0;
  do {
    if (!ReadFile(file, buffer.data(), static_cast<DWORD>(buffer.size()), &read, nullptr)) {
      throw std::runtime_error("Cannot read the original image");
    }
    total += read;
    if (total > 12 * 1024 * 1024) throw std::runtime_error("Original image exceeds its import size");
    if (read > 0) Check(BCryptHashData(context, buffer.data(), read, 0));
  } while (read != 0);
  std::array<UCHAR, 32> digest{};
  Check(BCryptFinishHash(context, digest.data(), static_cast<ULONG>(digest.size()), 0));
  static constexpr char digits[] = "0123456789abcdef";
  std::string output;
  for (auto value : digest) {
    output.push_back(digits[value >> 4]);
    output.push_back(digits[value & 15]);
  }
  return output;
}

}  // namespace

bool ConfirmAndDeleteVaultSource(HWND owner, const std::wstring& path,
                                 const std::string& expected_digest) {
  const std::filesystem::path selected(path);
  if (!selected.is_absolute() || selected.root_name().native().size() != 2 ||
      path.find(L':', 2) != std::wstring::npos || expected_digest.size() != 64) {
    throw std::runtime_error("The original must be a selected local file");
  }
  const UINT drive = GetDriveTypeW(selected.root_path().c_str());
  if (drive != DRIVE_FIXED && drive != DRIVE_REMOVABLE) {
    throw std::runtime_error("The original is outside a supported local volume");
  }
  // Hold the same file through verification, consent, and deletion.
  HANDLE raw = CreateFileW(path.c_str(), GENERIC_READ | DELETE, FILE_SHARE_READ,
                           nullptr, OPEN_EXISTING, FILE_FLAG_OPEN_REPARSE_POINT, nullptr);
  if (raw == INVALID_HANDLE_VALUE) throw std::runtime_error("Windows could not open the original for deletion");
  const std::unique_ptr<void, CloseFile> file(raw);
  BY_HANDLE_FILE_INFORMATION information{};
  if (GetFileType(raw) != FILE_TYPE_DISK ||
      !GetFileInformationByHandle(raw, &information) ||
      (information.dwFileAttributes & (FILE_ATTRIBUTE_DIRECTORY | FILE_ATTRIBUTE_REPARSE_POINT)) ||
      information.nNumberOfLinks != 1 ||
      HashSource(raw) != expected_digest) {
    throw std::runtime_error("Original file identity or integrity changed");
  }

  const auto detail = L"A verified copy is in Luna Control. Permanently delete this original file?\n\n" + path;
  if (MessageBoxW(owner, detail.c_str(), L"Luna Control", MB_YESNO | MB_ICONWARNING | MB_DEFBUTTON2) != IDYES) {
    return false;
  }
  FILE_DISPOSITION_INFO disposition{TRUE};
  if (!SetFileInformationByHandle(raw, FileDispositionInfo, &disposition, sizeof(disposition))) {
    throw std::runtime_error("Windows did not delete the original file");
  }
  return true;
}
