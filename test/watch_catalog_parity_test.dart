import 'dart:convert';
import 'dart:io';

import 'package:buddha_counter/core/constants/chant_songs.dart';
import 'package:buddha_counter/core/content/watch_catalog_builder.dart';
import 'package:flutter_test/flutter_test.dart';

/// 確保 Apple Watch 獨立播放的佛曲目錄與 Dart 曲庫、音檔路徑與 Xcode 專案維持一致。
void main() {
  test('ios/BuddhaCounterWatch/chant_catalog.json matches Dart chant catalog',
      () {
    final catalogFile = File('ios/BuddhaCounterWatch/chant_catalog.json');
    expect(
      catalogFile.existsSync(),
      isTrue,
      reason: 'Run `flutter test tool/generate_watch_catalog.dart` to generate',
    );

    final actual = catalogFile.readAsStringSync().replaceAll('\r\n', '\n');
    final expected = encodeWatchChantCatalogJson();
    expect(
      actual,
      expected,
      reason:
          'Watch chant catalog is out of sync. Run `flutter test tool/generate_watch_catalog.dart`.',
    );

    final entries = jsonDecode(actual) as List<dynamic>;
    expect(entries.length, ChantConstants.defaultSongs.length);

    final seenIds = <int>{};
    for (final raw in entries) {
      final item = raw as Map<String, dynamic>;
      final id = item['id'] as int;
      expect(seenIds.add(id), isTrue, reason: 'Duplicate song id: $id');

      final sourceAsset = item['sourceAsset'] as String;
      expect(
        File(sourceAsset).existsSync(),
        isTrue,
        reason: 'Missing source audio file: $sourceAsset',
      );
      expect(item['watchFile'], 'song_$id.m4a');
      expect((item['beatIntervalMs'] as num).toInt(), greaterThan(0));
      expect(item['phraseMarkersMs'], isA<List<dynamic>>());

      final titles = item['titles'] as Map<String, dynamic>;
      final artists = item['artists'] as Map<String, dynamic>;
      for (final lang in ['zh-Hant', 'zh-Hans', 'en']) {
        expect((titles[lang] as String?)?.trim(), isNotEmpty);
        expect((artists[lang] as String?)?.trim(), isNotEmpty);
      }
    }
  });

  test('Watch target files referenced in project.pbxproj exist on disk', () {
    const requiredFiles = [
      'ios/Runner/WatchSyncBridge.swift',
      'ios/BuddhaCounterWatch/BuddhaCounterWatchApp.swift',
      'ios/BuddhaCounterWatch/ContentView.swift',
      'ios/BuddhaCounterWatch/WatchCounterStore.swift',
      'ios/BuddhaCounterWatch/WatchSessionManager.swift',
      'ios/BuddhaCounterWatch/WatchChantPlayer.swift',
      'ios/BuddhaCounterWatch/WatchBeatTracker.swift',
      'ios/BuddhaCounterWatch/WatchStrings.swift',
      'ios/BuddhaCounterWatch/Info.plist',
      'ios/BuddhaCounterWatch/chant_catalog.json',
      'ios/BuddhaCounterWatch/en.lproj/InfoPlist.strings',
      'ios/BuddhaCounterWatch/zh-Hant.lproj/InfoPlist.strings',
      'ios/BuddhaCounterWatch/zh-Hans.lproj/InfoPlist.strings',
      'ios/BuddhaCounterWatch/Assets.xcassets/Contents.json',
      'ios/BuddhaCounterWatch/Assets.xcassets/AppIcon.appiconset/Contents.json',
      'ios/BuddhaCounterWatch/Assets.xcassets/AppIcon.appiconset/AppIcon.png',
      'ios/BuddhaCounterWatch/BundledAudio/.gitkeep',
    ];
    for (final path in requiredFiles) {
      expect(File(path).existsSync(), isTrue, reason: 'Missing file: $path');
    }

    final pbxproj =
        File('ios/Runner.xcodeproj/project.pbxproj').readAsStringSync();
    expect(pbxproj, contains('WatchSyncBridge.swift'));
    expect(pbxproj, contains('WatchBeatTracker.swift'));
    expect(pbxproj, contains('BuddhaCounterWatch'));
    expect(pbxproj, contains('app.CountApp.watchkitapp'));
    expect(pbxproj, contains('Embed Watch Content'));
    expect(pbxproj, contains('CountApp_Watch_AppStore'));
  });
}
