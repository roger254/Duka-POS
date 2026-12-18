import 'dart:async';
import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:path_provider/path_provider.dart';

/// Downloads and installs a new Windows build.
///
/// Windows will not let a running `.exe` be overwritten, so the swap has to happen
/// after this process exits: the app downloads the zip, writes a small PowerShell
/// script, starts it detached and then quits. The script waits for the app to exit,
/// unzips over the install folder and starts the new `duka_pos.exe`.
///
/// This is deliberately simple (a script, no native helper): it is one file to read
/// and one place for it to go wrong. It is also the reason the update needs a
/// restart, which the UI says.
class WindowsUpdater {
  WindowsUpdater({Dio? dio}) : _dio = dio ?? Dio();

  final Dio _dio;

  /// Where the download is saved before the swap; fixed so a half-finished download
  /// from an earlier attempt is just overwritten.
  Future<File> _downloadFile() async {
    final dir = await getTemporaryDirectory();
    return File('${dir.path}${Platform.pathSeparator}duka_pos_update.zip');
  }

  /// Downloads [url] and returns the saved file. Calls [onProgress] with 0..1 when the
  /// server sends a length (GitHub does).
  Future<File> download(String url, {void Function(double)? onProgress}) async {
    final file = await _downloadFile();
    if (await file.exists()) await file.delete();
    await _dio.download(
      url,
      file.path,
      onReceiveProgress: (got, total) {
        if (total > 0) onProgress?.call(got / total);
      },
    );
    return file;
  }

  /// Starts the swap and returns, so the caller can quit the app.
  ///
  /// Throws [StateError] when this is not a Windows install we can replace: a debug
  /// run from a build folder has no `duka_pos.exe` next to the data folder.
  Future<void> startSwap(File zip, {Directory? installDir}) async {
    if (!Platform.isWindows) throw StateError('The in-place updater is Windows only.');
    final exe = File(Platform.resolvedExecutable);
    final dir = installDir ?? exe.parent;
    if (!exe.existsSync()) throw StateError('Cannot find the app to replace.');

    final script = File('${dir.path}${Platform.pathSeparator}_duka_update.ps1');
    await script.writeAsString(_swapScript(exe.path, dir.path, zip.path));

    // -WindowStyle Hidden + a detached start: the console must not stay open.
    await Process.start(
      'powershell.exe',
      ['-NoProfile', '-ExecutionPolicy', 'Bypass', '-WindowStyle', 'Hidden', '-File', script.path],
      mode: ProcessStartMode.detached,
    );
  }

  /// Waits for this process to exit, replaces the folder, starts the app again.
  /// Written out here so it can be read in one place.
  static String _swapScript(String exePath, String dir, String zipPath) => '''
\$ErrorActionPreference = 'Stop'
\$exe = '$exePath'
\$dir = '$dir'
\$zip = '$zipPath'

# Wait for the running app to exit (it quits itself right after starting us).
\$deadline = (Get-Date).AddMinutes(2)
while ((Get-Process -Name 'duka_pos' -ErrorAction SilentlyContinue) -and (Get-Date) -lt \$deadline) {
  Start-Sleep -Milliseconds 500
}

# Unzip over the install folder: the archive holds the same layout as the folder.
Expand-Archive -Path \$zip -DestinationPath \$dir -Force

# Start the new build, then remove this script. PSCommandPath is this script's own
# path; using a bare 'this' would be empty here.
Start-Process -FilePath \$exe -WorkingDirectory \$dir
Remove-Item -Path \$PSCommandPath -Force -ErrorAction SilentlyContinue
''';
}

final windowsUpdaterProvider = Provider<WindowsUpdater>((ref) => WindowsUpdater());
