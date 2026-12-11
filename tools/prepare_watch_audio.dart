import 'dart:convert';
import 'dart:io';

/// 依 `ios/BuddhaCounterWatch/chant_catalog.json` 將 `assets/audio/*.ogg`
/// 轉檔為 watchOS 硬體解碼的 AAC `.m4a` 至 `ios/BuddhaCounterWatch/BundledAudio/`。
///
/// 設計目的：
/// 1. Git 不重複存放兩份佛曲二進位檔。
/// 2. 確保所有 watchOS 版本皆使用硬體加速 AAC 解碼與 AVPlayerLooper 無縫循環。
/// 3. 檔名統一為 `song_<id>.m4a`，避開 macOS/watchOS 中文檔名 Unicode NFC/NFD 差異。
/// 4. 自動驗證總容量遠低於 App Store watchOS 75 MB 上限。
Future<void> main(List<String> args) async {
  final catalogFile = File('ios/BuddhaCounterWatch/chant_catalog.json');
  if (!catalogFile.existsSync()) {
    stderr.writeln('ERROR: ${catalogFile.path} not found.');
    exit(1);
  }

  final rawList = jsonDecode(catalogFile.readAsStringSync()) as List<dynamic>;
  final outDir = Directory('ios/BuddhaCounterWatch/BundledAudio');
  outDir.createSync(recursive: true);

  // 清除舊的 .m4a，確保目錄內只含最新曲目清單
  for (final entity in outDir.listSync()) {
    if (entity is File && entity.path.endsWith('.m4a')) {
      entity.deleteSync();
    }
  }

  final codec = await _selectAacEncoder();
  stdout.writeln(
    'Preparing ${rawList.length} watchOS chant audio files using encoder: $codec',
  );

  var totalBytes = 0;
  for (final item in rawList) {
    final map = item as Map<String, dynamic>;
    final sourcePath = map['sourceAsset'] as String;
    final watchFile = map['watchFile'] as String;
    final src = File(sourcePath);
    if (!src.existsSync()) {
      stderr.writeln('ERROR: Missing source audio file: $sourcePath');
      exit(1);
    }

    final dst = File('${outDir.path}/$watchFile');
    final result = await Process.run('ffmpeg', [
      '-y',
      '-v',
      'error',
      '-i',
      src.path,
      '-vn',
      '-c:a',
      codec,
      '-b:a',
      '64k',
      '-movflags',
      '+faststart',
      dst.path,
    ]);

    if (result.exitCode != 0 || !dst.existsSync() || dst.lengthSync() == 0) {
      stderr.writeln(
        'ERROR: ffmpeg failed for $sourcePath -> ${dst.path}\n${result.stderr}',
      );
      exit(1);
    }
    totalBytes += dst.lengthSync();
  }

  final totalMb = totalBytes / (1024 * 1024);
  stdout.writeln(
    'Watch audio ready: ${rawList.length} files, ${totalMb.toStringAsFixed(2)} MB total.',
  );

  if (totalMb > 65.0) {
    stderr.writeln(
      'ERROR: Bundled watch audio (${totalMb.toStringAsFixed(2)} MB) exceeds safe 65 MB budget (App Store watchOS limit is 75 MB).',
    );
    exit(1);
  } else if (totalMb > 55.0) {
    stdout.writeln(
      '::warning::Bundled watch audio is ${totalMb.toStringAsFixed(2)} MB (approaching 75 MB watchOS App Store limit).',
    );
  }
}

Future<String> _selectAacEncoder() async {
  final res = await Process.run('ffmpeg', ['-hide_banner', '-encoders']);
  final output = '${res.stdout}\n${res.stderr}';
  if (output.contains(' aac_at ')) {
    return 'aac_at';
  }
  return 'aac';
}
