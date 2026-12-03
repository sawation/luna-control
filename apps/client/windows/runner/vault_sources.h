#ifndef RUNNER_VAULT_SOURCES_H_
#define RUNNER_VAULT_SOURCES_H_

#include <windows.h>

#include <string>

// A declined confirmation returns false. Changed or inaccessible files fail.
bool ConfirmAndDeleteVaultSource(HWND owner, const std::wstring& path,
                                 const std::string& expected_digest);

#endif  // RUNNER_VAULT_SOURCES_H_
