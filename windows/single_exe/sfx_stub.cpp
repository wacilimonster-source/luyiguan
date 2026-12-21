#ifndef WIN32_LEAN_AND_MEAN
#define WIN32_LEAN_AND_MEAN
#endif
#include <windows.h>
#include <compressapi.h>
#include <shellapi.h>

#include <cstdint>
#include <cstring>
#include <string>
#include <vector>

namespace {

constexpr char kMagic[8] = {'A', 'V', 'P', '1', 'S', 'F', 'X', '\0'};

#pragma pack(push, 1)
struct SfxFooter {
  char magic[8];
  uint64_t payloadOffset;
  uint64_t compressedSize;
  uint64_t uncompressedSize;
  char hashHex[16];
};
#pragma pack(pop)

static_assert(sizeof(SfxFooter) == 48, "SfxFooter must be 48 bytes");

void ShowError(const std::wstring& msg) {
  ::MessageBoxW(nullptr, msg.c_str(), L"AV Pocket 启动失败", MB_OK | MB_ICONERROR);
}

bool DirExists(const std::wstring& path) {
  DWORD attrs = ::GetFileAttributesW(path.c_str());
  return attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) != 0;
}

bool FileExists(const std::wstring& path) {
  DWORD attrs = ::GetFileAttributesW(path.c_str());
  return attrs != INVALID_FILE_ATTRIBUTES && (attrs & FILE_ATTRIBUTE_DIRECTORY) == 0;
}

std::wstring TrimTrailingSlashes(const std::wstring& p) {
  std::wstring out = p;
  while (out.size() > 1 && (out.back() == L'\\' || out.back() == L'/')) {
    if (out.size() == 3 && out[1] == L':') break;
    out.pop_back();
  }
  return out;
}

std::wstring ParentDir(const std::wstring& p) {
  std::wstring trimmed = TrimTrailingSlashes(p);
  if (trimmed.size() <= 3 && trimmed.size() >= 2 && trimmed[1] == L':') {
    return trimmed;
  }
  size_t pos = trimmed.find_last_of(L"\\/");
  if (pos == std::wstring::npos) return trimmed;
  if (pos == 2 && trimmed[1] == L':') return trimmed.substr(0, 3);
  if (pos == 0) return L"\\";
  return trimmed.substr(0, pos);
}

std::wstring BaseName(const std::wstring& p) {
  std::wstring trimmed = TrimTrailingSlashes(p);
  size_t pos = trimmed.find_last_of(L"\\/");
  if (pos == std::wstring::npos) return trimmed;
  return trimmed.substr(pos + 1);
}

bool EnsureDirectories(const std::wstring& dirPath) {
  if (dirPath.empty() || DirExists(dirPath)) return true;
  std::wstring parent = ParentDir(dirPath);
  if (parent != dirPath && !parent.empty() && !DirExists(parent)) {
    if (!EnsureDirectories(parent)) return false;
  }
  if (::CreateDirectoryW(dirPath.c_str(), nullptr)) return true;
  DWORD err = ::GetLastError();
  return err == ERROR_ALREADY_EXISTS && DirExists(dirPath);
}

void DeleteDirectoryRecursive(const std::wstring& dirPath) {
  std::wstring pattern = TrimTrailingSlashes(dirPath) + L"\\*";
  WIN32_FIND_DATAW fd{};
  HANDLE hFind = ::FindFirstFileW(pattern.c_str(), &fd);
  if (hFind != INVALID_HANDLE_VALUE) {
    do {
      if (wcscmp(fd.cFileName, L".") == 0 || wcscmp(fd.cFileName, L"..") == 0) {
        continue;
      }
      std::wstring child = TrimTrailingSlashes(dirPath) + L"\\" + fd.cFileName;
      if (fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY) {
        DeleteDirectoryRecursive(child);
      } else {
        ::SetFileAttributesW(child.c_str(), FILE_ATTRIBUTE_NORMAL);
        ::DeleteFileW(child.c_str());
      }
    } while (::FindNextFileW(hFind, &fd));
    ::FindClose(hFind);
  }
  ::SetFileAttributesW(dirPath.c_str(), FILE_ATTRIBUTE_NORMAL);
  ::RemoveDirectoryW(dirPath.c_str());
}

void CleanupOldRuntimes(const std::wstring& baseDir, const std::wstring& keepLeaf) {
  std::wstring pattern = TrimTrailingSlashes(baseDir) + L"\\runtime_*";
  WIN32_FIND_DATAW fd{};
  HANDLE hFind = ::FindFirstFileW(pattern.c_str(), &fd);
  if (hFind == INVALID_HANDLE_VALUE) return;
  do {
    if (!(fd.dwFileAttributes & FILE_ATTRIBUTE_DIRECTORY)) continue;
    std::wstring name = fd.cFileName;
    if (name == keepLeaf) continue;
    // Best-effort cleanup; locked running versions are skipped safely.
    DeleteDirectoryRecursive(TrimTrailingSlashes(baseDir) + L"\\" + name);
  } while (::FindNextFileW(hFind, &fd));
  ::FindClose(hFind);
}

bool ReadAllBytes(HANDLE hFile, uint64_t offset, uint8_t* dst, uint64_t size) {
  LARGE_INTEGER li{};
  li.QuadPart = static_cast<LONGLONG>(offset);
  if (!::SetFilePointerEx(hFile, li, nullptr, FILE_BEGIN)) return false;

  uint64_t remaining = size;
  uint8_t* ptr = dst;
  while (remaining > 0) {
    DWORD chunk = remaining > (16u * 1024u * 1024u)
                      ? (16u * 1024u * 1024u)
                      : static_cast<DWORD>(remaining);
    DWORD read = 0;
    if (!::ReadFile(hFile, ptr, chunk, &read, nullptr) || read == 0) {
      return false;
    }
    ptr += read;
    remaining -= read;
  }
  return true;
}

bool WriteAllBytes(const std::wstring& path, const uint8_t* src, uint64_t size) {
  HANDLE hFile = ::CreateFileW(path.c_str(), GENERIC_WRITE, 0, nullptr,
                               CREATE_ALWAYS, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (hFile == INVALID_HANDLE_VALUE) return false;
  uint64_t remaining = size;
  const uint8_t* ptr = src;
  bool ok = true;
  while (remaining > 0) {
    DWORD chunk = remaining > (16u * 1024u * 1024u)
                      ? (16u * 1024u * 1024u)
                      : static_cast<DWORD>(remaining);
    DWORD written = 0;
    if (!::WriteFile(hFile, ptr, chunk, &written, nullptr) || written != chunk) {
      ok = false;
      break;
    }
    ptr += written;
    remaining -= written;
  }
  ::CloseHandle(hFile);
  return ok;
}

std::wstring Utf8ToWide(const char* s, size_t len) {
  if (len == 0) return L"";
  int wlen = ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s,
                                   static_cast<int>(len), nullptr, 0);
  if (wlen <= 0) return L"";
  std::wstring out(wlen, L'\0');
  ::MultiByteToWideChar(CP_UTF8, MB_ERR_INVALID_CHARS, s,
                        static_cast<int>(len), out.data(), wlen);
  return out;
}

bool IsSafeRelPath(const std::wstring& rel) {
  if (rel.empty()) return false;
  if (rel[0] == L'\\' || rel[0] == L'/') return false;
  if (rel.find(L':') != std::wstring::npos) return false;
  size_t start = 0;
  while (start < rel.size()) {
    size_t sep = rel.find_first_of(L"\\/", start);
    std::wstring seg = sep == std::wstring::npos
                           ? rel.substr(start)
                           : rel.substr(start, sep - start);
    if (seg == L"..") return false;
    if (sep == std::wstring::npos) break;
    start = sep + 1;
  }
  return true;
}

bool ReadU32(const uint8_t* data, size_t total, size_t& pos, uint32_t& out) {
  if (pos + sizeof(uint32_t) > total) return false;
  memcpy(&out, data + pos, sizeof(uint32_t));
  pos += sizeof(uint32_t);
  return true;
}

bool ReadU64(const uint8_t* data, size_t total, size_t& pos, uint64_t& out) {
  if (pos + sizeof(uint64_t) > total) return false;
  memcpy(&out, data + pos, sizeof(uint64_t));
  pos += sizeof(uint64_t);
  return true;
}

bool ExtractArchive(const uint8_t* raw, size_t total, const std::wstring& destDir,
                    std::wstring& errOut) {
  size_t pos = 0;
  uint32_t fileCount = 0;
  if (!ReadU32(raw, total, pos, fileCount)) {
    errOut = L"内置资源包格式损坏（无法读取文件数量）。";
    return false;
  }
  for (uint32_t i = 0; i < fileCount; ++i) {
    uint32_t pathLen = 0;
    if (!ReadU32(raw, total, pos, pathLen) || pos + pathLen > total) {
      errOut = L"内置资源包格式损坏（文件路径长度越界）。";
      return false;
    }
    std::wstring relPath = Utf8ToWide(reinterpret_cast<const char*>(raw + pos), pathLen);
    pos += pathLen;
    for (wchar_t& ch : relPath) {
      if (ch == L'/') ch = L'\\';
    }
    if (!IsSafeRelPath(relPath)) {
      errOut = L"内置资源包包含非法路径。";
      return false;
    }

    uint64_t fileSize = 0;
    if (!ReadU64(raw, total, pos, fileSize) || fileSize > total - pos) {
      errOut = L"内置资源包格式损坏（文件数据越界）。";
      return false;
    }

    std::wstring fullPath = TrimTrailingSlashes(destDir) + L"\\" + relPath;
    if (!EnsureDirectories(ParentDir(fullPath))) {
      errOut = L"无法创建运行目录：" + ParentDir(fullPath);
      return false;
    }
    if (!WriteAllBytes(fullPath, raw + pos, fileSize)) {
      errOut = L"无法写入运行文件：" + relPath;
      return false;
    }
    pos += static_cast<size_t>(fileSize);
  }
  return true;
}

std::wstring ResolveBaseRuntimeDir() {
  std::wstring localAppData(32768, L'\0');
  DWORD n = ::GetEnvironmentVariableW(L"LOCALAPPDATA", localAppData.data(),
                                      static_cast<DWORD>(localAppData.size()));
  if (n > 0 && n < localAppData.size()) {
    localAppData.resize(n);
    return TrimTrailingSlashes(localAppData) + L"\\AVPocket";
  }
  std::wstring tmp(32768, L'\0');
  n = ::GetTempPathW(static_cast<DWORD>(tmp.size()), tmp.data());
  if (n > 0 && n < tmp.size()) {
    tmp.resize(n);
    return TrimTrailingSlashes(tmp) + L"\\AVPocket";
  }
  return L"C:\\Temp\\AVPocket";
}

std::wstring GetSelfExePath() {
  std::wstring buf(32768, L'\0');
  DWORD n = ::GetModuleFileNameW(nullptr, buf.data(), static_cast<DWORD>(buf.size()));
  if (n == 0 || n >= buf.size()) return L"";
  buf.resize(n);
  return buf;
}

std::wstring DetectMediaRoot(const std::wstring& exeDir) {
  std::wstring cleanExeDir = TrimTrailingSlashes(exeDir);
  if (BaseName(cleanExeDir) == L"_工具") {
    return ParentDir(cleanExeDir);
  }
  if (DirExists(cleanExeDir + L"\\_工具")) {
    return cleanExeDir;
  }
  std::wstring p1 = ParentDir(cleanExeDir);
  if (p1 != cleanExeDir && DirExists(TrimTrailingSlashes(p1) + L"\\_工具")) {
    return p1;
  }
  return cleanExeDir;
}

std::wstring QuoteArg(const std::wstring& s) {
  std::wstring out = L"\"";
  size_t backslashes = 0;
  for (wchar_t ch : s) {
    if (ch == L'\\') {
      backslashes++;
      out.push_back(ch);
    } else if (ch == L'"') {
      out.append(backslashes, L'\\');
      out.push_back(L'\\');
      out.push_back(L'"');
      backslashes = 0;
    } else {
      backslashes = 0;
      out.push_back(ch);
    }
  }
  out.append(backslashes, L'\\');
  out.push_back(L'"');
  return out;
}

std::wstring GetRawArgsAfterExe() {
  const wchar_t* cmd = ::GetCommandLineW();
  if (!cmd) return L"";
  bool inQuotes = false;
  while (*cmd) {
    if (*cmd == L'"') {
      inQuotes = !inQuotes;
    } else if (!inQuotes && (*cmd == L' ' || *cmd == L'\t')) {
      break;
    }
    ++cmd;
  }
  while (*cmd == L' ' || *cmd == L'\t') ++cmd;
  return std::wstring(cmd);
}

bool HasMediaRootArg() {
  int argc = 0;
  wchar_t** argv = ::CommandLineToArgvW(::GetCommandLineW(), &argc);
  if (!argv) return false;
  bool found = false;
  for (int i = 1; i < argc; ++i) {
    const std::wstring arg = argv[i];
    if (arg == L"--media-root" || arg.rfind(L"--media-root=", 0) == 0) {
      found = true;
      break;
    }
  }
  ::LocalFree(argv);
  return found;
}

}  // namespace

int APIENTRY wWinMain(_In_ HINSTANCE, _In_opt_ HINSTANCE, _In_ wchar_t*, _In_ int) {
  std::wstring selfPath = GetSelfExePath();
  if (selfPath.empty()) {
    ShowError(L"无法获取当前程序路径。");
    return 1;
  }

  HANDLE hSelf = ::CreateFileW(selfPath.c_str(), GENERIC_READ,
                               FILE_SHARE_READ | FILE_SHARE_WRITE, nullptr,
                               OPEN_EXISTING, FILE_ATTRIBUTE_NORMAL, nullptr);
  if (hSelf == INVALID_HANDLE_VALUE) {
    ShowError(L"无法打开程序文件：" + selfPath);
    return 1;
  }

  LARGE_INTEGER fileSizeLi{};
  if (!::GetFileSizeEx(hSelf, &fileSizeLi) ||
      static_cast<uint64_t>(fileSizeLi.QuadPart) < sizeof(SfxFooter)) {
    ::CloseHandle(hSelf);
    ShowError(L"程序文件不完整，未找到内置运行包。");
    return 1;
  }
  uint64_t fileSize = static_cast<uint64_t>(fileSizeLi.QuadPart);

  SfxFooter footer{};
  if (!ReadAllBytes(hSelf, fileSize - sizeof(SfxFooter),
                    reinterpret_cast<uint8_t*>(&footer), sizeof(SfxFooter))) {
    ::CloseHandle(hSelf);
    ShowError(L"无法读取程序尾部元数据。");
    return 1;
  }

  if (memcmp(footer.magic, kMagic, 8) != 0 ||
      footer.compressedSize == 0 ||
      footer.uncompressedSize == 0 ||
      footer.payloadOffset + footer.compressedSize + sizeof(SfxFooter) != fileSize) {
    ::CloseHandle(hSelf);
    ShowError(L"内置运行包校验失败，文件可能已损坏。");
    return 1;
  }

  std::string hashAscii;
  for (int i = 0; i < 16; ++i) {
    char c = footer.hashHex[i];
    bool okHex = (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
    if (!okHex) {
      ::CloseHandle(hSelf);
      ShowError(L"内置运行包哈希格式无效。");
      return 1;
    }
    hashAscii.push_back(c);
  }
  std::wstring hashWide(hashAscii.begin(), hashAscii.end());
  std::wstring runtimeLeaf = L"runtime_" + hashWide;
  std::wstring baseDir = ResolveBaseRuntimeDir();
  std::wstring runtimeDir = TrimTrailingSlashes(baseDir) + L"\\" + runtimeLeaf;
  std::wstring readyFile = runtimeDir + L"\\.ready";
  std::wstring targetExe = runtimeDir + L"\\av_pocket.exe";

  if (!FileExists(readyFile) || !FileExists(targetExe)) {
    if (!EnsureDirectories(baseDir)) {
      ::CloseHandle(hSelf);
      ShowError(L"无法创建缓存目录：" + baseDir);
      return 1;
    }

    std::vector<uint8_t> compBuf;
    try {
      compBuf.resize(static_cast<size_t>(footer.compressedSize));
    } catch (...) {
      ::CloseHandle(hSelf);
      ShowError(L"内存不足，无法加载运行包。");
      return 1;
    }

    if (!ReadAllBytes(hSelf, footer.payloadOffset, compBuf.data(),
                      footer.compressedSize)) {
      ::CloseHandle(hSelf);
      ShowError(L"读取内置压缩数据失败。");
      return 1;
    }
    ::CloseHandle(hSelf);
    hSelf = INVALID_HANDLE_VALUE;

    std::vector<uint8_t> rawBuf;
    try {
      rawBuf.resize(static_cast<size_t>(footer.uncompressedSize));
    } catch (...) {
      ShowError(L"内存不足，无法解压运行包。");
      return 1;
    }

    DECOMPRESSOR_HANDLE hDecomp = nullptr;
    if (!::CreateDecompressor(COMPRESS_ALGORITHM_XPRESS_HUFF, nullptr, &hDecomp)) {
      ShowError(L"初始化 Windows 解压组件失败。");
      return 1;
    }

    SIZE_T actualSize = 0;
    BOOL dOk = ::Decompress(hDecomp, compBuf.data(),
                            static_cast<SIZE_T>(footer.compressedSize),
                            rawBuf.data(),
                            static_cast<SIZE_T>(footer.uncompressedSize),
                            &actualSize);
    ::CloseDecompressor(hDecomp);
    compBuf.clear();
    compBuf.shrink_to_fit();

    if (!dOk || actualSize != static_cast<SIZE_T>(footer.uncompressedSize)) {
      ShowError(L"解压内置运行包失败，文件可能已损坏。");
      return 1;
    }

    std::wstring tmpDir = runtimeDir + L".tmp_" + std::to_wstring(::GetCurrentProcessId());
    DeleteDirectoryRecursive(tmpDir);
    if (!EnsureDirectories(tmpDir)) {
      ShowError(L"无法创建临时解压目录：" + tmpDir);
      return 1;
    }

    std::wstring extractErr;
    if (!ExtractArchive(rawBuf.data(), rawBuf.size(), tmpDir, extractErr)) {
      DeleteDirectoryRecursive(tmpDir);
      ShowError(extractErr);
      return 1;
    }

    rawBuf.clear();
    rawBuf.shrink_to_fit();

    const char readyData[] = "ok\n";
    if (!WriteAllBytes(tmpDir + L"\\.ready",
                       reinterpret_cast<const uint8_t*>(readyData),
                       sizeof(readyData) - 1)) {
      DeleteDirectoryRecursive(tmpDir);
      ShowError(L"写入缓存完成标记失败。");
      return 1;
    }

    if (DirExists(runtimeDir) && (!FileExists(readyFile) || !FileExists(targetExe))) {
      DeleteDirectoryRecursive(runtimeDir);
    }

    if (!::MoveFileExW(tmpDir.c_str(), runtimeDir.c_str(), 0)) {
      DeleteDirectoryRecursive(tmpDir);
      if (!FileExists(readyFile) || !FileExists(targetExe)) {
        ShowError(L"无法提交运行目录：" + runtimeDir);
        return 1;
      }
    }

    CleanupOldRuntimes(baseDir, runtimeLeaf);
  } else {
    ::CloseHandle(hSelf);
    hSelf = INVALID_HANDLE_VALUE;
  }

  std::wstring extraArgs = GetRawArgsAfterExe();
  std::wstring cmdLine = QuoteArg(targetExe);
  // The extracted runtime needs the path of the managed outer package so its
  // in-app updater can atomically replace that EXE and relaunch it.
  ::SetEnvironmentVariableW(L"AVP_PACKAGE_EXE", selfPath.c_str());
  if (!HasMediaRootArg()) {
    std::wstring exeDir = ParentDir(selfPath);
    std::wstring mediaRoot = DetectMediaRoot(exeDir);
    // Supply the packaged default only as a low-priority fallback. Injecting
    // it as a command-line argument would override a media root explicitly
    // chosen and saved in the app's settings.
    ::SetEnvironmentVariableW(L"AV_MEDIA_ROOT", mediaRoot.c_str());
  }
  if (!extraArgs.empty()) {
    cmdLine += L" " + extraArgs;
  }

  STARTUPINFOW si{};
  si.cb = sizeof(si);
  PROCESS_INFORMATION pi{};
  std::vector<wchar_t> cmdBuf(cmdLine.begin(), cmdLine.end());
  cmdBuf.push_back(L'\0');

  BOOL started = ::CreateProcessW(
      targetExe.c_str(), cmdBuf.data(), nullptr, nullptr, FALSE, 0, nullptr,
      runtimeDir.c_str(), &si, &pi);
  if (!started) {
    DWORD err = ::GetLastError();
    ShowError(L"启动核心程序失败，错误码：" + std::to_wstring(err));
    return 1;
  }

  ::CloseHandle(pi.hThread);
  ::CloseHandle(pi.hProcess);
  return 0;
}
