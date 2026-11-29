import 'dart:io';

import 'package:dio/dio.dart';
import 'package:flutter/material.dart';
import 'package:open_filex/open_filex.dart';
import 'package:package_info_plus/package_info_plus.dart';
import 'package:path_provider/path_provider.dart';

class AppUpdateRelease {
  const AppUpdateRelease({
    required this.version,
    required this.downloadUrl,
    required this.downloadSize,
    required this.assetName,
    this.notes = '',
  });

  final String version;
  final String downloadUrl;
  final int downloadSize;
  final String assetName;
  final String notes;

  String get sizeLabel {
    final mb = downloadSize / (1024 * 1024);
    return mb >= 1 ? '\${mb.toStringAsFixed(1)} MB' : '\${(downloadSize / 1024).ceil()} KB';
  }
}

class AppUpdateService {
  static const _latestReleaseUrl =
      'https://api.github.com/repos/netlifynetwork/netlifyhealth/releases/latest';

  final Dio _dio = Dio(BaseOptions(
    connectTimeout: const Duration(seconds: 12),
    receiveTimeout: const Duration(minutes: 3),
    headers: const {
      'Accept': 'application/vnd.github+json',
      'X-GitHub-Api-Version': '2022-11-28',
    },
  ));

  Future<AppUpdateRelease?> checkForUpdate() async {
    if (!Platform.isAndroid && !Platform.isWindows) return null;

    final response = await _dio.get<Map<String, dynamic>>(_latestReleaseUrl);
    final data = response.data;
    if (data == null || data['draft'] == true || data['prerelease'] == true) {
      return null;
    }

    final tag = (data['tag_name'] ?? '').toString().replaceFirst(RegExp(r'^v'), '');
    final installed = (await PackageInfo.fromPlatform()).version;
    if (!_isNewer(tag, installed)) return null;

    final expectedAsset = Platform.isAndroid
        ? 'netlify-health-android.apk'
        : 'netlify-health-windows.zip';
    final assets = (data['assets'] as List<dynamic>? ?? const []);
    for (final item in assets) {
      if (item is! Map<String, dynamic> || item['name'] != expectedAsset) continue;
      final url = (item['browser_download_url'] ?? '').toString();
      final size = item['size'];
      if (url.isEmpty || size is! num || size <= 0) return null;
      return AppUpdateRelease(
        version: tag,
        downloadUrl: url,
        downloadSize: size.toInt(),
        assetName: expectedAsset,
        notes: (data['body'] ?? '').toString().trim(),
      );
    }
    return null;
  }

  bool _isNewer(String remote, String installed) {
    final remoteParts = RegExp(r'\d+').allMatches(remote)
        .map((m) => int.parse(m.group(0)!)).toList();
    final installedParts = RegExp(r'\d+').allMatches(installed)
        .map((m) => int.parse(m.group(0)!)).toList();
    if (remoteParts.isEmpty || installedParts.isEmpty) return false;

    final length = remoteParts.length > installedParts.length
        ? remoteParts.length
        : installedParts.length;
    for (var i = 0; i < length; i++) {
      final a = i < remoteParts.length ? remoteParts[i] : 0;
      final b = i < installedParts.length ? installedParts[i] : 0;
      if (a != b) return a > b;
    }
    return false;
  }

  Future<File> download(
    AppUpdateRelease release, {
    required void Function(int received, int total) onProgress,
  }) async {
    final directory = await getTemporaryDirectory();
    final extension = Platform.isAndroid ? 'apk' : 'zip';
    final file = File('\${directory.path}\${Platform.pathSeparator}netlify-health-update.$extension');
    if (await file.exists()) await file.delete();
    await _dio.download(
      release.downloadUrl,
      file.path,
      onReceiveProgress: onProgress,
      options: Options(
        followRedirects: true,
        receiveTimeout: const Duration(minutes: 10),
      ),
    );
    if (!await file.exists() || await file.length() != release.downloadSize) {
      if (await file.exists()) await file.delete();
      throw Exception('The downloaded update was incomplete. Please try again.');
    }
    return file;
  }
}

class UpdateGate extends StatefulWidget {
  const UpdateGate({super.key, required this.child});
  final Widget child;

  @override
  State<UpdateGate> createState() => _UpdateGateState();
}

class _UpdateGateState extends State<UpdateGate> {
  final AppUpdateService _service = AppUpdateService();
  bool _promptShown = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _check());
  }

  Future<void> _check() async {
    if (_promptShown || !mounted) return;
    try {
      final release = await _service.checkForUpdate();
      if (release == null || !mounted || _promptShown) return;
      _promptShown = true;
      await _showUpdateDialog(release);
    } catch (_) {
      // Update checks are optional; network errors must not interrupt app use.
    }
  }

  Future<void> _showUpdateDialog(AppUpdateRelease release) async {
    var downloading = false;
    var progress = 0.0;
    var hasProgress = false;
    String? error;

    await showDialog<void>(
      context: context,
      barrierDismissible: !downloading,
      builder: (dialogContext) => StatefulBuilder(
        builder: (context, setDialogState) => AlertDialog(
          title: const Text('Netlify Health update available'),
          content: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Text('Version \${release.version} is ready to download.'),
              const SizedBox(height: 8),
              Text('Download size: \${release.sizeLabel}'),
              if (release.notes.isNotEmpty) ...[
                const SizedBox(height: 12),
                const Text('What’s new', style: TextStyle(fontWeight: FontWeight.w700)),
                const SizedBox(height: 4),
                Text(release.notes, maxLines: 5, overflow: TextOverflow.ellipsis),
              ],
              if (downloading) ...[
                const SizedBox(height: 18),
                LinearProgressIndicator(value: hasProgress ? progress : null),
                const SizedBox(height: 6),
                Text(hasProgress ? '\${(progress * 100).round()}% downloaded' : 'Preparing download…'),
              ],
              if (error != null) ...[
                const SizedBox(height: 12),
                Text(error!, style: const TextStyle(color: Colors.red)),
              ],
              if (Platform.isAndroid) ...[
                const SizedBox(height: 10),
                const Text(
                  'Android will ask you to approve the update installation. '
                  'If prompted, allow installs from Netlify Health.',
                  style: TextStyle(fontSize: 12),
                ),
              ],
            ],
          ),
          actions: [
            if (!downloading)
              TextButton(
                onPressed: () => Navigator.of(dialogContext).pop(),
                child: const Text('Later'),
              ),
            FilledButton(
              onPressed: downloading
                  ? null
                  : () async {
                      setDialogState(() {
                        downloading = true;
                        error = null;
                      });
                      try {
                        final file = await _service.download(
                          release,
                          onProgress: (received, total) {
                            if (total > 0) {
                              setDialogState(() {
                                hasProgress = true;
                                progress = (received / total).clamp(0.0, 1.0);
                              });
                            }
                          },
                        );
                        if (Platform.isAndroid) {
                          if (dialogContext.mounted) Navigator.of(dialogContext).pop();
                          await OpenFilex.open(
                            file.path,
                            type: 'application/vnd.android.package-archive',
                          );
                        } else {
                          await _startWindowsUpdate(file);
                        }
                      } catch (e) {
                        setDialogState(() {
                          downloading = false;
                          error = 'Update could not be installed: $e';
                        });
                      }
                    },
              child: Text(downloading ? 'Downloading…' : 'Download update'),
            ),
          ],
        ),
      ),
    );
  }

  Future<void> _startWindowsUpdate(File archive) async {
    final executable = File(Platform.resolvedExecutable);
    final installDirectory = executable.parent.path;
    final executableName = executable.uri.pathSegments.last;
    final temp = await Directory.systemTemp.createTemp('netlify_health_updater_');
    final script = File('\${temp.path}\${Platform.pathSeparator}apply-update.ps1');

    await script.writeAsString(r'''
param(
  [int]$AppPid,
  [string]$InstallDir,
  [string]$ArchivePath,
  [string]$ExeName
)
$ErrorActionPreference = 'Stop'
while (Get-Process -Id $AppPid -ErrorAction SilentlyContinue) {
  Start-Sleep -Milliseconds 500
}
$stage = Join-Path $env:TEMP ("NetlifyHealthStage-" + [guid]::NewGuid().ToString())
New-Item -ItemType Directory -Path $stage -Force | Out-Null
Expand-Archive -LiteralPath $ArchivePath -DestinationPath $stage -Force
$targetExe = Join-Path $stage $ExeName
if (!(Test-Path -LiteralPath $targetExe)) {
  $candidate = Get-ChildItem -LiteralPath $stage -Filter '*.exe' -Recurse | Select-Object -First 1
  if ($null -eq $candidate) { throw 'The update archive does not contain the app executable.' }
  $ExeName = $candidate.Name
}
& robocopy $stage $InstallDir /E /R:3 /W:1 /NFL /NDL /NJH /NJS | Out-Null
if ($LASTEXITCODE -gt 7) { throw "Copying the update failed (robocopy $LASTEXITCODE)." }
Start-Process -FilePath (Join-Path $InstallDir $ExeName) -WorkingDirectory $InstallDir
Start-Sleep -Seconds 2
Remove-Item -LiteralPath $stage -Recurse -Force -ErrorAction SilentlyContinue
Remove-Item -LiteralPath $ArchivePath -Force -ErrorAction SilentlyContinue
''');

    await Process.start(
      'powershell.exe',
      [
        '-NoProfile',
        '-ExecutionPolicy',
        'Bypass',
        '-File',
        script.path,
        '-AppPid',
        pid.toString(),
        '-InstallDir',
        installDirectory,
        '-ArchivePath',
        archive.path,
        '-ExeName',
        executableName,
      ],
      mode: ProcessStartMode.detached,
    );
    exit(0);
  }

  @override
  Widget build(BuildContext context) => widget.child;
}
