import 'dart:async';

import 'package:buddha_counter/app/app_controllers.dart';
import 'package:buddha_counter/core/platform/app_platform.dart';
import 'package:buddha_counter/core/services/audio_service.dart';
import 'package:buddha_counter/core/services/storage_service.dart';
import 'package:buddha_counter/core/services/watch_sync_service.dart';
import 'package:buddha_counter/l10n/l10n.dart';
import 'package:flutter/foundation.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:shared_preferences/shared_preferences.dart';

import 'helpers/test_app.dart';

class _FakeWatchSyncClient implements WatchSyncClient {
  final StreamController<List<WatchCountBatch>> _incoming =
      StreamController<List<WatchCountBatch>>.broadcast();
  final List<WatchCountBatch> pendingToDrain = [];
  final List<List<String>> ackedCalls = [];
  final List<WatchSyncSnapshot> pushedSnapshots = [];

  @override
  bool get isSupported => true;

  @override
  Stream<List<WatchCountBatch>> get incomingBatches => _incoming.stream;

  void emitIncoming(List<WatchCountBatch> batches) {
    _incoming.add(batches);
  }

  @override
  Future<List<WatchCountBatch>> drainPendingBatches() async {
    final copy = List<WatchCountBatch>.from(pendingToDrain);
    pendingToDrain.clear();
    return copy;
  }

  @override
  Future<void> ackBatches(List<String> batchIds) async {
    ackedCalls.add(List<String>.from(batchIds));
  }

  @override
  Future<void> pushSnapshot(WatchSyncSnapshot snapshot) async {
    pushedSnapshots.add(snapshot);
  }

  @override
  void dispose() {
    _incoming.close();
  }
}

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();
  setUpTestPlatformMocks();

  group('WatchCountBatch parsing', () {
    test('parses valid batch and rejects invalid date or non-positive delta',
        () {
      final valid = WatchCountBatch.fromMap({
        'batchId': 'b-1',
        'dateKey': '2026-12-11',
        'delta': 108,
        'autoDelta': 54,
        'timestamp': 1700000000000,
      });
      expect(valid, isNotNull);
      expect(valid!.batchId, 'b-1');
      expect(valid.parseDate(), DateTime(2026, 12, 11));
      expect(valid.delta, 108);
      expect(valid.autoDelta, 54);
      expect(valid.totalDelta, 162);

      // 純自動計數批次（delta = 0, autoDelta > 0）亦為合法
      final autoOnly = WatchCountBatch.fromMap({
        'batchId': 'b-auto',
        'dateKey': '2026-12-11',
        'delta': 0,
        'autoDelta': 21,
        'timestamp': 1700000000001,
      });
      expect(autoOnly, isNotNull);
      expect(autoOnly!.delta, 0);
      expect(autoOnly.autoDelta, 21);

      expect(
        WatchCountBatch.fromMap({
          'batchId': '',
          'dateKey': '2026-12-11',
          'delta': 1,
        }),
        isNull,
      );
      expect(
        WatchCountBatch.fromMap({
          'batchId': 'b-2',
          'dateKey': '2026-02-31',
          'delta': 5,
        }),
        isNull,
      );
      expect(
        WatchCountBatch.fromMap({
          'batchId': 'b-3',
          'dateKey': '2026-12-11',
          'delta': 0,
          'autoDelta': 0,
        }),
        isNull,
      );
      expect(
        WatchCountBatch.fromMap({
          'batchId': 'b-4',
          'dateKey': '2026-12-11',
          'delta': -3,
          'autoDelta': 10,
        }),
        isNull,
      );
    });
  });

  group('PracticeController Apple Watch sync', () {
    test(
        'merges Watch batches into daily calendar records only without modifying manual counter',
        () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final client = _FakeWatchSyncClient();
      final watchSync = WatchSyncService(
        client: client,
        debounceDuration: const Duration(milliseconds: 10),
      );
      final fixedNow = DateTime(2026, 12, 11, 20, 0);

      final app = AppControllers.create(
        storage: storage,
        audio: AudioService(),
        watchSync: watchSync,
        clock: () => fixedNow,
      );
      addTearDown(app.dispose);

      // 手機端先手動按 5 下
      for (var i = 0; i < 5; i++) {
        app.practice.increment();
      }
      expect(app.practice.count, 5);
      expect(app.practice.todayPracticeCount, 5);

      // 收到 Apple Watch 離線跨日批次（昨天手動 30 聲 + 今天手動 108 聲與自動 20 聲）
      final added = await app.practice.applyWatchBatches(const [
        WatchCountBatch(
          batchId: 'batch-yesterday',
          dateKey: '2026-12-10',
          delta: 30,
          timestampMs: 1000,
        ),
        WatchCountBatch(
          batchId: 'batch-today',
          dateKey: '2026-12-11',
          delta: 108,
          autoDelta: 20,
          timestampMs: 2000,
        ),
      ]);

      expect(added, 158);
      // 手機的手動與自動計數器皆不受手錶同步影響
      expect(app.practice.count, 5);
      expect(app.practice.autoCount, 0);
      // 功課月曆紀錄各自精準累加 manual 與 auto
      expect(
        app.practice.records.getCount(DateTime(2026, 12, 10)),
        30,
      );
      final todayRecord = app.practice.records.getRecord(DateTime(2026, 12, 11));
      expect(todayRecord.manualCount, 113);
      expect(todayRecord.autoCount, 20);
      expect(todayRecord.totalCount, 133);
      expect(app.practice.todayPracticeCount, 133);
      // 昨天與今天都有精進，連續天數應為 2
      expect(app.practice.streakDays, 2);

      // 驗證已回傳 ack 與最新快照給手錶
      expect(client.ackedCalls.last, ['batch-yesterday', 'batch-today']);
      final latestSnapshot = client.pushedSnapshots.last;
      expect(latestSnapshot.todayCount, 133);
      expect(latestSnapshot.streakDays, 2);
      expect(latestSnapshot.dateKey, '2026-12-11');
      expect(latestSnapshot.languageCode, 'zh-Hant');

      // 重複送同一個 batchId 不會重複累加，但仍會 ack 讓手錶清掉佇列
      final duplicateAdded = await app.practice.applyWatchBatches(const [
        WatchCountBatch(
          batchId: 'batch-today',
          dateKey: '2026-12-11',
          delta: 108,
          autoDelta: 20,
          timestampMs: 2000,
        ),
      ]);
      expect(duplicateAdded, 0);
      expect(app.practice.todayPracticeCount, 133);
      expect(client.ackedCalls.last, ['batch-today']);
    });

    test('drains pending queue on startup and pushes locale changes to Watch',
        () async {
      SharedPreferences.setMockInitialValues({});
      final storage = await StorageService.init();
      final client = _FakeWatchSyncClient()
        ..pendingToDrain.add(
          const WatchCountBatch(
            batchId: 'offline-startup-1',
            dateKey: '2026-12-11',
            delta: 42,
            timestampMs: 3000,
          ),
        );
      final watchSync = WatchSyncService(
        client: client,
        debounceDuration: const Duration(milliseconds: 10),
      );
      final fixedNow = DateTime(2026, 12, 11, 9, 30);

      final app = AppControllers.create(
        storage: storage,
        audio: AudioService(),
        watchSync: watchSync,
        clock: () => fixedNow,
      );
      addTearDown(app.dispose);

      // 等啟動非同步 drainPendingBatches 完成
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(app.practice.count, 0);
      expect(app.practice.todayPracticeCount, 42);

      // 透過即時 EventChannel 串流再收到一筆
      client.emitIncoming(const [
        WatchCountBatch(
          batchId: 'live-stream-2',
          dateKey: '2026-12-11',
          delta: 8,
          timestampMs: 4000,
        ),
      ]);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(app.practice.todayPracticeCount, 50);

      // 切換語言與每日目標後應推送對應語系代碼與目標到 Watch
      app.practice.setDailyTargetCount(1000);
      app.locale.setAppLanguage(AppLanguage.zhHans);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(client.pushedSnapshots.last.languageCode, 'zh-Hans');
      expect(client.pushedSnapshots.last.dailyTargetCount, 1000);

      app.locale.setAppLanguage(AppLanguage.en);
      await Future<void>.delayed(const Duration(milliseconds: 20));
      expect(client.pushedSnapshots.last.languageCode, 'en');
    });
  });

  group('MethodChannelWatchSyncClient platform guard', () {
    test('isSupported is true only on native iOS, false on Android and Web',
        () {
      final client = MethodChannelWatchSyncClient();

      debugDefaultTargetPlatformOverride = TargetPlatform.android;
      AppPlatform.debugIsWebOverride = false;
      expect(client.isSupported, isFalse);

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      AppPlatform.debugIsWebOverride = true;
      expect(client.isSupported, isFalse);

      debugDefaultTargetPlatformOverride = TargetPlatform.iOS;
      AppPlatform.debugIsWebOverride = false;
      expect(client.isSupported, isTrue);

      // 測試結束前必須還原覆寫
      debugDefaultTargetPlatformOverride = null;
      AppPlatform.debugIsWebOverride = null;
      client.dispose();
    });
  });
}
