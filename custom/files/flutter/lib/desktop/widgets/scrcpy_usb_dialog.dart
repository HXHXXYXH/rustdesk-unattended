import 'dart:async';
import 'dart:convert';
import 'dart:ffi' hide Size;
import 'dart:io';

import 'package:ffi/ffi.dart';
import 'package:file_picker/file_picker.dart';
import 'package:flutter/material.dart';
import 'package:url_launcher/url_launcher_string.dart';

// ---------------------------------------------------------------------------
// Native Win32 CreateProcessW(CREATE_NO_WINDOW) helper:
// Completely prevents flashing Windows Terminal / conhost black boxes on
// adb.exe & powershell.exe, AND prevents scrcpy.exe (SUBSYSTEM:CONSOLE) from
// opening a permanent black console window while keeping its SDL2 GUI window
// fully visible and cleanly closeable via WM_CLOSE (--power-off-on-close).
// ---------------------------------------------------------------------------

final class _WinSecurityAttributes extends Struct {
  @Uint32()
  external int nLength;
  external Pointer<Void> lpSecurityDescriptor;
  @Int32()
  external int bInheritHandle;
}

final class _WinProcessInformation extends Struct {
  @IntPtr()
  external int hProcess;
  @IntPtr()
  external int hThread;
  @Uint32()
  external int dwProcessId;
  @Uint32()
  external int dwThreadId;
}

final class _WinStartupInfoW extends Struct {
  @Uint32()
  external int cb;
  external Pointer<Utf16> lpReserved;
  external Pointer<Utf16> lpDesktop;
  external Pointer<Utf16> lpTitle;
  @Uint32()
  external int dwX;
  @Uint32()
  external int dwY;
  @Uint32()
  external int dwXSize;
  @Uint32()
  external int dwYSize;
  @Uint32()
  external int dwXCountChars;
  @Uint32()
  external int dwYCountChars;
  @Uint32()
  external int dwFillAttribute;
  @Uint32()
  external int dwFlags;
  @Uint16()
  external int wShowWindow;
  @Uint16()
  external int cbReserved2;
  external Pointer<Uint8> lpReserved2;
  @IntPtr()
  external int hStdInput;
  @IntPtr()
  external int hStdOutput;
  @IntPtr()
  external int hStdError;
}

typedef _CreateFileWNative = IntPtr Function(
  Pointer<Utf16>,
  Uint32,
  Uint32,
  Pointer<_WinSecurityAttributes>,
  Uint32,
  Uint32,
  IntPtr,
);
typedef _CreateFileWDart = int Function(
  Pointer<Utf16>,
  int,
  int,
  Pointer<_WinSecurityAttributes>,
  int,
  int,
  int,
);

typedef _CreateProcessWNative = Int32 Function(
  Pointer<Utf16>,
  Pointer<Utf16>,
  Pointer<Void>,
  Pointer<Void>,
  Int32,
  Uint32,
  Pointer<Void>,
  Pointer<Utf16>,
  Pointer<_WinStartupInfoW>,
  Pointer<_WinProcessInformation>,
);
typedef _CreateProcessWDart = int Function(
  Pointer<Utf16>,
  Pointer<Utf16>,
  Pointer<Void>,
  Pointer<Void>,
  int,
  int,
  Pointer<Void>,
  Pointer<Utf16>,
  Pointer<_WinStartupInfoW>,
  Pointer<_WinProcessInformation>,
);

typedef _WaitForSingleObjectNative = Uint32 Function(IntPtr, Uint32);
typedef _WaitForSingleObjectDart = int Function(int, int);

typedef _GetExitCodeProcessNative = Int32 Function(IntPtr, Pointer<Uint32>);
typedef _GetExitCodeProcessDart = int Function(int, Pointer<Uint32>);

typedef _TerminateProcessNative = Int32 Function(IntPtr, Uint32);
typedef _TerminateProcessDart = int Function(int, int);

typedef _CloseHandleNative = Int32 Function(IntPtr);
typedef _CloseHandleDart = int Function(int);

typedef _GetLastErrorNative = Uint32 Function();
typedef _GetLastErrorDart = int Function();

typedef _FindWindowWNative = IntPtr Function(Pointer<Utf16>, Pointer<Utf16>);
typedef _FindWindowWDart = int Function(Pointer<Utf16>, Pointer<Utf16>);

typedef _PostMessageWNative = Int32 Function(IntPtr, Uint32, IntPtr, IntPtr);
typedef _PostMessageWDart = int Function(int, int, int, int);

class _HiddenRunResult {
  final int exitCode;
  final String stdout;
  final String stderr;

  const _HiddenRunResult({
    required this.exitCode,
    required this.stdout,
    required this.stderr,
  });
}

class _WinChildHandle {
  final int _hProcess;
  final int pid;
  final String windowTitle;
  final String logFilePath;
  final Completer<int> _exitCompleter = Completer<int>();
  Timer? _pollTimer;
  bool _closed = false;

  _WinChildHandle({
    required int hProcess,
    required this.pid,
    required this.windowTitle,
    required this.logFilePath,
  }) : _hProcess = hProcess {
    _pollTimer = Timer.periodic(const Duration(milliseconds: 250), (_) {
      _checkExited();
    });
  }

  Future<int> get exitCode => _exitCompleter.future;

  bool _checkExited() {
    if (_closed) return true;
    final waitRes = _WinHiddenProcess._waitForSingleObject(_hProcess, 0);
    if (waitRes == _WinHiddenProcess._waitObject0) {
      final code = _WinHiddenProcess._readExitCode(_hProcess);
      _closeNativeHandle();
      if (!_exitCompleter.isCompleted) {
        _exitCompleter.complete(code);
      }
      return true;
    }
    return false;
  }

  List<String> readRecentLogs() {
    try {
      final f = File(logFilePath);
      if (!f.existsSync()) return const [];
      final raw = const Utf8Decoder(allowMalformed: true)
          .convert(f.readAsBytesSync());
      final lines = raw
          .split(RegExp(r'\r?\n'))
          .map((e) => e.trim())
          .where((e) => e.isNotEmpty)
          .toList();
      if (lines.length > 20) {
        return lines.sublist(lines.length - 20);
      }
      return lines;
    } catch (_) {
      return const [];
    }
  }

  Future<void> stopGracefully() async {
    if (_closed) return;
    // Try sending WM_CLOSE to scrcpy's SDL2 window first so --power-off-on-close runs cleanly.
    if (windowTitle.isNotEmpty) {
      _WinHiddenProcess._postCloseByTitle(windowTitle);
      final deadline = DateTime.now().add(const Duration(milliseconds: 900));
      while (!_closed && DateTime.now().isBefore(deadline)) {
        if (_checkExited()) return;
        await Future<void>.delayed(const Duration(milliseconds: 50));
      }
    }
    if (!_closed) {
      _WinHiddenProcess._terminateProcess(_hProcess, 1);
      _closeNativeHandle();
      if (!_exitCompleter.isCompleted) {
        _exitCompleter.complete(1);
      }
    }
  }

  void _closeNativeHandle() {
    if (_closed) return;
    _closed = true;
    _pollTimer?.cancel();
    _pollTimer = null;
    _WinHiddenProcess._closeHandle(_hProcess);
    // Clean up temporary log file after brief delay so exit handler can inspect it first.
    Future<void>.delayed(const Duration(seconds: 2), () {
      try {
        final f = File(logFilePath);
        if (f.existsSync()) f.deleteSync();
      } catch (_) {}
    });
  }
}

class _WinHiddenProcess {
  static const int _genericRead = 0x80000000;
  static const int _genericWrite = 0x40000000;
  static const int _fileShareAll = 0x00000001 | 0x00000002 | 0x00000004;
  static const int _createAlways = 2;
  static const int _openExisting = 3;
  static const int _fileAttributeNormal = 0x00000080;
  static const int _startfUseShowWindow = 0x00000001;
  static const int _startfUseStdHandles = 0x00000100;
  static const int _swHide = 0;
  static const int _createNoWindow = 0x08000000;
  static const int _waitObject0 = 0x00000000;
  static const int _wmClose = 0x0010;

  static int _seq = 0;
  static bool _loaded = false;
  static late final _CreateFileWDart _createFileW;
  static late final _CreateProcessWDart _createProcessW;
  static late final _WaitForSingleObjectDart _waitForSingleObject;
  static late final _GetExitCodeProcessDart _getExitCodeProcess;
  static late final _TerminateProcessDart _terminateProcess;
  static late final _CloseHandleDart _closeHandle;
  static late final _GetLastErrorDart _getLastError;
  static late final _FindWindowWDart _findWindowW;
  static late final _PostMessageWDart _postMessageW;

  static void _ensureLoaded() {
    if (_loaded) return;
    final k32 = DynamicLibrary.open('kernel32.dll');
    _createFileW = k32
        .lookup<NativeFunction<_CreateFileWNative>>('CreateFileW')
        .asFunction();
    _createProcessW = k32
        .lookup<NativeFunction<_CreateProcessWNative>>('CreateProcessW')
        .asFunction();
    _waitForSingleObject = k32
        .lookup<NativeFunction<_WaitForSingleObjectNative>>(
            'WaitForSingleObject')
        .asFunction();
    _getExitCodeProcess = k32
        .lookup<NativeFunction<_GetExitCodeProcessNative>>('GetExitCodeProcess')
        .asFunction();
    _terminateProcess = k32
        .lookup<NativeFunction<_TerminateProcessNative>>('TerminateProcess')
        .asFunction();
    _closeHandle = k32
        .lookup<NativeFunction<_CloseHandleNative>>('CloseHandle')
        .asFunction();
    _getLastError = k32
        .lookup<NativeFunction<_GetLastErrorNative>>('GetLastError')
        .asFunction();
    final u32 = DynamicLibrary.open('user32.dll');
    _findWindowW = u32
        .lookup<NativeFunction<_FindWindowWNative>>('FindWindowW')
        .asFunction();
    _postMessageW = u32
        .lookup<NativeFunction<_PostMessageWNative>>('PostMessageW')
        .asFunction();
    _loaded = true;
  }

  static String _quoteArg(String arg) {
    if (arg.isEmpty) return '""';
    final needsQuotes =
        arg.contains(RegExp(r'[\s"\t\r\n]'));
    if (!needsQuotes) return arg;
    final sb = StringBuffer('"');
    int backslashes = 0;
    for (int i = 0; i < arg.length; i++) {
      final ch = arg[i];
      if (ch == '\\') {
        backslashes++;
      } else if (ch == '"') {
        sb.write('\\' * (backslashes * 2 + 1));
        sb.write('"');
        backslashes = 0;
      } else {
        if (backslashes > 0) {
          sb.write('\\' * backslashes);
          backslashes = 0;
        }
        sb.write(ch);
      }
    }
    if (backslashes > 0) {
      sb.write('\\' * (backslashes * 2));
    }
    sb.write('"');
    return sb.toString();
  }

  static String _buildCommandLine(String executable, List<String> args) {
    final parts = <String>[
      '"${executable.replaceAll('"', '')}"',
      ...args.map(_quoteArg),
    ];
    return parts.join(' ');
  }

  static int _openInheritableFile(
    String path,
    int desiredAccess,
    int creationDisposition,
    Pointer<_WinSecurityAttributes> sa,
  ) {
    final pPath = path.toNativeUtf16();
    try {
      return _createFileW(
        pPath,
        desiredAccess,
        _fileShareAll,
        sa,
        creationDisposition,
        _fileAttributeNormal,
        0,
      );
    } finally {
      calloc.free(pPath);
    }
  }

  static bool _isValidHandle(int h) => h != 0 && h != -1;

  static int _readExitCode(int hProcess) {
    final codePtr = calloc<Uint32>();
    try {
      final ok = _getExitCodeProcess(hProcess, codePtr);
      return ok != 0 ? codePtr.value : -1;
    } finally {
      calloc.free(codePtr);
    }
  }

  static void _postCloseByTitle(String title) {
    _ensureLoaded();
    final pTitle = title.toNativeUtf16();
    try {
      final hwnd = _findWindowW(nullptr, pTitle);
      if (hwnd != 0) {
        _postMessageW(hwnd, _wmClose, 0, 0);
      }
    } finally {
      calloc.free(pTitle);
    }
  }

  static String _nextTempPath(String tag) {
    _seq++;
    final tmp = Platform.environment['TEMP'] ??
        Platform.environment['TMP'] ??
        Directory.systemTemp.path;
    return '$tmp\\rd_${tag}_${DateTime.now().millisecondsSinceEpoch}_$_seq.tmp';
  }

  /// Runs a short-lived console executable (adb.exe / powershell.exe) with
  /// CREATE_NO_WINDOW + SW_HIDE so zero black boxes flash on screen.
  static Future<_HiddenRunResult> runHidden(
    String executable,
    List<String> args, {
    String? workingDirectory,
    Duration timeout = const Duration(seconds: 15),
  }) async {
    _ensureLoaded();
    final outPath = _nextTempPath('out');
    final errPath = _nextTempPath('err');

    final sa = calloc<_WinSecurityAttributes>();
    final si = calloc<_WinStartupInfoW>();
    final pi = calloc<_WinProcessInformation>();
    final pCmd = _buildCommandLine(executable, args).toNativeUtf16();
    final pWorkDir =
        (workingDirectory != null && workingDirectory.isNotEmpty)
            ? workingDirectory.toNativeUtf16()
            : nullptr;

    int hIn = -1;
    int hOut = -1;
    int hErr = -1;
    int hProcess = 0;

    try {
      sa.ref.nLength = sizeOf<_WinSecurityAttributes>();
      sa.ref.lpSecurityDescriptor = nullptr;
      sa.ref.bInheritHandle = 1;

      hIn = _openInheritableFile('NUL', _genericRead, _openExisting, sa);
      hOut = _openInheritableFile(outPath, _genericWrite, _createAlways, sa);
      hErr = _openInheritableFile(errPath, _genericWrite, _createAlways, sa);

      si.ref.cb = sizeOf<_WinStartupInfoW>();
      si.ref.dwFlags = _startfUseStdHandles | _startfUseShowWindow;
      si.ref.wShowWindow = _swHide;
      si.ref.hStdInput = _isValidHandle(hIn) ? hIn : 0;
      si.ref.hStdOutput = _isValidHandle(hOut) ? hOut : 0;
      si.ref.hStdError = _isValidHandle(hErr) ? hErr : 0;

      final created = _createProcessW(
        nullptr,
        pCmd,
        nullptr,
        nullptr,
        1, // bInheritHandles = TRUE
        _createNoWindow,
        nullptr,
        pWorkDir,
        si,
        pi,
      );

      if (created == 0) {
        final err = _getLastError();
        throw ProcessException(
          executable,
          args,
          'CreateProcessW failed (Win32 error $err)',
          err,
        );
      }

      hProcess = pi.ref.hProcess;
      if (_isValidHandle(pi.ref.hThread)) {
        _closeHandle(pi.ref.hThread);
      }
      // Close parent's copies of redirected handles immediately so only child holds them.
      if (_isValidHandle(hIn)) {
        _closeHandle(hIn);
        hIn = -1;
      }
      if (_isValidHandle(hOut)) {
        _closeHandle(hOut);
        hOut = -1;
      }
      if (_isValidHandle(hErr)) {
        _closeHandle(hErr);
        hErr = -1;
      }
    } finally {
      if (_isValidHandle(hIn)) _closeHandle(hIn);
      if (_isValidHandle(hOut)) _closeHandle(hOut);
      if (_isValidHandle(hErr)) _closeHandle(hErr);
      calloc.free(pCmd);
      if (pWorkDir != nullptr) calloc.free(pWorkDir);
      calloc.free(sa);
      calloc.free(si);
      calloc.free(pi);
    }

    try {
      final deadline = DateTime.now().add(timeout);
      while (true) {
        final waitRes = _waitForSingleObject(hProcess, 0);
        if (waitRes == _waitObject0) {
          break;
        }
        if (DateTime.now().isAfter(deadline)) {
          _terminateProcess(hProcess, 1);
          throw TimeoutException('Process timed out: $executable', timeout);
        }
        await Future<void>.delayed(const Duration(milliseconds: 25));
      }

      final exitCode = _readExitCode(hProcess);
      String readUtf8File(String path) {
        try {
          final f = File(path);
          if (!f.existsSync()) return '';
          return const Utf8Decoder(allowMalformed: true)
              .convert(f.readAsBytesSync());
        } catch (_) {
          return '';
        }
      }

      return _HiddenRunResult(
        exitCode: exitCode,
        stdout: readUtf8File(outPath),
        stderr: readUtf8File(errPath),
      );
    } finally {
      if (_isValidHandle(hProcess)) {
        _closeHandle(hProcess);
      }
      try {
        final f1 = File(outPath);
        if (f1.existsSync()) f1.deleteSync();
      } catch (_) {}
      try {
        final f2 = File(errPath);
        if (f2.existsSync()) f2.deleteSync();
      } catch (_) {}
    }
  }

  /// Launches a console-subsystem GUI app (scrcpy.exe) with CREATE_NO_WINDOW
  /// ONLY (without SW_HIDE), suppressing the black terminal window completely
  /// while letting scrcpy's real Android screen window open normally.
  static _WinChildHandle startNoConsole(
    String executable,
    List<String> args, {
    String? workingDirectory,
    required String windowTitle,
  }) {
    _ensureLoaded();
    final logPath = _nextTempPath('scrcpy');

    final sa = calloc<_WinSecurityAttributes>();
    final si = calloc<_WinStartupInfoW>();
    final pi = calloc<_WinProcessInformation>();
    final pCmd = _buildCommandLine(executable, args).toNativeUtf16();
    final pWorkDir =
        (workingDirectory != null && workingDirectory.isNotEmpty)
            ? workingDirectory.toNativeUtf16()
            : nullptr;

    int hIn = -1;
    int hLog = -1;

    try {
      sa.ref.nLength = sizeOf<_WinSecurityAttributes>();
      sa.ref.lpSecurityDescriptor = nullptr;
      sa.ref.bInheritHandle = 1;

      hIn = _openInheritableFile('NUL', _genericRead, _openExisting, sa);
      hLog = _openInheritableFile(logPath, _genericWrite, _createAlways, sa);

      si.ref.cb = sizeOf<_WinStartupInfoW>();
      // Intentionally omit STARTF_USESHOWWINDOW/SW_HIDE so scrcpy's SDL2 GUI window displays normally.
      si.ref.dwFlags = _startfUseStdHandles;
      si.ref.hStdInput = _isValidHandle(hIn) ? hIn : 0;
      si.ref.hStdOutput = _isValidHandle(hLog) ? hLog : 0;
      si.ref.hStdError = _isValidHandle(hLog) ? hLog : 0;

      final created = _createProcessW(
        nullptr,
        pCmd,
        nullptr,
        nullptr,
        1,
        _createNoWindow,
        nullptr,
        pWorkDir,
        si,
        pi,
      );

      if (created == 0) {
        final err = _getLastError();
        try {
          final f = File(logPath);
          if (f.existsSync()) f.deleteSync();
        } catch (_) {}
        throw ProcessException(
          executable,
          args,
          'CreateProcessW failed (Win32 error $err)',
          err,
        );
      }

      if (_isValidHandle(pi.ref.hThread)) {
        _closeHandle(pi.ref.hThread);
      }
      return _WinChildHandle(
        hProcess: pi.ref.hProcess,
        pid: pi.ref.dwProcessId,
        windowTitle: windowTitle,
        logFilePath: logPath,
      );
    } finally {
      if (_isValidHandle(hIn)) _closeHandle(hIn);
      if (_isValidHandle(hLog)) _closeHandle(hLog);
      calloc.free(pCmd);
      if (pWorkDir != nullptr) calloc.free(pWorkDir);
      calloc.free(sa);
      calloc.free(si);
      calloc.free(pi);
    }
  }
}

/// Windows-only integrated USB Android privacy control panel powered by official scrcpy + adb.
/// Provides multi-device targeting (`-s <serial>`), per-device session tracking, active RustDesk
/// privacy-session conflict guard, Mainland China GitHub mirror auto-failover download with
/// official SHA-256 verification, 1-click RustDesk permanent MediaProjection grant
/// (`PROJECT_MEDIA allow`), and 1-click Shizuku activation over USB.
Future<void> showScrcpyUsbControlDialog(BuildContext context) async {
  if (!Platform.isWindows) return;
  await showDialog<void>(
    context: context,
    builder: (ctx) => const _ScrcpyUsbControlDialog(),
  );
}

class _MirrorPreset {
  final String id;
  final String label;
  final String prefix; // '' for direct GitHub

  const _MirrorPreset(this.id, this.label, this.prefix);
}

class _ResolvedScrcpyRelease {
  final String tag;
  final String assetName;
  final String downloadUrl;
  final String? sha256Url;
  final String? expectedSha256;

  const _ResolvedScrcpyRelease({
    required this.tag,
    required this.assetName,
    required this.downloadUrl,
    this.sha256Url,
    this.expectedSha256,
  });
}

class _AdbDevice {
  final String serial;
  final String state;
  final String model;
  final bool isUsb;

  const _AdbDevice({
    required this.serial,
    required this.state,
    required this.model,
    required this.isUsb,
  });

  bool get isOnline => state == 'device';

  String get stateLabel {
    switch (state) {
      case 'device':
        return '在线';
      case 'unauthorized':
        return '未授权（请在手机点允许）';
      case 'offline':
        return '离线';
      default:
        return state;
    }
  }

  String get transportLabel => isUsb ? 'USB' : '无线/模拟器';

  String get displayName =>
      model.isNotEmpty ? '$model ($serial)' : serial;

  String get asciiWindowTitle {
    final raw = model.isNotEmpty ? 'scrcpy - $model [$serial]' : 'scrcpy [$serial]';
    final safe = raw.replaceAll(RegExp(r'[^A-Za-z0-9._ \-\[\]():]'), '_');
    return safe.isEmpty ? 'scrcpy' : safe;
  }
}

class _RunningScrcpySession {
  final String serial;
  final String label;
  final _WinChildHandle handle;

  _RunningScrcpySession({
    required this.serial,
    required this.label,
    required this.handle,
  });

  List<String> get recentLogs => handle.readRecentLogs();
}

class _RemoteConflictInfo {
  final bool rustdeskActive;
  final bool externalScrcpyActive;

  const _RemoteConflictInfo({
    required this.rustdeskActive,
    required this.externalScrcpyActive,
  });
}

class _ScrcpyUsbControlDialog extends StatefulWidget {
  const _ScrcpyUsbControlDialog({Key? key}) : super(key: key);

  @override
  State<_ScrcpyUsbControlDialog> createState() =>
      _ScrcpyUsbControlDialogState();
}

class _ScrcpyUsbControlDialogState extends State<_ScrcpyUsbControlDialog> {
  static const String _pinnedVersion = 'v5.1';
  static const String _pinnedAssetName = 'scrcpy-win64-v5.1.zip';
  static const String _pinnedDownloadUrl =
      'https://github.com/Genymobile/scrcpy/releases/download/v5.1/scrcpy-win64-v5.1.zip';
  static const String _pinnedSha256Url =
      'https://github.com/Genymobile/scrcpy/releases/download/v5.1/SHA256SUMS.txt';
  static const String _pinnedSha256 =
      'c605b06a5875f54dcceecc499dcee0eca0e3102ecfacf738660c12dbcbdc78d4';

  static const List<_MirrorPreset> _chinaMirrors = [
    _MirrorPreset(
        'gh-proxy.com', 'gh-proxy.com（大陆加速）', 'https://gh-proxy.com/'),
    _MirrorPreset(
        'gh-proxy.org', 'gh-proxy.org（大陆加速）', 'https://gh-proxy.org/'),
    _MirrorPreset(
        'hk.gh-proxy.com', 'hk.gh-proxy.com（香港节点）', 'https://hk.gh-proxy.com/'),
    _MirrorPreset('edgeone.gh-proxy.com', 'edgeone.gh-proxy.com（EdgeOne 节点）',
        'https://edgeone.gh-proxy.com/'),
    _MirrorPreset('wget.la', 'wget.la（大陆加速）', 'https://wget.la/'),
    _MirrorPreset('gh.llkk.cc', 'gh.llkk.cc（大陆加速）', 'https://gh.llkk.cc/'),
  ];

  // Shared across dialog open/close so we track active scrcpy instances per device serial
  // and prevent duplicate competing launches on the same phone.
  static final Map<String, _RunningScrcpySession> _runningSessions =
      <String, _RunningScrcpySession>{};

  final TextEditingController _pathCtrl = TextEditingController();
  final TextEditingController _customMirrorCtrl = TextEditingController();

  String _selectedMirrorId = 'auto';
  bool _turnScreenOff = true;
  bool _stayAwake = true;
  bool _powerOffOnClose = true;
  // Default to no-audio to avoid AudioRecord conflict with active RustDesk sessions and Android < 11 errors.
  bool _noAudio = true;

  bool _busy = false;
  bool _downloading = false;
  bool _downloadCancelled = false;
  double? _downloadProgress;
  HttpClient? _activeHttpClient;

  String _status = '正在检测本地 scrcpy 与 USB 安卓设备...';
  List<_AdbDevice> _devices = const [];
  String? _selectedSerial;

  static String get _defaultInstallDir {
    final localAppData = Platform.environment['LOCALAPPDATA'] ??
        Platform.environment['USERPROFILE'] ??
        'C:\\';
    return '$localAppData\\RustDesk\\scrcpy';
  }

  _AdbDevice? get _selectedDevice {
    if (_selectedSerial == null) return null;
    for (final d in _devices) {
      if (d.serial == _selectedSerial) return d;
    }
    return null;
  }

  bool get _selectedHasRunningScrcpy =>
      _selectedSerial != null && _runningSessions.containsKey(_selectedSerial);

  @override
  void initState() {
    super.initState();
    _detectEnvironment();
  }

  @override
  void dispose() {
    _downloadCancelled = true;
    try {
      _activeHttpClient?.close(force: true);
    } catch (_) {}
    _pathCtrl.dispose();
    _customMirrorCtrl.dispose();
    super.dispose();
  }

  void _setStatus(String message, {double? progress}) {
    if (!mounted) return;
    setState(() {
      _status = message;
      _downloadProgress = progress;
    });
  }

  Future<String?> _findScrcpyExe() async {
    final candidates = <String>[];
    final manual = _pathCtrl.text.trim();
    if (manual.isNotEmpty) {
      candidates.add(manual);
    }

    final exeDir = File(Platform.resolvedExecutable).parent.path;
    candidates.addAll([
      '$_defaultInstallDir\\scrcpy.exe',
      '$exeDir\\scrcpy\\scrcpy.exe',
      '$exeDir\\scrcpy.exe',
      'C:\\scrcpy\\scrcpy.exe',
    ]);

    final userProfile = Platform.environment['USERPROFILE'];
    if (userProfile != null && userProfile.isNotEmpty) {
      candidates.add('$userProfile\\Desktop\\scrcpy\\scrcpy.exe');
      for (final base in [
        '$userProfile\\Desktop',
        '$userProfile\\Downloads',
        _defaultInstallDir,
      ]) {
        try {
          final dir = Directory(base);
          if (dir.existsSync()) {
            for (final entity in dir.listSync(followLinks: false)) {
              if (entity is Directory &&
                  entity.path.toLowerCase().contains('scrcpy')) {
                candidates.add('${entity.path}\\scrcpy.exe');
              }
            }
          }
        } catch (_) {}
      }
    }

    for (final c in candidates) {
      if (File(c).existsSync()) {
        return c;
      }
    }

    // Pure-Dart PATH scan instead of spawning cmd/where.exe (zero flashing console windows).
    final pathEnv = Platform.environment['PATH'] ?? '';
    for (final rawDir in pathEnv.split(';')) {
      final dir = rawDir.trim().replaceAll('"', '');
      if (dir.isEmpty) continue;
      final candidate = dir.endsWith('\\')
          ? '${dir}scrcpy.exe'
          : '$dir\\scrcpy.exe';
      if (File(candidate).existsSync()) {
        return candidate;
      }
    }

    return null;
  }

  String? _findAdbExe(String? scrcpyExe) {
    final candidates = <String>[];
    if (scrcpyExe != null && scrcpyExe.isNotEmpty) {
      final dir = File(scrcpyExe).parent.path;
      candidates.add('$dir\\adb.exe');
    }
    candidates.addAll([
      '$_defaultInstallDir\\adb.exe',
      'C:\\platform-tools\\adb.exe',
      'C:\\scrcpy\\adb.exe',
    ]);
    for (final c in candidates) {
      if (File(c).existsSync()) return c;
    }
    return null;
  }

  List<_AdbDevice> _parseAdbDevicesLong(String stdoutText) {
    final parsed = <_AdbDevice>[];
    final seen = <String>{};
    for (final rawLine in stdoutText.split(RegExp(r'\r?\n'))) {
      final line = rawLine.trim();
      if (line.isEmpty ||
          line.startsWith('List of devices') ||
          line.startsWith('* daemon')) {
        continue;
      }
      final parts = line.split(RegExp(r'\s+'));
      if (parts.length < 2) continue;
      final serial = parts[0];
      if (!seen.add(serial)) continue;
      final state = parts[1];
      String model = '';
      for (final token in parts.skip(2)) {
        if (token.startsWith('model:')) {
          model = token.substring(6).replaceAll('_', ' ');
          break;
        }
      }
      final isUsb = !serial.contains(':') && !serial.startsWith('emulator-');
      parsed.add(_AdbDevice(
        serial: serial,
        state: state,
        model: model,
        isUsb: isUsb,
      ));
    }
    return parsed;
  }

  String? _pickDefaultSerial(List<_AdbDevice> devices, String? current) {
    if (current != null && devices.any((d) => d.serial == current)) {
      return current;
    }
    for (final d in devices) {
      if (d.isOnline && d.isUsb) return d.serial;
    }
    for (final d in devices) {
      if (d.isOnline) return d.serial;
    }
    return devices.isNotEmpty ? devices.first.serial : null;
  }

  Future<void> _detectEnvironment() async {
    setState(() {
      _busy = true;
      _downloadProgress = null;
      _status = '正在检测本地 scrcpy 与 USB 设备...';
    });
    final found = await _findScrcpyExe();
    if (found != null && _pathCtrl.text.trim() != found) {
      _pathCtrl.text = found;
    }
    await _refreshDevices(found);
  }

  Future<void> _refreshDevices([String? knownScrcpy]) async {
    final scrcpy = knownScrcpy ?? await _findScrcpyExe();
    final adb = _findAdbExe(scrcpy);
    List<_AdbDevice> devices = const [];
    String msg;

    if (scrcpy == null) {
      msg = '未检测到 scrcpy.exe，可选择下载源后点击「自动下载官方 scrcpy」（默认启用中国大陆加速镜像 + SHA-256 校验）。';
    } else if (adb == null) {
      msg = '已找到 scrcpy，但同目录未发现 adb.exe。';
    } else {
      try {
        final res = await _WinHiddenProcess.runHidden(
          adb,
          ['devices', '-l'],
          workingDirectory: File(adb).parent.path,
          timeout: const Duration(seconds: 6),
        );
        devices = _parseAdbDevicesLong(res.stdout);
        final onlineCount = devices.where((d) => d.isOnline).length;
        if (devices.isEmpty) {
          msg = 'scrcpy 已就绪，但未检测到 USB/ADB 安卓设备（请确认数据线已插稳并开启 USB 调试）。';
        } else if (onlineCount == 0) {
          msg = '检测到 ${devices.length} 台设备但均未就绪（请在手机屏幕确认「始终允许 USB 调试」后点右侧刷新）。';
        } else if (devices.length == 1) {
          msg = '已就绪：检测到 1 台在线设备（${devices.first.displayName}）。';
        } else {
          msg =
              '已就绪：检测到 ${devices.length} 台 ADB 设备（$onlineCount 台在线），请在下方选择目标设备（所有命令自动加 -s 精准隔离，互不干扰）。';
        }
      } catch (e) {
        msg = 'ADB 检测异常：$e';
      }
    }

    final nextSerial = _pickDefaultSerial(devices, _selectedSerial);
    if (!mounted) return;
    setState(() {
      _busy = false;
      _downloading = false;
      _downloadProgress = null;
      _devices = devices;
      _selectedSerial = nextSerial;
      _status = msg;
    });
  }

  Future<_RemoteConflictInfo> _inspectDeviceConflicts(
    String adb,
    String serial,
  ) async {
    try {
      final res = await _WinHiddenProcess.runHidden(
        adb,
        [
          '-s',
          serial,
          'shell',
          '(ps -A 2>/dev/null || ps 2>/dev/null) | grep -E "scrcpy|display_power"; echo "===MP==="; dumpsys media_projection 2>/dev/null | grep -i flutter_hbb',
        ],
        workingDirectory: File(adb).parent.path,
        timeout: const Duration(seconds: 3),
      );

      final text = res.stdout;
      final sections = text.split('===MP===');
      final psOut = sections.isNotEmpty ? sections[0].toLowerCase() : '';
      final mpOut = sections.length > 1 ? sections[1].toLowerCase() : '';

      final rustdeskActive = psOut.contains('display_power') ||
          mpOut.contains('com.carriez.flutter_hbb') ||
          mpOut.contains('flutter_hbb');
      final externalScrcpyActive = psOut.contains('scrcpy');

      return _RemoteConflictInfo(
        rustdeskActive: rustdeskActive,
        externalScrcpyActive: externalScrcpyActive,
      );
    } catch (_) {
      return const _RemoteConflictInfo(
        rustdeskActive: false,
        externalScrcpyActive: false,
      );
    }
  }

  Future<String?> _askRustDeskConflictResolution(_AdbDevice device) async {
    return showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: Row(
          children: const [
            Icon(Icons.warning_amber_rounded, color: Colors.orange),
            SizedBox(width: 8),
            Expanded(child: Text('检测到该设备正在 RustDesk 远控/真熄屏中')),
          ],
        ),
        content: SizedBox(
          width: 460,
          child: Text(
            '目标设备 ${device.displayName} 当前已处于 RustDesk 录屏或 Shizuku 自动真熄屏状态。\n\n'
            '如果此时以「物理真熄屏 (-S)」或「关窗自动锁屏」模式叠加启动 scrcpy，两套熄屏控制器会互相抢占屏幕电源（关闭 scrcpy 时还可能误锁屏踢断当前 RustDesk 连接）。\n\n'
            '建议直接保持当前 RustDesk 自动真熄屏，或使用「安全兼容模式」仅做 USB 投屏（不抢占熄屏与锁屏）。',
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop('cancel'),
            child: const Text('取消（推荐）'),
          ),
          OutlinedButton(
            onPressed: () => Navigator.of(ctx).pop('safe'),
            child: const Text('安全兼容模式启动'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop('force'),
            child: const Text('强制按原参数启动'),
          ),
        ],
      ),
    );
  }

  Future<bool> _askExternalScrcpyConflict(_AdbDevice device) async {
    final res = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('检测到该设备已存在运行中的 scrcpy'),
        content: Text(
          '设备 ${device.displayName} 上似乎已有外部 scrcpy-server 在运行。重复启动可能导致双路抢占画面闪退或熄屏状态异常，是否仍要继续启动？',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('取消'),
          ),
          ElevatedButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('仍要启动'),
          ),
        ],
      ),
    );
    return res == true;
  }

  String _normalizeMirrorPrefix(String raw) {
    final trimmed = raw.trim();
    if (trimmed.isEmpty) return '';
    return trimmed.endsWith('/') ? trimmed : '$trimmed/';
  }

  List<_MirrorPreset> _buildMirrorChain() {
    if (_selectedMirrorId == 'auto') {
      return [
        ..._chinaMirrors,
        const _MirrorPreset('direct', 'GitHub 官方直连', ''),
      ];
    }
    if (_selectedMirrorId == 'direct') {
      return const [_MirrorPreset('direct', 'GitHub 官方直连', '')];
    }
    if (_selectedMirrorId == 'custom') {
      final prefix = _normalizeMirrorPrefix(_customMirrorCtrl.text);
      if (prefix.isNotEmpty) {
        return [
          _MirrorPreset('custom', '自定义镜像', prefix),
          ..._chinaMirrors,
          const _MirrorPreset('direct', 'GitHub 官方直连', ''),
        ];
      }
      return [
        ..._chinaMirrors,
        const _MirrorPreset('direct', 'GitHub 官方直连', ''),
      ];
    }
    final picked = _chinaMirrors.firstWhere(
      (m) => m.id == _selectedMirrorId,
      orElse: () => _chinaMirrors.first,
    );
    return [
      picked,
      ..._chinaMirrors.where((m) => m.id != picked.id),
      const _MirrorPreset('direct', 'GitHub 官方直连', ''),
    ];
  }

  String _applyMirror(String prefix, String targetUrl) {
    if (prefix.isEmpty) return targetUrl;
    return '$prefix$targetUrl';
  }

  HttpClient _newHttpClient(Duration connectTimeout) {
    final client = HttpClient()
      ..connectionTimeout = connectTimeout
      ..userAgent = 'RustDesk-Unattended';
    client.findProxy = HttpClient.findProxyFromEnvironment;
    return client;
  }

  Future<_ResolvedScrcpyRelease> _resolveLatestRelease() async {
    const pinned = _ResolvedScrcpyRelease(
      tag: _pinnedVersion,
      assetName: _pinnedAssetName,
      downloadUrl: _pinnedDownloadUrl,
      sha256Url: _pinnedSha256Url,
      expectedSha256: _pinnedSha256,
    );

    final client = _newHttpClient(const Duration(seconds: 4));
    _activeHttpClient = client;
    try {
      final req = await client
          .getUrl(Uri.parse(
              'https://api.github.com/repos/Genymobile/scrcpy/releases/latest'))
          .timeout(const Duration(seconds: 5));
      req.headers.set('Accept', 'application/vnd.github+json');
      final resp = await req.close().timeout(const Duration(seconds: 5));
      if (resp.statusCode != 200) return pinned;

      final body = await resp
          .transform(utf8.decoder)
          .join()
          .timeout(const Duration(seconds: 5));
      final Map<String, dynamic> data =
          jsonDecode(body) as Map<String, dynamic>;
      final tag = (data['tag_name'] as String?) ?? _pinnedVersion;
      final assets = (data['assets'] as List<dynamic>? ?? const []);

      Map<String, dynamic>? zipAsset;
      Map<String, dynamic>? shaAsset;
      for (final item in assets) {
        if (item is Map<String, dynamic>) {
          final name = (item['name'] as String?) ?? '';
          if (zipAsset == null &&
              name.startsWith('scrcpy-win64-') &&
              name.endsWith('.zip')) {
            zipAsset = item;
          } else if (name == 'SHA256SUMS.txt') {
            shaAsset = item;
          }
        }
      }
      if (zipAsset == null) return pinned;

      final assetName = zipAsset['name'] as String;
      final downloadUrl = zipAsset['browser_download_url'] as String;
      final sha256Url = shaAsset?['browser_download_url'] as String?;

      return _ResolvedScrcpyRelease(
        tag: tag,
        assetName: assetName,
        downloadUrl: downloadUrl,
        sha256Url: sha256Url,
        expectedSha256: assetName == _pinnedAssetName ? _pinnedSha256 : null,
      );
    } catch (_) {
      return pinned;
    } finally {
      client.close(force: true);
      if (identical(_activeHttpClient, client)) {
        _activeHttpClient = null;
      }
    }
  }

  Future<String?> _fetchExpectedSha256(
    _ResolvedScrcpyRelease release,
    List<_MirrorPreset> mirrors,
  ) async {
    if (release.expectedSha256 != null && release.expectedSha256!.isNotEmpty) {
      return release.expectedSha256!.toLowerCase();
    }
    final shaUrl = release.sha256Url;
    if (shaUrl == null || shaUrl.isEmpty) return null;

    for (final mirror in mirrors) {
      if (_downloadCancelled) return null;
      final client = _newHttpClient(const Duration(seconds: 6));
      _activeHttpClient = client;
      try {
        final req = await client
            .getUrl(Uri.parse(_applyMirror(mirror.prefix, shaUrl)))
            .timeout(const Duration(seconds: 8));
        req.followRedirects = true;
        req.maxRedirects = 5;
        final resp = await req.close().timeout(const Duration(seconds: 8));
        if (resp.statusCode != 200) continue;
        final text = await resp
            .transform(utf8.decoder)
            .join()
            .timeout(const Duration(seconds: 8));
        for (final line in text.split(RegExp(r'\r?\n'))) {
          final m =
              RegExp(r'^([0-9a-fA-F]{64})\s+\*?(.+)$').firstMatch(line.trim());
          if (m != null && m.group(2)?.trim() == release.assetName) {
            return m.group(1)!.toLowerCase();
          }
        }
      } catch (_) {
        continue;
      } finally {
        client.close(force: true);
        if (identical(_activeHttpClient, client)) {
          _activeHttpClient = null;
        }
      }
    }
    return null;
  }

  Future<void> _downloadFileViaHttp(
    String url,
    File destFile,
    String sourceLabel,
    String assetName,
  ) async {
    final client = _newHttpClient(const Duration(seconds: 8));
    _activeHttpClient = client;
    IOSink? sink;
    try {
      final req = await client
          .getUrl(Uri.parse(url))
          .timeout(const Duration(seconds: 10));
      req.followRedirects = true;
      req.maxRedirects = 5;
      final resp = await req.close().timeout(const Duration(seconds: 12));
      if (resp.statusCode != 200) {
        throw HttpException('HTTP ${resp.statusCode}');
      }

      final total = resp.contentLength;
      if (destFile.existsSync()) {
        try {
          destFile.deleteSync();
        } catch (_) {}
      }
      sink = destFile.openWrite();

      int received = 0;
      bool checkedHeader = false;
      int lastUiMs = 0;

      await for (final chunk in resp.timeout(const Duration(seconds: 15))) {
        if (_downloadCancelled) {
          throw StateError('USER_CANCELLED');
        }
        if (!checkedHeader && chunk.isNotEmpty) {
          if (chunk.length < 2 || chunk[0] != 0x50 || chunk[1] != 0x4B) {
            throw const FormatException('返回内容不是有效 ZIP 压缩包（疑似镜像限流或错误页）');
          }
          checkedHeader = true;
        }
        sink.add(chunk);
        received += chunk.length;

        final nowMs = DateTime.now().millisecondsSinceEpoch;
        if (nowMs - lastUiMs >= 150) {
          lastUiMs = nowMs;
          final mb = (received / (1024 * 1024)).toStringAsFixed(1);
          if (total > 0) {
            final totalMb = (total / (1024 * 1024)).toStringAsFixed(1);
            final ratio = (received / total).clamp(0.0, 1.0);
            final pct = (ratio * 100).toStringAsFixed(0);
            _setStatus(
              '正在通过 [$sourceLabel] 下载 $assetName ($mb / $totalMb MB · $pct%)...',
              progress: ratio,
            );
          } else {
            _setStatus(
              '正在通过 [$sourceLabel] 下载 $assetName ($mb MB)...',
              progress: null,
            );
          }
        }
      }

      await sink.flush();
      await sink.close();
      sink = null;

      if (received < 1024 * 1024) {
        throw FormatException('下载体积异常（仅 $received 字节），已丢弃');
      }
    } finally {
      try {
        await sink?.close();
      } catch (_) {}
      client.close(force: true);
      if (identical(_activeHttpClient, client)) {
        _activeHttpClient = null;
      }
    }
  }

  Future<String> _computeSha256(String filePath) async {
    final escaped = filePath.replaceAll("'", "''");
    final res = await _WinHiddenProcess.runHidden(
      'powershell.exe',
      [
        '-NoProfile',
        '-WindowStyle',
        'Hidden',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        "(Get-FileHash -Algorithm SHA256 -Path '$escaped').Hash.ToLowerInvariant()",
      ],
      timeout: const Duration(seconds: 30),
    );
    if (res.exitCode != 0) {
      throw StateError('计算 SHA-256 失败：${res.stderr}');
    }
    return res.stdout.trim().toLowerCase();
  }

  Future<void> _extractZipToInstallDir(
      String zipPath, String installDir) async {
    final escapedZip = zipPath.replaceAll("'", "''");
    final escapedDest = installDir.replaceAll("'", "''");
    final script = '''
\$ErrorActionPreference = 'Stop'
\$zip = '$escapedZip'
\$dest = '$escapedDest'
\$tmpExtract = Join-Path \$env:TEMP 'rustdesk_scrcpy_extract'
if (Test-Path \$tmpExtract) { Remove-Item \$tmpExtract -Recurse -Force }
Expand-Archive -Path \$zip -DestinationPath \$tmpExtract -Force
\$inner = Get-ChildItem -Path \$tmpExtract -Directory | Select-Object -First 1
New-Item -ItemType Directory -Path \$dest -Force | Out-Null
\$srcDir = if (\$inner) { \$inner.FullName } else { \$tmpExtract }
Copy-Item -Path (Join-Path \$srcDir '*') -Destination \$dest -Recurse -Force
Remove-Item \$zip -Force -ErrorAction SilentlyContinue
Remove-Item \$tmpExtract -Recurse -Force -ErrorAction SilentlyContinue
''';
    final res = await _WinHiddenProcess.runHidden(
      'powershell.exe',
      [
        '-NoProfile',
        '-WindowStyle',
        'Hidden',
        '-ExecutionPolicy',
        'Bypass',
        '-Command',
        script,
      ],
      timeout: const Duration(seconds: 60),
    );
    if (res.exitCode != 0) {
      final err =
          res.stderr.trim().isNotEmpty ? res.stderr.trim() : res.stdout.trim();
      throw StateError('解压 scrcpy 失败：$err');
    }
  }

  void _cancelDownload() {
    _downloadCancelled = true;
    try {
      _activeHttpClient?.close(force: true);
    } catch (_) {}
    _setStatus('正在取消下载...');
  }

  Future<void> _openMirrorBrowserDownload() async {
    final mirrors = _buildMirrorChain();
    final url = _applyMirror(mirrors.first.prefix, _pinnedDownloadUrl);
    await launchUrlString(url);
  }

  Future<void> _downloadOfficialScrcpy() async {
    setState(() {
      _busy = true;
      _downloading = true;
      _downloadCancelled = false;
      _downloadProgress = null;
      _status = '正在获取 scrcpy 官方版本信息（5 秒超时自动回退内置 $_pinnedVersion）...';
    });

    final installDir = _defaultInstallDir;
    final tempDir = Platform.environment['TEMP'] ??
        Platform.environment['TMP'] ??
        Directory.systemTemp.path;
    final tmpZip = File('$tempDir\\rustdesk_scrcpy_win64.zip');
    final mirrors = _buildMirrorChain();

    try {
      var release = await _resolveLatestRelease();
      if (_downloadCancelled) {
        _finishDownload('已取消下载。');
        return;
      }

      String? expectedSha256 = await _fetchExpectedSha256(release, mirrors);
      if (_downloadCancelled) {
        _finishDownload('已取消下载。');
        return;
      }

      if (expectedSha256 == null) {
        release = const _ResolvedScrcpyRelease(
          tag: _pinnedVersion,
          assetName: _pinnedAssetName,
          downloadUrl: _pinnedDownloadUrl,
          sha256Url: _pinnedSha256Url,
          expectedSha256: _pinnedSha256,
        );
        expectedSha256 = _pinnedSha256;
      }

      final errors = <String>[];
      String? succeededMirror;

      for (int i = 0; i < mirrors.length; i++) {
        if (_downloadCancelled) {
          _finishDownload('已取消下载。');
          return;
        }
        final mirror = mirrors[i];
        final url = _applyMirror(mirror.prefix, release.downloadUrl);
        _setStatus(
          '正在尝试线路 (${i + 1}/${mirrors.length})：[${mirror.id}] 下载 ${release.assetName}...',
          progress: null,
        );
        try {
          await _downloadFileViaHttp(url, tmpZip, mirror.id, release.assetName);
          if (_downloadCancelled) {
            _finishDownload('已取消下载。');
            return;
          }
          _setStatus('下载完成，正在核验官方 SHA-256 完整性校验码...', progress: 1.0);
          final actualSha = await _computeSha256(tmpZip.path);
          if (actualSha != expectedSha256) {
            try {
              tmpZip.deleteSync();
            } catch (_) {}
            throw FormatException(
              'SHA-256 不匹配（期望 ${expectedSha256.substring(0, 12)}...，实得 ${actualSha.substring(0, 12)}...）',
            );
          }
          succeededMirror = mirror.id;
          break;
        } catch (e) {
          if (_downloadCancelled || e.toString().contains('USER_CANCELLED')) {
            _finishDownload('已取消下载。');
            return;
          }
          errors.add('${mirror.id}: $e');
        }
      }

      if (succeededMirror == null) {
        _finishDownload(
          '所有下载线路均失败（可点击「镜像浏览器直下」手动下载后解压至 $installDir）：\n${errors.take(3).join('\n')}',
        );
        return;
      }

      _setStatus('SHA-256 校验通过！正在解压安装至 $installDir...', progress: null);
      await _extractZipToInstallDir(tmpZip.path, installDir);

      final exePath = '$installDir\\scrcpy.exe';
      if (File(exePath).existsSync()) {
        _pathCtrl.text = exePath;
        await _refreshDevices(exePath);
        if (mounted) {
          setState(() {
            _status =
                '✅ 官方 scrcpy ${release.tag} 下载并校验安装成功（线路：$succeededMirror）：\n$exePath';
          });
        }
        return;
      }
      _finishDownload('解压完成但未找到 $exePath，请手动检查目录。');
    } catch (e) {
      _finishDownload('自动下载异常：$e');
    } finally {
      try {
        if (tmpZip.existsSync()) tmpZip.deleteSync();
      } catch (_) {}
    }
  }

  void _finishDownload(String message) {
    if (!mounted) return;
    setState(() {
      _busy = false;
      _downloading = false;
      _downloadProgress = null;
      _status = message;
    });
  }

  void _stopSessionForSerial(String serial) {
    final session = _runningSessions.remove(serial);
    if (session != null) {
      unawaited(session.handle.stopGracefully());
      setState(() {
        _status = '已停止设备 ${session.label} 的 scrcpy 真熄屏操控。';
      });
    }
  }

  void _stopAllSessions() {
    final count = _runningSessions.length;
    for (final session in _runningSessions.values.toList()) {
      unawaited(session.handle.stopGracefully());
    }
    _runningSessions.clear();
    setState(() {
      _status = '已停止全部 $count 台设备的 scrcpy 进程。';
    });
  }

  Future<void> _launchScrcpy() async {
    final scrcpy = await _findScrcpyExe();
    if (scrcpy == null) {
      setState(() {
        _status = '请先下载或指定 scrcpy.exe 路径。';
      });
      return;
    }

    final device = _selectedDevice;
    if (device == null) {
      setState(() {
        _status = '未检测到目标 ADB 设备，请插稳数据线并点击右上角刷新按钮。';
      });
      return;
    }
    if (!device.isOnline) {
      setState(() {
        _status =
            '目标设备 ${device.displayName} 状态为「${device.stateLabel}」，无法启动；请先授权 USB 调试或重新插拔数据线后刷新。';
      });
      return;
    }

    // Prevent duplicate competing scrcpy launch on the same device
    if (_runningSessions.containsKey(device.serial)) {
      _stopSessionForSerial(device.serial);
      return;
    }

    var effectiveTurnScreenOff = _turnScreenOff;
    var effectiveStayAwake = _stayAwake;
    var effectivePowerOffOnClose = _powerOffOnClose;
    var effectiveNoAudio = _noAudio;

    final adb = _findAdbExe(scrcpy);
    if (adb != null) {
      setState(() {
        _busy = true;
        _downloadProgress = null;
        _status = '正在检查设备 ${device.displayName} 是否存在运行中的远控或熄屏冲突...';
      });
      final conflict = await _inspectDeviceConflicts(adb, device.serial);
      if (!mounted) return;

      if (conflict.rustdeskActive &&
          (effectiveTurnScreenOff ||
              effectivePowerOffOnClose ||
              !effectiveNoAudio)) {
        setState(() => _busy = false);
        final decision = await _askRustDeskConflictResolution(device);
        if (!mounted || decision == null || decision == 'cancel') {
          setState(() {
            _status = '已取消启动，保持设备 ${device.displayName} 当前 RustDesk 远控与自动真熄屏状态。';
          });
          return;
        }
        if (decision == 'safe') {
          effectiveTurnScreenOff = false;
          effectivePowerOffOnClose = false;
          effectiveNoAudio = true;
        }
      } else if (conflict.externalScrcpyActive) {
        setState(() => _busy = false);
        final proceed = await _askExternalScrcpyConflict(device);
        if (!mounted || !proceed) {
          setState(() {
            _status = '已取消重复启动，避免与手机上已运行的 scrcpy 冲突。';
          });
          return;
        }
      }
    }

    final args = <String>[
      '-s',
      device.serial,
      if (effectiveTurnScreenOff) '--turn-screen-off',
      if (effectiveStayAwake) '--stay-awake',
      if (effectivePowerOffOnClose) '--power-off-on-close',
      if (effectiveNoAudio) '--no-audio',
      '--window-title=${device.asciiWindowTitle}',
    ];

    setState(() {
      _busy = true;
      _downloadProgress = null;
      _status = '正在为 ${device.displayName} 启动 scrcpy (${args.join(' ')})...';
    });

    try {
      final child = _WinHiddenProcess.startNoConsole(
        scrcpy,
        args,
        workingDirectory: File(scrcpy).parent.path,
        windowTitle: device.asciiWindowTitle,
      );
      final session = _RunningScrcpySession(
        serial: device.serial,
        label: device.displayName,
        handle: child,
      );
      _runningSessions[device.serial] = session;

      final earlyExit = Completer<int?>();
      child.exitCode.then((code) {
        if (identical(_runningSessions[device.serial], session)) {
          _runningSessions.remove(device.serial);
        }
        if (!earlyExit.isCompleted) {
          earlyExit.complete(code);
        } else if (mounted) {
          setState(() {
            _status = '设备 ${device.displayName} 的 scrcpy 窗口已关闭（退出码 $code）。';
          });
        }
      });

      final exitCode = await Future.any<int?>([
        earlyExit.future,
        Future<int?>.delayed(const Duration(milliseconds: 1200), () => null),
      ]);

      if (!mounted) return;
      if (exitCode != null) {
        final logLines = session.recentLogs;
        final logs = logLines.isNotEmpty
            ? logLines.reversed.take(5).toList().reversed.join('\n')
            : '（无日志输出，请检查 USB 调试授权或勾选「静音 (--no-audio)」重试）';
        setState(() {
          _busy = false;
          _status =
              '⚠️ scrcpy 启动后立即退出（退出码 $exitCode）：\n$logs';
        });
        return;
      }

      final modeNote = !effectiveTurnScreenOff
          ? '（安全兼容模式，未抢占 RustDesk 真熄屏）'
          : '（物理真熄屏已启用 · 无多余黑框）';
      setState(() {
        _busy = false;
        _status =
            '✅ 已为 ${device.displayName} 启动 scrcpy $modeNote！直接关闭手机画面窗口或再次点击下方按钮即可断开并自动锁屏。';
      });
    } catch (e) {
      _runningSessions.remove(device.serial);
      if (mounted) {
        setState(() {
          _busy = false;
          _status = '启动 scrcpy 失败：$e';
        });
      }
    }
  }

  int? _charToAndroidKeyCode(String ch) {
    if (ch.length != 1) return null;
    final code = ch.codeUnitAt(0);
    if (code >= 48 && code <= 57) {
      return 7 + (code - 48); // KEYCODE_0 (7) .. KEYCODE_9 (16)
    }
    if (code >= 97 && code <= 122) {
      return 29 + (code - 97); // KEYCODE_A (29) .. KEYCODE_Z (54)
    }
    switch (ch) {
      case ' ':
        return 62;
      case '-':
        return 69;
      case '=':
        return 70;
      case '[':
        return 71;
      case ']':
        return 72;
      case '\\':
        return 73;
      case ';':
        return 74;
      case '\'':
        return 75;
      case '/':
        return 76;
      case ',':
        return 55;
      case '.':
        return 56;
      default:
        return null;
    }
  }

  String _shellSingleQuote(String s) {
    return "'${s.replaceAll("'", "'\"'\"'")}'";
  }

  Future<void> _showAdbBlindInputDialog() async {
    final scrcpy = await _findScrcpyExe();
    final adb = _findAdbExe(scrcpy);
    if (adb == null) {
      setState(() {
        _status = '未找到 adb.exe，请先点击「自动下载官方 scrcpy」（内置最新 adb.exe）。';
      });
      return;
    }
    final device = _selectedDevice;
    if (device == null || !device.isOnline) {
      setState(() {
        _status = '请先连接并选中一台在线 USB/ADB 设备后再使用黑屏盲输密码功能。';
      });
      return;
    }

    final secretCtrl = TextEditingController();
    String mode = 'payment'; // 'payment' | 'unlock'
    bool pressEnter = false;
    bool slowTyping = true;
    bool showSecret = false;

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setModalState) {
          void submit() {
            if (secretCtrl.text.isEmpty) return;
            Navigator.of(ctx).pop(true);
          }

          return AlertDialog(
            title: Row(
              children: const [
                Icon(Icons.lock_open_outlined, size: 22),
                SizedBox(width: 8),
                Expanded(child: Text('黑屏盲输密码 / 锁屏解锁 (ADB KeyEvent)')),
              ],
            ),
            content: SizedBox(
              width: 470,
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    '目标设备：${device.displayName} (-s ${device.serial})',
                    style: Theme.of(ctx).textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                  const SizedBox(height: 10),
                  DropdownButtonFormField<String>(
                    value: mode,
                    isExpanded: true,
                    decoration: const InputDecoration(
                      labelText: '盲输场景模式',
                      isDense: true,
                      border: OutlineInputBorder(),
                    ),
                    items: const [
                      DropdownMenuItem(
                        value: 'payment',
                        child: Text('支付 / 黑屏密码框直接盲输（不唤醒不上滑，直接发逐位按键）'),
                      ),
                      DropdownMenuItem(
                        value: 'unlock',
                        child: Text('锁屏一键唤醒解锁（唤醒 → 上滑 → 逐位输入 → 回车）'),
                      ),
                    ],
                    onChanged: (v) {
                      if (v == null) return;
                      setModalState(() {
                        mode = v;
                        pressEnter = (v == 'unlock');
                      });
                    },
                  ),
                  const SizedBox(height: 10),
                  TextField(
                    controller: secretCtrl,
                    autofocus: true,
                    obscureText: !showSecret,
                    onSubmitted: (_) => submit(),
                    decoration: InputDecoration(
                      labelText: mode == 'payment'
                          ? '输入 6 位支付密码或黑屏输入框内容'
                          : '输入手机锁屏 PIN 码或密码',
                      isDense: true,
                      border: const OutlineInputBorder(),
                      suffixIcon: IconButton(
                        tooltip: showSecret ? '隐藏' : '显示',
                        icon: Icon(
                          showSecret ? Icons.visibility_off : Icons.visibility,
                          size: 18,
                        ),
                        onPressed: () =>
                            setModalState(() => showSecret = !showSecret),
                      ),
                    ),
                  ),
                  const SizedBox(height: 8),
                  Wrap(
                    spacing: 12,
                    runSpacing: 0,
                    children: [
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Checkbox(
                            value: pressEnter,
                            onChanged: (v) =>
                                setModalState(() => pressEnter = v ?? false),
                          ),
                          const Text('末尾按回车 (KEYCODE_ENTER)'),
                        ],
                      ),
                      Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Checkbox(
                            value: slowTyping,
                            onChanged: (v) =>
                                setModalState(() => slowTyping = v ?? true),
                          ),
                          const Text('逐键间隔 80ms（防安全键盘漏键）'),
                        ],
                      ),
                    ],
                  ),
                  const SizedBox(height: 6),
                  Text(
                    '🔒 采用实测可用的逐位底层按键码（数字 0-9 直接发送 KEYCODE 7-16，绕过 FLAG_SECURE 黑屏与国产安全键盘拦截）；密码仅在内存中临时转换，发完立刻清空，绝不落盘或写入日志。',
                    style: Theme.of(ctx).textTheme.bodySmall,
                  ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.of(ctx).pop(false),
                child: const Text('取消'),
              ),
              ElevatedButton.icon(
                onPressed: submit,
                icon: const Icon(Icons.send, size: 16),
                label: Text(mode == 'unlock' ? '一键解锁手机' : '立即盲输发送'),
              ),
            ],
          );
        },
      ),
    );

    final secret = secretCtrl.text;
    secretCtrl.clear();
    Future<void>.delayed(const Duration(milliseconds: 300), secretCtrl.dispose);

    if (confirmed != true || secret.isEmpty || !mounted) return;

    final cmds = <String>[];
    if (mode == 'unlock') {
      cmds.add('input keyevent 224');
      cmds.add('sleep 0.4');
      cmds.add('input swipe 500 1800 500 600 300');
      cmds.add('sleep 0.5');
    }

    final keyBatch = <int>[];
    void flushBatch() {
      if (keyBatch.isEmpty) return;
      if (slowTyping) {
        for (int i = 0; i < keyBatch.length; i++) {
          cmds.add('input keyevent ${keyBatch[i]}');
          if (i + 1 < keyBatch.length) {
            cmds.add('sleep 0.08');
          }
        }
      } else {
        cmds.add('input keyevent ${keyBatch.join(' ')}');
      }
      keyBatch.clear();
    }

    for (int i = 0; i < secret.length; i++) {
      final ch = secret[i];
      final kc = _charToAndroidKeyCode(ch);
      if (kc != null) {
        keyBatch.add(kc);
      } else {
        flushBatch();
        cmds.add('input text ${_shellSingleQuote(ch)}');
        if (slowTyping && i + 1 < secret.length) {
          cmds.add('sleep 0.08');
        }
      }
    }
    flushBatch();

    if (pressEnter) {
      if (slowTyping) cmds.add('sleep 0.1');
      cmds.add('input keyevent 66');
    }

    final shellScript = cmds.join('; ');
    final charCount = secret.length;
    final actionLabel = mode == 'unlock' ? '锁屏唤醒盲输解锁' : '黑屏密码框逐位盲输';

    setState(() {
      _busy = true;
      _downloadProgress = null;
      _status = '正在对 ${device.displayName} 执行：$actionLabel（共 $charCount 位，不记录明文）...';
    });

    try {
      final res = await _WinHiddenProcess.runHidden(
        adb,
        ['-s', device.serial, 'shell', shellScript],
        workingDirectory: File(adb).parent.path,
        timeout: const Duration(seconds: 20),
      );
      final errOut = res.stderr.trim();
      if (mounted) {
        setState(() {
          _busy = false;
          _status = res.exitCode == 0
              ? '✅ [${device.displayName}] $actionLabel 已完成（安全发送 $charCount 位按键，未留存任何明文）。'
              : '⚠️ [${device.displayName}] $actionLabel 返回码 ${res.exitCode}${errOut.isNotEmpty ? '：\n$errOut' : '（小米手机请确认开发者选项已开启「USB 调试（安全设置）」）'}';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = '[${device.displayName}] $actionLabel 执行失败：$e';
        });
      }
    }
  }

  Future<void> _runAdbHelper(String label, List<String> adbArgs) async {
    final scrcpy = await _findScrcpyExe();
    final adb = _findAdbExe(scrcpy);
    if (adb == null) {
      setState(() {
        _status = '未找到 adb.exe，请先点击「自动下载官方 scrcpy」（内置最新 adb.exe）。';
      });
      return;
    }
    final device = _selectedDevice;
    if (device == null) {
      setState(() {
        _status = '未检测到目标 ADB 设备，请先插稳数据线并点右上角刷新。';
      });
      return;
    }
    if (!device.isOnline) {
      setState(() {
        _status =
            '目标设备 ${device.displayName} 状态为「${device.stateLabel}」，请先在手机确认允许 USB 调试后刷新。';
      });
      return;
    }

    setState(() {
      _busy = true;
      _downloadProgress = null;
      _status = '正在对 ${device.displayName} 执行：$label ...';
    });
    try {
      final res = await _WinHiddenProcess.runHidden(
        adb,
        ['-s', device.serial, ...adbArgs],
        workingDirectory: File(adb).parent.path,
        timeout: const Duration(seconds: 15),
      );
      final out = '${res.stdout}\n${res.stderr}'.trim();
      if (mounted) {
        setState(() {
          _busy = false;
          _status = res.exitCode == 0
              ? '✅ [${device.displayName}] $label 成功${out.isNotEmpty ? '：\n$out' : '！'}'
              : '⚠️ [${device.displayName}] $label 返回码 ${res.exitCode}：\n$out';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = '[${device.displayName}] $label 执行失败：$e';
        });
      }
    }
  }

  Future<String?> _pickLocalApkFile() async {
    try {
      final result = await FilePicker.platform.pickFiles(
        type: FileType.custom,
        allowedExtensions: const ['apk'],
        allowMultiple: false,
        dialogTitle: '选择要安装 / 升级的 Android APK 安装包',
      );
      if (result != null && result.files.isNotEmpty) {
        final path = result.files.single.path;
        if (path != null && path.isNotEmpty) return path;
      }
      return null;
    } catch (_) {
      const psScript = r'''
[Console]::OutputEncoding = [System.Text.Encoding]::UTF8
Add-Type -AssemblyName System.Windows.Forms
$dlg = New-Object System.Windows.Forms.OpenFileDialog
$dlg.Title = 'Select Android APK'
$dlg.Filter = 'Android APK (*.apk)|*.apk|All files (*.*)|*.*'
if ($dlg.ShowDialog() -eq [System.Windows.Forms.DialogResult]::OK) {
  Write-Output $dlg.FileName
}
''';
      final res = await _WinHiddenProcess.runHidden(
        'powershell.exe',
        ['-NoProfile', '-WindowStyle', 'Hidden', '-STA', '-Command', psScript],
        timeout: const Duration(minutes: 2),
      );
      final out = res.stdout.trim();
      return out.isNotEmpty ? out : null;
    }
  }

  Future<void> _repairAllRustDeskPermissions(
    String adb,
    _AdbDevice device, {
    String? prefixBanner,
  }) async {
    if (!mounted) return;
    setState(() {
      _busy = true;
      _downloadProgress = null;
      _status =
          '${prefixBanner != null ? '$prefixBanner\n' : ''}正在为 ${device.displayName} 一键修复全权限（永久录屏 + 悬浮窗 + 电池白名单 + 无障碍 + Shizuku）...';
    });

    const repairShell =
        r'PKG=com.carriez.flutter_hbb; '
        r'SVC="$PKG/$PKG.InputService"; '
        r'appops set "$PKG" PROJECT_MEDIA allow && echo "OK:PROJECT_MEDIA" || echo "FAIL:PROJECT_MEDIA"; '
        r'appops set "$PKG" SYSTEM_ALERT_WINDOW allow && echo "OK:OVERLAY" || echo "FAIL:OVERLAY"; '
        r'dumpsys deviceidle whitelist +"$PKG" >/dev/null 2>&1 && echo "OK:BATTERY" || echo "WARN:BATTERY"; '
        r'CUR=$(settings get secure enabled_accessibility_services 2>/dev/null | tr -d "\r"); '
        r'if [ -z "$CUR" ] || [ "$CUR" = "null" ]; then NEXT="$SVC"; '
        r'else case ":$CUR:" in *":$SVC:"*) NEXT="$CUR";; *) NEXT="$CUR:$SVC";; esac; fi; '
        r'settings put secure enabled_accessibility_services "$NEXT" && settings put secure accessibility_enabled 1 && echo "OK:ACCESSIBILITY" || echo "FAIL:ACCESSIBILITY"; '
        r'P=$(pm path moe.shizuku.privileged.api 2>/dev/null | head -n 1 | cut -d: -f2 | tr -d "\r"); '
        r'D=${P%/*}; '
        r'if [ -n "$D" ] && [ -x "$D/lib/arm64/libshizuku.so" ]; then "$D/lib/arm64/libshizuku.so" >/dev/null 2>&1 && echo "OK:SHIZUKU" || echo "WARN:SHIZUKU"; '
        r'elif [ -n "$D" ] && [ -x "$D/lib/arm/libshizuku.so" ]; then "$D/lib/arm/libshizuku.so" >/dev/null 2>&1 && echo "OK:SHIZUKU" || echo "WARN:SHIZUKU"; '
        r'elif [ -f /storage/emulated/0/Android/data/moe.shizuku.privileged.api/start.sh ]; then sh /storage/emulated/0/Android/data/moe.shizuku.privileged.api/start.sh >/dev/null 2>&1 && echo "OK:SHIZUKU" || echo "WARN:SHIZUKU"; '
        r'else echo "SKIP:SHIZUKU"; fi; '
        r'am start -n "$PKG/.MainActivity" >/dev/null 2>&1 && echo "OK:LAUNCH" || echo "WARN:LAUNCH"';

    try {
      final res = await _WinHiddenProcess.runHidden(
        adb,
        ['-s', device.serial, 'shell', repairShell],
        workingDirectory: File(adb).parent.path,
        timeout: const Duration(seconds: 25),
      );
      final out = '${res.stdout}\n${res.stderr}';
      String badge(String key, String label) {
        if (out.contains('OK:$key')) return '✅ $label';
        if (out.contains('SKIP:$key')) return '⏭️ $label(未安装)';
        if (out.contains('WARN:$key')) return '⚠️ $label';
        return '❌ $label';
      }

      final summary = [
        badge('PROJECT_MEDIA', '永久录屏'),
        badge('OVERLAY', '悬浮窗'),
        badge('BATTERY', '电池白名单'),
        badge('ACCESSIBILITY', '无障碍服务'),
        badge('SHIZUKU', 'Shizuku'),
        badge('LAUNCH', '拉起主界面'),
      ].join('  ');

      if (mounted) {
        setState(() {
          _busy = false;
          _status =
              '${prefixBanner != null ? '$prefixBanner\n' : ''}[${device.displayName}] 全权限修复结果：\n$summary';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status =
              '${prefixBanner != null ? '$prefixBanner\n' : ''}[${device.displayName}] 修复全权限失败：$e';
        });
      }
    }
  }

  Future<void> _onClickRepairAllPermissions() async {
    final scrcpy = await _findScrcpyExe();
    final adb = _findAdbExe(scrcpy);
    if (adb == null) {
      setState(() {
        _status = '未找到 adb.exe，请先点击「自动下载官方 scrcpy」（内置最新 adb.exe）。';
      });
      return;
    }
    final device = _selectedDevice;
    if (device == null || !device.isOnline) {
      setState(() {
        _status = '请先连接并选中一台在线 USB/ADB 设备后再修复全权限。';
      });
      return;
    }
    await _repairAllRustDeskPermissions(adb, device);
  }

  Future<void> _showAdbInstallUpgradeApkFlow() async {
    final scrcpy = await _findScrcpyExe();
    final adb = _findAdbExe(scrcpy);
    if (adb == null) {
      setState(() {
        _status = '未找到 adb.exe，请先点击「自动下载官方 scrcpy」（内置最新 adb.exe）。';
      });
      return;
    }
    final device = _selectedDevice;
    if (device == null || !device.isOnline) {
      setState(() {
        _status = '请先连接并选中一台在线 USB/ADB 设备后再升级 APK。';
      });
      return;
    }

    final apkPath = await _pickLocalApkFile();
    if (apkPath == null || apkPath.isEmpty || !mounted) return;
    final apkFile = File(apkPath);
    if (!apkFile.existsSync()) {
      setState(() => _status = '所选 APK 文件不存在：$apkPath');
      return;
    }
    final apkName = apkPath.split(RegExp(r'[\\/]')).last;
    final looksLikeRustDesk = apkName.toLowerCase().contains('rustdesk');

    setState(() {
      _busy = true;
      _downloadProgress = null;
      _status =
          '正在为 ${device.displayName} 静默覆盖安装 $apkName（adb install -r -d -g）...';
    });

    try {
      var res = await _WinHiddenProcess.runHidden(
        adb,
        ['-s', device.serial, 'install', '-r', '-d', '-g', apkPath],
        workingDirectory: File(adb).parent.path,
        timeout: const Duration(seconds: 90),
      );
      var combined = '${res.stdout}\n${res.stderr}'.trim();

      if (res.exitCode == 0 && combined.contains('Success')) {
        if (looksLikeRustDesk) {
          await _repairAllRustDeskPermissions(
            adb,
            device,
            prefixBanner: '✅ 已无损覆盖升级 $apkName（保留原有配置）！',
          );
        } else if (mounted) {
          setState(() {
            _busy = false;
            _status = '✅ [${device.displayName}] 已静默安装 $apkName！';
          });
        }
        return;
      }

      // Check for signature mismatch / same-version / downgrade conflict requiring clean uninstall first.
      final lower = combined.toLowerCase();
      final isIncompatible = lower.contains('install_failed_update_incompatible') ||
          lower.contains('install_failed_version_downgrade') ||
          lower.contains('install_failed_already_exists') ||
          lower.contains('signatures do not match');

      if (!isIncompatible || !mounted) {
        if (mounted) {
          setState(() {
            _busy = false;
            _status =
                '⚠️ [${device.displayName}] 安装 $apkName 失败（返回码 ${res.exitCode}）：\n$combined';
          });
        }
        return;
      }

      setState(() => _busy = false);
      final targetPkg = await showDialog<String>(
        context: context,
        builder: (_) => _UninstallReinstallConfirmDialog(
          apkName: apkName,
          defaultPackageName: looksLikeRustDesk ? 'com.carriez.flutter_hbb' : '',
          rawError: combined,
        ),
      );

      if (targetPkg == null || targetPkg.trim().isEmpty || !mounted) {
        setState(() {
          _status = '已取消卸载重装（保留手机上原有版本与配置）。';
        });
        return;
      }

      final pkg = targetPkg.trim();
      setState(() {
        _busy = true;
        _downloadProgress = null;
        _status =
            '正在卸载旧版 $pkg 并重新安装 $apkName，请稍候...';
      });

      final uninst = await _WinHiddenProcess.runHidden(
        adb,
        ['-s', device.serial, 'uninstall', pkg],
        workingDirectory: File(adb).parent.path,
        timeout: const Duration(seconds: 30),
      );
      final uninstOut = '${uninst.stdout}\n${uninst.stderr}'.trim();
      if (uninst.exitCode != 0 && !uninstOut.toLowerCase().contains('unknown package')) {
        if (mounted) {
          setState(() {
            _busy = false;
            _status = '⚠️ 卸载旧版 $pkg 失败：\n$uninstOut';
          });
        }
        return;
      }

      res = await _WinHiddenProcess.runHidden(
        adb,
        ['-s', device.serial, 'install', '-g', apkPath],
        workingDirectory: File(adb).parent.path,
        timeout: const Duration(seconds: 90),
      );
      combined = '${res.stdout}\n${res.stderr}'.trim();
      if (res.exitCode != 0 || !combined.contains('Success')) {
        if (mounted) {
          setState(() {
            _busy = false;
            _status = '⚠️ 已卸载旧版，但重新安装 $apkName 失败：\n$combined';
          });
        }
        return;
      }

      if (pkg == 'com.carriez.flutter_hbb') {
        await _repairAllRustDeskPermissions(
          adb,
          device,
          prefixBanner:
              '✅ 已卸载旧版并安装 $apkName！（提示：卸载重装会重置自建 Server/Key 与密码，请打开 scrcpy 重新填入）',
        );
      } else if (mounted) {
        setState(() {
          _busy = false;
          _status = '✅ [${device.displayName}] 已卸载旧版 $pkg 并安装 $apkName！';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _busy = false;
          _status = '[${device.displayName}] ADB 安装/升级 APK 异常：$e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final selected = _selectedDevice;
    final isRunningSelected = _selectedHasRunningScrcpy;
    final totalRunning = _runningSessions.length;

    return AlertDialog(
      title: Row(
        children: const [
          Icon(Icons.smartphone, size: 22),
          SizedBox(width: 8),
          Text('USB 安卓真熄屏控制台 (scrcpy)'),
        ],
      ),
      content: SizedBox(
        width: 560,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '针对 USB 常连本机的备用 Android 手机：直接调用官方 scrcpy 关闭物理屏幕与触摸屏供电（支持多台手机按序列号独立操控，自动检测与正在进行的 RustDesk 远控/真熄屏冲突）。',
                style: theme.textTheme.bodySmall,
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: TextField(
                      controller: _pathCtrl,
                      decoration: const InputDecoration(
                        labelText: 'scrcpy.exe 路径（留空自动查找）',
                        isDense: true,
                        border: OutlineInputBorder(),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  IconButton(
                    tooltip: '刷新检测 scrcpy 与 ADB 设备列表',
                    onPressed: _busy ? null : _detectEnvironment,
                    icon: const Icon(Icons.refresh),
                  ),
                ],
              ),
              const SizedBox(height: 10),
              if (_devices.isNotEmpty) ...[
                DropdownButtonFormField<String>(
                  value: _selectedSerial,
                  isExpanded: true,
                  decoration: InputDecoration(
                    labelText:
                        '目标安卓设备（已检测到 ${_devices.length} 台，命令自动绑定 -s 隔离）',
                    isDense: true,
                    border: const OutlineInputBorder(),
                  ),
                  items: [
                    for (final d in _devices)
                      DropdownMenuItem(
                        value: d.serial,
                        child: Text(
                          '${d.displayName} · [${d.transportLabel}] ${d.stateLabel}${_runningSessions.containsKey(d.serial) ? ' · ▶ 运行中' : ''}',
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                  ],
                  onChanged: _busy
                      ? null
                      : (v) {
                          if (v != null) {
                            setState(() => _selectedSerial = v);
                          }
                        },
                ),
                const SizedBox(height: 10),
              ],
              DropdownButtonFormField<String>(
                value: _selectedMirrorId,
                isExpanded: true,
                decoration: const InputDecoration(
                  labelText: '下载镜像源（自动校验官方 SHA-256，支持大陆高速直连）',
                  isDense: true,
                  border: OutlineInputBorder(),
                ),
                items: [
                  const DropdownMenuItem(
                    value: 'auto',
                    child: Text('自动优选（中国大陆加速镜像优先 + 故障自动切换）'),
                  ),
                  for (final m in _chinaMirrors)
                    DropdownMenuItem(value: m.id, child: Text(m.label)),
                  const DropdownMenuItem(
                    value: 'direct',
                    child: Text('GitHub 官方直连（需代理 / 海外网络）'),
                  ),
                  const DropdownMenuItem(
                    value: 'custom',
                    child: Text('自定义镜像前缀（如自建 gh-proxy）'),
                  ),
                ],
                onChanged: _busy
                    ? null
                    : (v) {
                        if (v != null) {
                          setState(() => _selectedMirrorId = v);
                        }
                      },
              ),
              if (_selectedMirrorId == 'custom') ...[
                const SizedBox(height: 8),
                TextField(
                  controller: _customMirrorCtrl,
                  enabled: !_busy,
                  decoration: const InputDecoration(
                    labelText: '自定义镜像前缀（例如 https://your-mirror.example.com/）',
                    isDense: true,
                    border: OutlineInputBorder(),
                  ),
                ),
              ],
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  OutlinedButton.icon(
                    onPressed: _busy ? null : _downloadOfficialScrcpy,
                    icon: const Icon(Icons.download, size: 16),
                    label: const Text('自动下载官方 scrcpy'),
                  ),
                  if (_downloading)
                    OutlinedButton.icon(
                      onPressed: _cancelDownload,
                      icon: const Icon(Icons.stop_circle_outlined, size: 16),
                      label: const Text('取消下载'),
                    ),
                  TextButton.icon(
                    onPressed: _openMirrorBrowserDownload,
                    icon: const Icon(Icons.cloud_download_outlined, size: 16),
                    label: const Text('镜像浏览器直下'),
                  ),
                  TextButton.icon(
                    onPressed: () => launchUrlString(
                        'https://github.com/Genymobile/scrcpy/releases'),
                    icon: const Icon(Icons.open_in_new, size: 16),
                    label: const Text('官方 Releases'),
                  ),
                ],
              ),
              const Divider(height: 20),
              Wrap(
                spacing: 12,
                runSpacing: 0,
                children: [
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        value: _turnScreenOff,
                        onChanged: (v) =>
                            setState(() => _turnScreenOff = v ?? true),
                      ),
                      const Text('物理真熄屏 (-S)'),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        value: _stayAwake,
                        onChanged: (v) =>
                            setState(() => _stayAwake = v ?? true),
                      ),
                      const Text('保持唤醒 (-w)'),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        value: _powerOffOnClose,
                        onChanged: (v) =>
                            setState(() => _powerOffOnClose = v ?? true),
                      ),
                      const Text('关窗自动锁屏'),
                    ],
                  ),
                  Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Checkbox(
                        value: _noAudio,
                        onChanged: (v) =>
                            setState(() => _noAudio = v ?? true),
                      ),
                      const Text('静音 (--no-audio，防冲突)'),
                    ],
                  ),
                ],
              ),
              const SizedBox(height: 8),
              Wrap(
                spacing: 8,
                runSpacing: 8,
                children: [
                  OutlinedButton.icon(
                    onPressed: (_busy || selected == null || !selected.isOnline)
                        ? null
                        : () => _runAdbHelper(
                              '授予 RustDesk 永久录屏权限',
                              [
                                'shell',
                                'appops',
                                'set',
                                'com.carriez.flutter_hbb',
                                'PROJECT_MEDIA',
                                'allow',
                              ],
                            ),
                    icon: const Icon(Icons.verified_user_outlined, size: 16),
                    label: const Text('一键授权 RustDesk 永久录屏'),
                  ),
                  OutlinedButton.icon(
                    onPressed: (_busy || selected == null || !selected.isOnline)
                        ? null
                        : () => _runAdbHelper(
                              'USB 激活手机 Shizuku 服务（兼容新版 libshizuku.so）',
                              [
                                'shell',
                                r'p=$(pm path moe.shizuku.privileged.api 2>/dev/null | head -n 1 | cut -d: -f2 | tr -d "\r"); d=${p%/*}; if [ -n "$d" ] && [ -x "$d/lib/arm64/libshizuku.so" ]; then "$d/lib/arm64/libshizuku.so"; elif [ -n "$d" ] && [ -x "$d/lib/arm/libshizuku.so" ]; then "$d/lib/arm/libshizuku.so"; elif [ -f /storage/emulated/0/Android/data/moe.shizuku.privileged.api/start.sh ]; then sh /storage/emulated/0/Android/data/moe.shizuku.privileged.api/start.sh; else echo "未找到 Shizuku，请先在手机安装并打开一次 Shizuku"; exit 1; fi',
                              ],
                            ),
                    icon: const Icon(Icons.bolt, size: 16),
                    label: const Text('一键激活手机 Shizuku'),
                  ),
                  OutlinedButton.icon(
                    onPressed: (_busy || selected == null || !selected.isOnline)
                        ? null
                        : _showAdbBlindInputDialog,
                    icon: const Icon(Icons.lock_open_outlined, size: 16),
                    label: const Text('黑屏盲输密码 / 锁屏解锁'),
                  ),
                  OutlinedButton.icon(
                    onPressed: (_busy || selected == null || !selected.isOnline)
                        ? null
                        : _showAdbInstallUpgradeApkFlow,
                    icon: const Icon(Icons.system_update_alt, size: 16),
                    label: const Text('一键 ADB 升级 APK'),
                  ),
                  OutlinedButton.icon(
                    onPressed: (_busy || selected == null || !selected.isOnline)
                        ? null
                        : _onClickRepairAllPermissions,
                    icon: const Icon(Icons.build_circle_outlined, size: 16),
                    label: const Text('一键修复全权限'),
                  ),
                ],
              ),
              const SizedBox(height: 12),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: theme.dividerColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(8),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    if (_busy)
                      Padding(
                        padding: const EdgeInsets.only(bottom: 6),
                        child: LinearProgressIndicator(
                          minHeight: 3,
                          value: _downloadProgress,
                        ),
                      ),
                    Text(_status, style: theme.textTheme.bodySmall),
                    if (totalRunning > 0) ...[
                      const SizedBox(height: 4),
                      Text(
                        '当前活跃 scrcpy 会话 ($totalRunning)：${_runningSessions.values.map((s) => s.label).join('  |  ')}',
                        style: theme.textTheme.bodySmall?.copyWith(
                          color: Colors.green,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ],
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
      actions: [
        if (totalRunning > 1)
          TextButton.icon(
            onPressed: _busy ? null : _stopAllSessions,
            icon: const Icon(Icons.stop, size: 16),
            label: Text('停止全部 ($totalRunning)'),
          ),
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('关闭'),
        ),
        ElevatedButton.icon(
          style: isRunningSelected
              ? ElevatedButton.styleFrom(backgroundColor: Colors.redAccent)
              : null,
          onPressed: _busy ? null : _launchScrcpy,
          icon: Icon(
            isRunningSelected ? Icons.stop : Icons.play_arrow,
            size: 18,
          ),
          label: Text(isRunningSelected ? '停止该设备操控' : '启动真熄屏操控'),
        ),
      ],
    );
  }
}

class _UninstallReinstallConfirmDialog extends StatefulWidget {
  final String apkName;
  final String defaultPackageName;
  final String rawError;

  const _UninstallReinstallConfirmDialog({
    required this.apkName,
    required this.defaultPackageName,
    required this.rawError,
  });

  @override
  State<_UninstallReinstallConfirmDialog> createState() =>
      _UninstallReinstallConfirmDialogState();
}

class _UninstallReinstallConfirmDialogState
    extends State<_UninstallReinstallConfirmDialog> {
  late final TextEditingController _pkgCtrl;

  @override
  void initState() {
    super.initState();
    _pkgCtrl = TextEditingController(text: widget.defaultPackageName);
  }

  @override
  void dispose() {
    _pkgCtrl.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final isRustDesk = _pkgCtrl.text.trim() == 'com.carriez.flutter_hbb';
    return AlertDialog(
      title: Row(
        children: const [
          Icon(Icons.warning_amber_rounded, color: Colors.orange, size: 22),
          SizedBox(width: 8),
          Expanded(
            child: Text(
              '同版本 / 签名不一致，需先卸载旧版',
              style: TextStyle(fontSize: 16),
            ),
          ),
        ],
      ),
      content: SizedBox(
        width: 460,
        child: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text(
                '直接覆盖安装 ${widget.apkName} 被系统拒绝（通常是不同云构建的 debug 签名不一致或同版本号冲突）：',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              const SizedBox(height: 8),
              Container(
                width: double.infinity,
                padding: const EdgeInsets.all(8),
                decoration: BoxDecoration(
                  color: Theme.of(context).dividerColor.withOpacity(0.15),
                  borderRadius: BorderRadius.circular(6),
                ),
                child: Text(
                  widget.rawError,
                  maxLines: 4,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(fontSize: 11),
                ),
              ),
              const SizedBox(height: 10),
              TextField(
                controller: _pkgCtrl,
                decoration: const InputDecoration(
                  labelText: '要卸载的旧版包名（RustDesk 为 com.carriez.flutter_hbb）',
                  border: OutlineInputBorder(),
                  isDense: true,
                ),
                onChanged: (_) => setState(() {}),
              ),
              const SizedBox(height: 10),
              Text(
                isRustDesk
                    ? '⚠️ 注意：卸载旧版会清空手机端 RustDesk 的自建 Server / Key 与固定密码！装完新版后会自动修复永久录屏、悬浮窗、无障碍与 Shizuku，随后可通过 scrcpy 重新填入服务器与密码。\n（若想以后无损直接覆盖不丢配置，可在 GitHub 仓库 Secrets 配置固定签名密钥 ANDROID_SIGNING_KEY。）'
                    : '⚠️ 注意：卸载旧版将清空该应用原有数据，随后安装所选新版 APK。',
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
          ),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.of(context).pop(),
          child: const Text('取消'),
        ),
        ElevatedButton.icon(
          style: ElevatedButton.styleFrom(backgroundColor: Colors.orange),
          onPressed: _pkgCtrl.text.trim().isEmpty
              ? null
              : () => Navigator.of(context).pop(_pkgCtrl.text.trim()),
          icon: const Icon(Icons.delete_sweep_outlined, size: 16),
          label: const Text('卸载旧版并安装新版'),
        ),
      ],
    );
  }
}
