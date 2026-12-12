import 'dart:async';
import 'dart:io' show Platform;
import 'dart:ui' show Locale;

import 'package:flutter/foundation.dart';
import 'package:flutter/services.dart';

import '../../l10n/app_language.dart';
import '../platform/app_platform.dart';

/// 來自 Apple Watch 的單筆離線／即時念佛計數批次。
///
/// 每個批次皆帶不可變 [batchId] 與對應日期 [dateKey]（`yyyy-MM-dd`），
/// 支援手動聲數 [delta] 與自動計數聲數 [autoDelta]，
/// 即使手錶離線跨越多日，連回 iPhone 後仍能把聲數精準歸入正確日期且不重複累加。
class WatchCountBatch {
  const WatchCountBatch({
    required this.batchId,
    required this.dateKey,
    this.delta = 0,
    this.autoDelta = 0,
    required this.timestampMs,
  });

  final String batchId;
  final String dateKey;
  final int delta;
  final int autoDelta;
  final int timestampMs;

  int get totalDelta => delta + autoDelta;

  static WatchCountBatch? fromMap(Map<dynamic, dynamic> map) {
    final batchId = (map['batchId'] as String?)?.trim() ?? '';
    final dateKey = (map['dateKey'] as String?)?.trim() ?? '';
    final delta = (map['delta'] as num?)?.toInt() ?? 0;
    final autoDelta = (map['autoDelta'] as num?)?.toInt() ?? 0;
    final timestampMs = (map['timestamp'] as num?)?.toInt() ?? 0;
    if (batchId.isEmpty ||
        dateKey.isEmpty ||
        delta < 0 ||
        autoDelta < 0 ||
        (delta + autoDelta) <= 0) {
      return null;
    }
    final batch = WatchCountBatch(
      batchId: batchId,
      dateKey: dateKey,
      delta: delta,
      autoDelta: autoDelta,
      timestampMs: timestampMs,
    );
    if (batch.parseDate() == null) return null;
    return batch;
  }

  /// 解析 `yyyy-MM-dd`；格式不合法或日期溢位（如 2026-02-31）回傳 null。
  DateTime? parseDate() {
    final parts = dateKey.split('-');
    if (parts.length != 3) return null;
    final year = int.tryParse(parts[0]);
    final month = int.tryParse(parts[1]);
    final day = int.tryParse(parts[2]);
    if (year == null || month == null || day == null) return null;
    if (year < 2000 || year > 2100 || month < 1 || month > 12 || day < 1) {
      return null;
    }
    final dt = DateTime(year, month, day);
    if (dt.year != year || dt.month != month || dt.day != day) return null;
    return dt;
  }
}

/// iPhone 推送給 Apple Watch 的功課狀態快照。
class WatchSyncSnapshot {
  const WatchSyncSnapshot({
    required this.todayCount,
    required this.dailyTargetCount,
    required this.streakDays,
    required this.dateKey,
    required this.languageCode,
    required this.updatedAtMs,
  });

  final int todayCount;
  final int dailyTargetCount;
  final int streakDays;
  final String dateKey;
  final String languageCode;
  final int updatedAtMs;

  Map<String, dynamic> toMap() => <String, dynamic>{
        'todayCount': todayCount,
        'dailyTargetCount': dailyTargetCount,
        'streakDays': streakDays,
        'dateKey': dateKey,
        'languageCode': languageCode,
        'updatedAt': updatedAtMs,
      };
}

/// 平台橋接介面（正式 iOS 走 WatchConnectivity，測試可注入假實作）。
abstract class WatchSyncClient {
  bool get isSupported;
  Stream<List<WatchCountBatch>> get incomingBatches;
  Future<List<WatchCountBatch>> drainPendingBatches();
  Future<void> ackBatches(List<String> batchIds);
  Future<void> pushSnapshot(WatchSyncSnapshot snapshot);
  void dispose();
}

/// iOS 原生 WatchSyncBridge.swift 的 MethodChannel / EventChannel 實作。
class MethodChannelWatchSyncClient implements WatchSyncClient {
  MethodChannelWatchSyncClient({
    MethodChannel? methodChannel,
    EventChannel? eventChannel,
  })  : _methods = methodChannel ?? const MethodChannel(methodChannelName),
        _events = eventChannel ?? const EventChannel(eventChannelName);

  static const String methodChannelName = 'buddha_counter/watch_sync';
  static const String eventChannelName = 'buddha_counter/watch_sync/events';

  final MethodChannel _methods;
  final EventChannel _events;
  final StreamController<List<WatchCountBatch>> _incomingController =
      StreamController<List<WatchCountBatch>>.broadcast();
  StreamSubscription<dynamic>? _eventSubscription;
  bool _listening = false;

  @override
  bool get isSupported => AppPlatform.isNativeIOS;

  @override
  Stream<List<WatchCountBatch>> get incomingBatches {
    _ensureListening();
    return _incomingController.stream;
  }

  void _ensureListening() {
    if (_listening || !isSupported) return;
    _listening = true;
    try {
      _eventSubscription = _events.receiveBroadcastStream().listen(
        (dynamic event) {
          final batches = _parseBatchList(event);
          if (batches.isNotEmpty && !_incomingController.isClosed) {
            _incomingController.add(batches);
          }
        },
        onError: (Object error) {
          debugPrint('WatchSyncClient event error: $error');
        },
      );
    } catch (e) {
      debugPrint('WatchSyncClient listen failed: $e');
    }
  }

  @override
  Future<List<WatchCountBatch>> drainPendingBatches() async {
    if (!isSupported) return const [];
    try {
      final raw = await _methods.invokeMethod<dynamic>('drainPendingBatches');
      return _parseBatchList(raw);
    } on MissingPluginException {
      return const [];
    } catch (e) {
      debugPrint('WatchSyncClient.drainPendingBatches error: $e');
      return const [];
    }
  }

  @override
  Future<void> ackBatches(List<String> batchIds) async {
    if (!isSupported || batchIds.isEmpty) return;
    try {
      await _methods.invokeMethod<void>('ackBatches', {
        'batchIds': batchIds,
      });
    } on MissingPluginException {
      // 測試或無原生端環境略過
    } catch (e) {
      debugPrint('WatchSyncClient.ackBatches error: $e');
    }
  }

  @override
  Future<void> pushSnapshot(WatchSyncSnapshot snapshot) async {
    if (!isSupported) return;
    try {
      await _methods.invokeMethod<void>('pushSnapshot', snapshot.toMap());
    } on MissingPluginException {
      // 測試或無原生端環境略過
    } catch (e) {
      debugPrint('WatchSyncClient.pushSnapshot error: $e');
    }
  }

  @override
  void dispose() {
    _eventSubscription?.cancel();
    _eventSubscription = null;
    if (!_incomingController.isClosed) {
      _incomingController.close();
    }
  }

  static List<WatchCountBatch> _parseBatchList(dynamic raw) {
    if (raw is Map) {
      final single = WatchCountBatch.fromMap(raw);
      return single == null ? const [] : [single];
    }
    if (raw is! List) return const [];
    final result = <WatchCountBatch>[];
    for (final item in raw) {
      if (item is Map) {
        final parsed = WatchCountBatch.fromMap(item);
        if (parsed != null) result.add(parsed);
      }
    }
    return result;
  }
}

/// Apple Watch 同步服務（僅在原生 iOS 生效，Android 與 Web 安全略過）。
class WatchSyncService {
  WatchSyncService({
    WatchSyncClient? client,
    Duration debounceDuration = const Duration(milliseconds: 800),
  })  : _client = client ?? MethodChannelWatchSyncClient(),
        _debounceDuration = debounceDuration,
        _skipDebounceInTests = client == null;

  final WatchSyncClient _client;
  final Duration _debounceDuration;
  final bool _skipDebounceInTests;

  Timer? _debounceTimer;
  bool _disposed = false;

  /// 同步給 Apple Watch 的目前語言（由 LocaleController 推送）。
  Locale locale = kZhHant;

  /// 將 Flutter Locale 轉為 Watch 端識別的標準語系代碼（`zh-Hant` / `zh-Hans` / `en`）。
  static String watchLanguageCode(Locale locale) {
    if (locale.languageCode == 'zh') {
      return locale.scriptCode == 'Hans' ? 'zh-Hans' : 'zh-Hant';
    }
    return 'en';
  }

  String get languageCode => watchLanguageCode(locale);

  bool get isSupported => _client.isSupported;

  Stream<List<WatchCountBatch>> get incomingBatches => _client.incomingBatches;

  Future<List<WatchCountBatch>> drainPendingBatches() =>
      _client.drainPendingBatches();

  Future<void> ackBatches(List<String> batchIds) =>
      _client.ackBatches(batchIds);

  /// 防抖推送最新快照到 Apple Watch（避免連點時高頻跨裝置傳輸）。
  void scheduleSnapshotPush(WatchSyncSnapshot Function() snapshotBuilder) {
    if (_disposed || !isSupported) return;
    if (_skipDebounceInTests &&
        !kIsWeb &&
        Platform.environment.containsKey('FLUTTER_TEST')) {
      return;
    }
    _debounceTimer?.cancel();
    _debounceTimer = Timer(_debounceDuration, () {
      if (_disposed) return;
      unawaited(_client.pushSnapshot(snapshotBuilder()));
    });
  }

  /// 取消防抖並立即推送最新快照（例如 App 退背景、收到 Watch 批次後、切換語言時）。
  Future<void> flushSnapshot(WatchSyncSnapshot snapshot) async {
    _debounceTimer?.cancel();
    _debounceTimer = null;
    if (_disposed || !isSupported) return;
    await _client.pushSnapshot(snapshot);
  }

  void dispose() {
    _disposed = true;
    _debounceTimer?.cancel();
    _debounceTimer = null;
    _client.dispose();
  }
}
