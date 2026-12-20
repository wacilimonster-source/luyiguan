import 'dart:ffi';
import 'dart:io';

import 'package:ffi/ffi.dart';

// Win32 SHFILEOPSTRUCTW layout on x64 Windows (matches shell32.dll SHFileOperationW).
final class _ShFileOpStructW extends Struct {
  external Pointer<Void> hwnd;

  @Uint32()
  external int wFunc;

  external Pointer<Utf16> pFrom;
  external Pointer<Utf16> pTo;

  @Uint16()
  external int fFlags;

  @Int32()
  external int fAnyOperationsAborted;

  external Pointer<Void> hNameMappings;
  external Pointer<Utf16> lpszProgressTitle;
}

typedef _SHFileOperationWNative = Int32 Function(Pointer<_ShFileOpStructW>);
typedef _SHFileOperationWDart = int Function(Pointer<_ShFileOpStructW>);

/// Sends a file or directory to the Windows Recycle Bin silently without popping up
/// any console window or confirmation dialog.
class WinRecycleBin {
  static _SHFileOperationWDart? _shFileOp;

  static _SHFileOperationWDart _load() {
    if (_shFileOp != null) return _shFileOp!;
    final shell32 = DynamicLibrary.open('shell32.dll');
    _shFileOp = shell32
        .lookupFunction<_SHFileOperationWNative, _SHFileOperationWDart>(
      'SHFileOperationW',
    );
    return _shFileOp!;
  }

  static Future<void> moveToRecycleBin(String absPath) async {
    if (!Platform.isWindows) {
      throw UnsupportedError('WinRecycleBin is only available on Windows');
    }
    final normalized = absPath.replaceAll('/', r'\');
    Object? lastErr;
    for (var attempt = 0; attempt < 3; attempt++) {
      try {
        _callOnce(normalized);
        return;
      } catch (e) {
        lastErr = e;
        if (attempt < 2) {
          await Future.delayed(const Duration(milliseconds: 250));
        }
      }
    }
    throw lastErr ?? FileSystemException('移入回收站失败', absPath);
  }

  static void _callOnce(String absPath) {
    final fn = _load();
    // Double-NUL terminated UTF-16 string required by SHFileOperationW
    final units = '$absPath\u0000\u0000'.codeUnits;
    final pFrom = calloc<Uint16>(units.length);
    final op = calloc<_ShFileOpStructW>();
    try {
      for (var i = 0; i < units.length; i++) {
        pFrom[i] = units[i];
      }
      op.ref.hwnd = nullptr;
      op.ref.wFunc = 3; // FO_DELETE
      op.ref.pFrom = pFrom.cast<Utf16>();
      op.ref.pTo = nullptr;
      // FOF_ALLOWUNDO(0x40) | FOF_NOCONFIRMATION(0x10) | FOF_NOERRORUI(0x400) | FOF_SILENT(0x04)
      op.ref.fFlags = 0x0040 | 0x0010 | 0x0400 | 0x0004;
      op.ref.fAnyOperationsAborted = 0;
      op.ref.hNameMappings = nullptr;
      op.ref.lpszProgressTitle = nullptr;

      final res = fn(op);
      if (res != 0 || op.ref.fAnyOperationsAborted != 0) {
        throw FileSystemException('移入回收站失败（错误码 $res）', absPath);
      }
    } finally {
      calloc.free(pFrom);
      calloc.free(op);
    }
  }
}
