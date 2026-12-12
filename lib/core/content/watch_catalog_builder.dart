import 'dart:convert';
import 'dart:ui';

import '../constants/chant_songs.dart';
import '../utils/audio_metadata_reader.dart';
import 'chant_content.dart';
import 'embedded_song_artists.dart';

const Locale _zhHantLocale =
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hant');
const Locale _zhHansLocale =
    Locale.fromSubtags(languageCode: 'zh', scriptCode: 'Hans');
const Locale _enLocale = Locale('en');

/// 建立給 Apple Watch 獨立播放使用的佛曲目錄資料（不更動 [ChantConstants] 全域狀態）。
///
/// 排序與 [ChantConstants.defaultSongs] 一致，檔名固定為 `song_<id>.m4a`
/// （由 `tools/prepare_watch_audio.sh` 在建置期從 `assets/audio/*.ogg` 轉出）。
List<Map<String, dynamic>> buildWatchChantCatalog() {
  final zhHantContent = chantContentFor(_zhHantLocale);
  final zhHansContent = chantContentFor(_zhHansLocale);
  final enContent = chantContentFor(_enLocale);

  String resolveTitle(ChantSong base, ChantContent content) {
    return content.songTitles[base.id] ?? base.title;
  }

  String resolveArtist(ChantSong base, ChantContent content) {
    return content.artistNames[base.artist] ??
        (base.artist == ChantSong.defaultArtist
            ? content.defaultArtist
            : base.artist);
  }

  return [
    for (final raw in ChantConstants.defaultSongs)
      () {
        final base = raw.withAudioMetadata(
          AudioMetadata(artist: kEmbeddedSongArtists[raw.id]),
        );
        return <String, dynamic>{
          'id': base.id,
          'sourceAsset': 'assets/${base.assetPath}',
          'watchFile': 'song_${base.id}.m4a',
          'beatIntervalMs': base.effectiveBeatIntervalMs,
          'phraseMarkersMs': base.phraseMarkersMs,
          'titles': <String, String>{
            'zh-Hant': resolveTitle(base, zhHantContent),
            'zh-Hans': resolveTitle(base, zhHansContent),
            'en': resolveTitle(base, enContent),
          },
          'artists': <String, String>{
            'zh-Hant': resolveArtist(base, zhHantContent),
            'zh-Hans': resolveArtist(base, zhHansContent),
            'en': resolveArtist(base, enContent),
          },
        };
      }(),
  ];
}

/// 產生格式化 JSON 字串（LF 換行結尾），供 `ios/BuddhaCounterWatch/chant_catalog.json` 使用。
String encodeWatchChantCatalogJson() {
  const encoder = JsonEncoder.withIndent('  ');
  return '${encoder.convert(buildWatchChantCatalog())}\n';
}
