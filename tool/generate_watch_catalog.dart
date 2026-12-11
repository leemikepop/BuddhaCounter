import 'dart:io';

import 'package:buddha_counter/core/content/watch_catalog_builder.dart';
import 'package:flutter_test/flutter_test.dart';

/// 產生 Apple Watch 專用的三語佛曲目錄：
/// `flutter test tool/generate_watch_catalog.dart`
void main() {
  test('generate ios/BuddhaCounterWatch/chant_catalog.json', () {
    final output = File('ios/BuddhaCounterWatch/chant_catalog.json');
    output.parent.createSync(recursive: true);
    output.writeAsStringSync(encodeWatchChantCatalogJson());
    expect(output.existsSync(), isTrue);
  });
}
