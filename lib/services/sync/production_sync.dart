// lib/services/sync/production_sync.dart
//
// Mixin: ProductionSync on SyncServiceBase
// المسؤولية: مزامنة جدولَي live_sessions + flexo_production_reports
//   • القناتان: _liveSessionsChannel + _productionChannel
//   • الـ Callbacks: _onLiveSessionChange + _onFlexoProductionReportChange
//   • المزامنة المبدئية: _initLiveSessions + _initFlexoProductionReports
//   • الـ Helpers: _reportToHive
//
// ⚠️ لا تعدّل هذا الملف إلا عند تغيير منطق جلسات الإنتاج أو تقاريرها حصراً.
//
// 🔑 part of sync_service.dart — نفس الـ library → يرى جميع الـ private.
//    mixin on SyncServiceBase → يرى _supabase + _scheduleReconnect + _reconnectAttempts.

part of '../sync_service.dart';

class _RecentProductionReport {
  final String machineName;
  final String clientName;
  final String productName;
  final DateTime timestamp;

  _RecentProductionReport({
    required this.machineName,
    required this.clientName,
    required this.productName,
    required this.timestamp,
  });
}

mixin ProductionSync on SyncServiceBase {
  // ─── حقول القنوات ────────────────────────────────────────────────
  RealtimeChannel? _productionChannel;
  RealtimeChannel? _lineProductionChannel;
  RealtimeChannel? _liveSessionsChannel;
  RealtimeChannel? _flexoArchivedReportsChannel;
  RealtimeChannel? _lineArchivedReportsChannel;
  RealtimeChannel? _crushingArchivedReportsChannel;
  RealtimeChannel? _dieCuttingProductionChannel;
  RealtimeChannel? _stapleProductionChannel;
  RealtimeChannel? _stapleArchivedReportsChannel;

  // ─── تتبع تقارير الإنتاج الواصلة حديثاً لمنع إشعار "إلغاء أوردر" الكاذب ───
  final List<_RecentProductionReport> _recentProductionReports = [];

  void _recordRecentProductionReport({
    required String machineName,
    required String clientName,
    required String productName,
  }) {
    final now = DateTime.now();
    _recentProductionReports.removeWhere(
      (entry) => now.difference(entry.timestamp) > const Duration(seconds: 30),
    );
    _recentProductionReports.add(
      _RecentProductionReport(
        machineName: machineName.trim().toLowerCase(),
        clientName: clientName.trim().toLowerCase(),
        productName: productName.trim().toLowerCase(),
        timestamp: now,
      ),
    );
  }

  bool _hasRecentProductionReport({
    required String machineName,
    required String clientName,
    required String productName,
    Duration window = const Duration(seconds: 10),
  }) {
    final now = DateTime.now();
    _recentProductionReports.removeWhere(
      (entry) => now.difference(entry.timestamp) > const Duration(seconds: 30),
    );

    final normMachine = machineName.trim().toLowerCase();
    final normClient = clientName.trim().toLowerCase();
    final normProduct = productName.trim().toLowerCase();

    for (final entry in _recentProductionReports) {
      if (now.difference(entry.timestamp) > window) continue;

      final machineMatch = normMachine.isNotEmpty &&
          entry.machineName.isNotEmpty &&
          entry.machineName == normMachine;
      final clientMatch = normClient.isNotEmpty &&
          entry.clientName.isNotEmpty &&
          entry.clientName == normClient;
      final productMatch = normProduct.isNotEmpty &&
          entry.productName.isNotEmpty &&
          entry.productName == normProduct;

      if (machineMatch && clientMatch) return true;
      if (clientMatch && (normMachine.isEmpty || entry.machineName.isEmpty)) {
        return true;
      }
      if (machineMatch && (normClient.isEmpty || entry.clientName.isEmpty)) {
        return true;
      }
      if (machineMatch && productMatch) return true;
      if (clientMatch && productMatch) return true;
      if (normMachine.isEmpty && normClient.isEmpty && normProduct.isEmpty) {
        return true;
      }
    }
    return false;
  }

  // ─── مساعد: هل يجب تخطي الإشعار (صاحب العملية على Windows)؟ ────────────
  // على Windows: نتجاهل الإشعار فقط إذا كان created_by = المستخدم الحالي
  bool _isOwnAction(Map<String, dynamic> record) {
    if (kIsWeb || !Platform.isWindows) return false;
    final recordCreatedBy = record['created_by']?.toString();
    if (recordCreatedBy == null || recordCreatedBy.isEmpty) return false;
    final settingsBox =
        Hive.isBoxOpen('settings') ? Hive.box('settings') : null;
    final currentUserId = settingsBox?.get('user_id')?.toString() ??
        settingsBox?.get('supabase_user_id')?.toString();
    return currentUserId != null && currentUserId == recordCreatedBy;
  }

  // ==============================================================
  // Initial Sync
  // ==============================================================

  /// المزامنة المبدئية لجدول live_sessions → Hive box: flexo_live_sessions
  Future<void> _initLiveSessions(String factoryId) async {
    try {
      final liveSessionsResponse = await _supabase
          .from('live_sessions')
          .select()
          .eq('factory_id', factoryId);

      final liveSessionsBox = Hive.isBoxOpen('flexo_live_sessions')
          ? Hive.box<LiveSession>('flexo_live_sessions')
          : await Hive.openBox<LiveSession>('flexo_live_sessions');

      // ✅ الحفاظ على الجلسات المجدولة محلياً قبل المسح
      final scheduledSessions = <dynamic, LiveSession>{};
      for (var i = 0; i < liveSessionsBox.length; i++) {
        final session = liveSessionsBox.getAt(i);
        if (session != null && session.status == 'scheduled') {
          scheduledSessions[session.id] = session;
        }
      }

      final Map<dynamic, LiveSession> sessionsMap = {};
      final now = DateTime.now();

      for (final record in liveSessionsResponse) {
        final session = LiveSession.fromJson(record);
        // ✅ استبعاد الجلسات التي مر عليها أكثر من 24 ساعة (Ghost Sessions)
        // لكن نحافظ على الجلسات المجدولة (status == 'scheduled') دائماً
        final sessionAge =
            now.toUtc().difference(session.startTime.toUtc()).abs();
        if (session.status == 'scheduled' || sessionAge.inHours < 24) {
          sessionsMap[session.id] = session;
        } else {
          debugPrint(
              '🧹 ProductionSync: تجاهل جلسة Ghost للماكينة: ${session.machineName}');
        }
      }

      // دمج الجلسات المجدولة المحلية مع ما جاء من السحابة (الأولوية للسحابة للجلسات النشطة)
      for (var key in scheduledSessions.keys) {
        if (!sessionsMap.containsKey(key)) {
          sessionsMap[key] = scheduledSessions[key]!;
          debugPrint(
              '💾 ProductionSync: تم الحفاظ على جلسة مجدولة محلية: ${scheduledSessions[key]!.machineName}');
        }
      }

      await liveSessionsBox.clear();
      if (Hive.isBoxOpen('live_sessions')) {
        await Hive.box<LiveSession>('live_sessions').clear();
      }

      for (var key in sessionsMap.keys) {
        await liveSessionsBox.put(key, sessionsMap[key]!);
        if (Hive.isBoxOpen('live_sessions')) {
          await Hive.box<LiveSession>('live_sessions')
              .put(key, sessionsMap[key]!);
        }
      }
      debugPrint(
        '✅ ProductionSync: تم استرجاع ${sessionsMap.length} جلسة نشطة '
        '(من إجمالي ${liveSessionsResponse.length}) + ${scheduledSessions.length} مجدولة محفوظة.',
      );
    } catch (e) {
      debugPrint('❌ ProductionSync._initLiveSessions: $e');
    }
  }

  /// المزامنة المبدئية لجدول flexo_production_reports و line_production_reports → Hive box: flexo_production_reports_box
  Future<void> _initProductionReports(String factoryId) async {
    try {
      final resFlexo = await _supabase
          .from('flexo_production_reports')
          .select()
          .or('factory_id.eq.$factoryId,factory_id.is.null');

      final resLine = await _supabase
          .from('line_production_reports')
          .select()
          .or('factory_id.eq.$factoryId,factory_id.is.null');

      final res = [...resFlexo, ...resLine];
      // فرز محلي حسب date ثم end_time تنازلياً
      res.sort((a, b) {
        final dateComparison = (b['date']?.toString() ?? '')
            .compareTo(a['date']?.toString() ?? '');
        if (dateComparison != 0) return dateComparison;
        return (b['end_time']?.toString() ?? '')
            .compareTo(a['end_time']?.toString() ?? '');
      });

      final box = Hive.isBoxOpen('flexo_production_reports_box')
          ? Hive.box<FlexoProductionReport>('flexo_production_reports_box')
          : await Hive.openBox<FlexoProductionReport>(
              'flexo_production_reports_box');

      // ✅ حفظ نسخة مؤقتة لتفادي فقدان البيانات المحلية ثم مسح الصندوق
      final Map<dynamic, dynamic> tempMap = box.toMap();
      await box.clear();

      if (res.isEmpty) {
        debugPrint(
            '⚠️ [Safe Pull] بيانات التقارير من السيرفر فارغة، استعادة البيانات المحلية (${tempMap.length} سجل).');
        for (final entry in tempMap.entries) {
          await box.put(entry.key, entry.value);
        }
        return;
      }

      for (final r in res) {
        final syncId = r['sync_id']?.toString() ?? r['id']?.toString();
        if (syncId == null) {
          continue;
        }

        final existing = tempMap[syncId];
        Map<String, dynamic> updatedData = Map<String, dynamic>.from(r);

        if (existing != null) {
          final double existingWeight = existing.weight ?? 0.0;
          final double currentWeight =
              double.tryParse(r['weight']?.toString() ?? '0') ?? 0.0;
          if (currentWeight == 0 && existingWeight > 0) {
            updatedData['weight'] = existingWeight;
          }

          final List existingLayers = existing.paperLayers ?? [];
          final List currentLayers = r['paper_layers'] as List? ?? [];
          if (currentLayers.isEmpty && existingLayers.isNotEmpty) {
            updatedData['paper_layers'] = existingLayers;
          }

          // ✅ حماية حالة التقرير: إذا كان السيرفر لا يُعيد 'status' أو يُعيد قيمة خاطئة،
          // نحتفظ بالحالة المحلية (pending/approved) لتفادي الكتابة فوقها
          if (!r.containsKey('status') || r['status'] == null) {
            updatedData['status'] = existing.status;
          }
        }

        await box.put(syncId, FlexoProductionReport.fromJson(updatedData));
      }
      debugPrint(
          '✅ ProductionSync: تم استرجاع ${res.length} production_reports (flexo + line).');
    } catch (e) {
      debugPrint('❌ ProductionSync._initProductionReports: $e');
    }
  }

  /// المزامنة المبدئية لجدول die_cutting_production_reports → Hive box: die_cutting_production_reports
  Future<void> _initDieCuttingReports(String factoryId) async {
    try {
      final res = await _supabase
          .from('die_cutting_production_reports')
          .select()
          .or('factory_id.eq.$factoryId,factory_id.is.null')
          .order('report_date', ascending: false);

      final box = Hive.isBoxOpen('die_cutting_production_reports')
          ? Hive.box<DieCuttingProductionReport>(
              'die_cutting_production_reports')
          : await Hive.openBox<DieCuttingProductionReport>(
              'die_cutting_production_reports');

      // ✅ حفظ نسخة مؤقتة لتفادي فقدان البيانات المحلية
      final Map<dynamic, dynamic> tempMap = box.toMap();
      await box.clear();

      if (res.isEmpty) {
        debugPrint(
            '⚠️ [Safe Pull] بيانات التقارير (die_cutting) فارغة، استعادة البيانات المحلية (${tempMap.length} سجل).');
        for (final entry in tempMap.entries) {
          await box.put(entry.key, entry.value);
        }
        return;
      }

      for (final r in res) {
        final syncId = r['sync_id']?.toString() ?? r['id']?.toString();
        if (syncId == null) continue;
        final reportObj = DieCuttingProductionReport.fromJson(r);
        await box.put(syncId, reportObj);
      }
      debugPrint(
          '✅ ProductionSync: تم استرجاع ${res.length} die_cutting_production_reports.');
    } catch (e) {
      debugPrint('❌ ProductionSync._initDieCuttingReports: $e');
    }
  }

  /// المزامنة المبدئية لجدول staple_production_reports → Hive box: staple_production_reports_box
  Future<void> _initStapleProductionReports(String factoryId) async {
    try {
      final res = await _supabase
          .from('staple_production_reports')
          .select()
          .or('factory_id.eq.$factoryId,factory_id.is.null')
          .order('report_date', ascending: false);

      final box = Hive.isBoxOpen('staple_production_reports_box')
          ? Hive.box<StapleProductionReport>('staple_production_reports_box')
          : await Hive.openBox<StapleProductionReport>(
              'staple_production_reports_box');

      final Map<dynamic, dynamic> tempMap = box.toMap();
      await box.clear();

      if (res.isEmpty) {
        debugPrint(
            '⚠️ [Safe Pull] بيانات التقارير (staple) فارغة، استعادة البيانات المحلية (${tempMap.length} سجل).');
        for (final entry in tempMap.entries) {
          await box.put(entry.key, entry.value);
        }
        return;
      }

      for (final r in res) {
        final syncId = r['sync_id']?.toString() ?? r['id']?.toString();
        if (syncId == null) continue;

        Map<String, dynamic> updatedData = Map<String, dynamic>.from(r);
        final existing = tempMap[syncId];
        if (existing != null) {
          if (!r.containsKey('status') || r['status'] == null) {
            updatedData['status'] = existing.status;
          }
        }
        final reportObj = StapleProductionReport.fromJson(updatedData);
        await box.put(syncId, reportObj);
      }
      debugPrint(
          '✅ ProductionSync: تم استرجاع ${res.length} staple_production_reports.');
    } catch (e) {
      debugPrint('❌ ProductionSync._initStapleProductionReports: $e');
    }
  }

  /// المزامنة المبدئية لجداول الأرشيف المتفرقة → Hive boxes
  Future<void> _initArchivedReports(String factoryId) async {
    try {
      final flexoBox = Hive.isBoxOpen('flexoArchive')
          ? Hive.box('flexoArchive')
          : await Hive.openBox('flexoArchive');
      final lineBox = Hive.isBoxOpen('lineArchive')
          ? Hive.box('lineArchive')
          : await Hive.openBox('lineArchive');
      final crushingBox = Hive.isBoxOpen('crushingArchive')
          ? Hive.box('crushingArchive')
          : await Hive.openBox('crushingArchive');
      final stapleBox = Hive.isBoxOpen('stapleArchive')
          ? Hive.box('stapleArchive')
          : await Hive.openBox('stapleArchive');

      // 1. Flexo
      final flexoRes = <dynamic>[];
      const pageSize = 1000;
      var from = 0;
      while (true) {
        final page = await _supabase
            .from('flexo_archived_reports')
            .select()
            .or('factory_id.eq.$factoryId,factory_id.is.null')
            .order('date', ascending: false)
            .range(from, from + pageSize - 1);
        flexoRes.addAll(page);
        if (page.length < pageSize) break;
        from += pageSize;
      }
      await _populateArchiveBox(flexoBox, flexoRes);

      // 2. Line
      final lineRes = <dynamic>[];
      from = 0;
      while (true) {
        final page = await _supabase
            .from('line_archived_reports')
            .select()
            .or('factory_id.eq.$factoryId,factory_id.is.null')
            .order('date', ascending: false)
            .range(from, from + pageSize - 1);
        lineRes.addAll(page);
        if (page.length < pageSize) break;
        from += pageSize;
      }
      await _populateArchiveBox(lineBox, lineRes);

      // 3. Crushing
      final crushingRes = <dynamic>[];
      from = 0;
      while (true) {
        final page = await _supabase
            .from('die_cutting_archived_reports')
            .select()
            .or('factory_id.eq.$factoryId,factory_id.is.null')
            .order('report_date', ascending: false)
            .range(from, from + pageSize - 1);
        crushingRes.addAll(page);
        if (page.length < pageSize) break;
        from += pageSize;
      }
      await _populateArchiveBox(crushingBox, crushingRes, isCrushing: true);

      // 4. Staple
      final stapleRes = <dynamic>[];
      from = 0;
      while (true) {
        final page = await _supabase
            .from('staple_archived_reports')
            .select()
            .or('factory_id.eq.$factoryId,factory_id.is.null')
            .order('report_date', ascending: false)
            .range(from, from + pageSize - 1);
        stapleRes.addAll(page);
        if (page.length < pageSize) break;
        from += pageSize;
      }
      await _populateArchiveBox(stapleBox, stapleRes,
          isCrushing:
              true); // Using isCrushing: true to reuse the department injection logic if missing, but we'll adapt later if needed. Actually it's better to just pass isCrushing: false and ensure _reportToHive maps it. But let's check what staple_archived_reports has.
      // Wait, let's just pass it as isCrushing: true to ensure 'report_date' is parsed correctly. Let's fix that below.

      debugPrint('✅ ProductionSync: تم استرجاع تقارير الأرشيف الموزعة بنجاح.');
    } catch (e) {
      debugPrint('❌ ProductionSync._initArchivedReports: $e');
    }
  }

  Future<void> _populateArchiveBox(Box targetBox, List<dynamic> res,
      {bool isCrushing = false}) async {
    // ✅ حفظ نسخة مؤقتة من الصندوق لتفادي فقدان البيانات المحلية (مثل الوزن) التي لا تخزن في السيرفر
    final Map<dynamic, dynamic> tempMap = targetBox.toMap();
    final uniqueSyncIds = <dynamic>{};
    var missingSyncIds = 0;
    for (final r in res) {
      if (r is! Map) continue;
      final syncId = r['sync_id'] ?? r['id'];
      if (syncId == null || syncId.toString().trim().isEmpty) {
        missingSyncIds++;
      } else {
        uniqueSyncIds.add(syncId.toString());
      }
    }
    debugPrint(
        '📊 [Archive Pull] الصفوف=${res.length}, ids الفريدة=${uniqueSyncIds.length}, ids مفقودة=$missingSyncIds');

    // ✅ مسح الصندوق المحلي بالكامل لإزالة التقارير المحذوفة (Ghost Records)
    await targetBox.clear();

    // ✅ حماية: إذا كان السيرفر فارغاً، استعد البيانات المحلية لمنع فقدانها
    if (res.isEmpty) {
      debugPrint(
          '⚠️ [Archive Safe Pull] السيرفر فارغ، استعادة البيانات المحلية (${tempMap.length} سجل).');
      for (final entry in tempMap.entries) {
        await targetBox.put(entry.key, entry.value);
      }
      return;
    }

    for (final r in res) {
      // ✅ جدول die_cutting_archived_reports لا يحتوي على عمود department
      // نضيفه يدوياً قبل استدعاء _reportToHive
      final Map<String, dynamic> record = isCrushing && r['department'] == null
          ? {...Map<String, dynamic>.from(r), 'department': 'crushing'}
          : Map<String, dynamic>.from(r);

      final hiveRecord = _reportToHive(record);
      final syncId = record['sync_id'] ?? record['id'];
      if (syncId == null) continue;
      hiveRecord['sync_id'] = syncId;

      // نقرأ من النسخة المؤقتة بدلاً من الصندوق المفرغ
      final existing = tempMap[syncId];
      if (existing is Map && existing['data'] is Map) {
        final existingData = existing['data'] as Map;
        final existingW = existingData['weight'] ?? 0;
        final double existingWeightVal = existingW is num
            ? existingW.toDouble()
            : (double.tryParse(existingW.toString()) ?? 0.0);
        final currentW = hiveRecord['weight'] ?? 0;
        final double currentWeightVal = currentW is num
            ? currentW.toDouble()
            : (double.tryParse(currentW.toString()) ?? 0.0);

        if (currentWeightVal == 0 && existingWeightVal > 0) {
          hiveRecord['weight'] = existingWeightVal;
          if (hiveRecord['dimensions'] is Map) {
            (hiveRecord['dimensions'] as Map)['weight'] = existingWeightVal;
          }
        }
        final currentLayers = hiveRecord['paperLayers'] is List
            ? (hiveRecord['paperLayers'] as List)
            : [];
        final existingLayers = existingData['paperLayers'] is List
            ? (existingData['paperLayers'] as List)
            : [];
        if (currentLayers.isEmpty && existingLayers.isNotEmpty) {
          hiveRecord['paperLayers'] = existingLayers;
          if (hiveRecord['dimensions'] is Map) {
            (hiveRecord['dimensions'] as Map)['paperLayers'] = existingLayers;
          }
        }
      }

      final archiveEntry = {
        'type': 'REPORT',
        'data': hiveRecord,
        'archiveDate': isCrushing
            ? (r['report_date']?.toString() ??
                r['date']?.toString() ??
                DateTime.now().toIso8601String())
            : (r['date']?.toString() ??
                r['report_date']?.toString() ??
                DateTime.now().toIso8601String()),
      };
      await targetBox.put(syncId, archiveEntry);
    }
  }

  // ==============================================================
  // Channel Setup & Teardown
  // ==============================================================

  /// إعداد قناتَي Real-time الخاصتين بجلسات الإنتاج والتقارير
  void _setupProductionChannels(String factoryId) {
    final filter = PostgresChangeFilter(
      type: PostgresChangeFilterType.eq,
      column: 'factory_id',
      value: factoryId,
    );

    // ─── flexo_production_reports ────────────────────────────────────────
    _productionChannel = _supabase
        .channel('rt_flexo_production_reports_${factoryId}_v2')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'flexo_production_reports',
          filter: filter,
          callback: (payload) {
            debugPrint(
              '📥 [flexo_production_reports] event=${payload.eventType} '
              'new=${payload.newRecord} old=${payload.oldRecord}',
            );
            _onProductionReportChange(
                payload, factoryId, 'flexo_production_reports');
          },
        )
        .subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        debugPrint(
            '✅ SUBSCRIBED → flexo_production_reports (factory: $factoryId)');
        _reconnectAttempts['production_channels'] = 0;
      } else if (status == RealtimeSubscribeStatus.timedOut) {
        debugPrint(
            '⏱️ TIMEOUT → flexo_production_reports — جدولة إعادة الاتصال...');
        _scheduleReconnect('production_channels', () async {
          await _tearDownProductionChannels();
          _setupProductionChannels(factoryId);
        });
      } else if (status == RealtimeSubscribeStatus.channelError) {
        debugPrint('❌ CHANNEL ERROR → flexo_production_reports: $error');
        _scheduleReconnect('production_channels', () async {
          await _tearDownProductionChannels();
          _setupProductionChannels(factoryId);
        });
      } else {
        debugPrint('📡 flexo_production_reports: $status ${error ?? ""}');
      }
    });

    // ─── line_production_reports ─────────────────────────────────────────
    _lineProductionChannel = _supabase
        .channel('rt_line_production_reports_${factoryId}_v1')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'line_production_reports',
          filter: filter,
          callback: (payload) {
            debugPrint(
              '📥 [line_production_reports] event=${payload.eventType} '
              'new=${payload.newRecord} old=${payload.oldRecord}',
            );
            _onProductionReportChange(
                payload, factoryId, 'line_production_reports');
          },
        )
        .subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        debugPrint(
            '✅ SUBSCRIBED → line_production_reports (factory: $factoryId)');
        _reconnectAttempts['line_production_channels'] = 0;
      } else if (status == RealtimeSubscribeStatus.timedOut) {
        debugPrint(
            '⏱️ TIMEOUT → line_production_reports — جدولة إعادة الاتصال...');
        _scheduleReconnect('line_production_channels', () async {
          await _tearDownProductionChannels();
          _setupProductionChannels(factoryId);
        });
      } else if (status == RealtimeSubscribeStatus.channelError) {
        debugPrint('❌ CHANNEL ERROR → line_production_reports: $error');
        _scheduleReconnect('line_production_channels', () async {
          await _tearDownProductionChannels();
          _setupProductionChannels(factoryId);
        });
      } else {
        debugPrint('📡 line_production_reports: $status ${error ?? ""}');
      }
    });

    // ─── live_sessions ─────────────────────────────────────────────
    _liveSessionsChannel = _supabase
        .channel('rt_live_sessions_${factoryId}_v2')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'live_sessions',
          filter: filter,
          callback: (payload) {
            debugPrint(
              '📥 [live_sessions] event=${payload.eventType} '
              'new=${payload.newRecord} old=${payload.oldRecord}',
            );
            _onLiveSessionChange(payload, factoryId);
          },
        )
        .subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        debugPrint('✅ SUBSCRIBED → live_sessions (factory: $factoryId)');
        _reconnectAttempts['production_channels'] = 0;
      } else if (status == RealtimeSubscribeStatus.timedOut) {
        debugPrint('⏱️ TIMEOUT → live_sessions — جدولة إعادة الاتصال...');
        _scheduleReconnect('production_channels', () async {
          await _tearDownProductionChannels();
          _setupProductionChannels(factoryId);
        });
      } else if (status == RealtimeSubscribeStatus.channelError) {
        debugPrint('❌ CHANNEL ERROR → live_sessions: $error');
        _scheduleReconnect('production_channels', () async {
          await _tearDownProductionChannels();
          _setupProductionChannels(factoryId);
        });
      } else {
        debugPrint('📡 live_sessions: $status ${error ?? ""}');
      }
    });

    // ─── flexo_archived_reports ──────────────────────────────────────────
    _flexoArchivedReportsChannel = _supabase
        .channel('rt_flexo_archived_reports_${factoryId}_v1')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'flexo_archived_reports',
          filter: filter,
          callback: (payload) {
            _onArchivedReportChange(payload, factoryId,
                boxName: 'flexoArchive');
          },
        )
        .subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        debugPrint(
            '✅ SUBSCRIBED → flexo_archived_reports (factory: $factoryId)');
        _reconnectAttempts['archived_reports_channel'] = 0;
      } else if (status == RealtimeSubscribeStatus.closed) {
        debugPrint('📡 flexo_archived_reports: $status');
      } else {
        debugPrint(
            '❌ FAILED/STATUS → flexo_archived_reports: status=$status, error=$error');
        if (status == RealtimeSubscribeStatus.timedOut ||
            status == RealtimeSubscribeStatus.channelError) {
          _scheduleReconnect('archived_reports_channel', () async {
            await _tearDownProductionChannels();
            _setupProductionChannels(factoryId);
          });
        }
      }
    });

    // ─── line_archived_reports ──────────────────────────────────────────
    _lineArchivedReportsChannel = _supabase
        .channel('rt_line_archived_reports_${factoryId}_v1')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'line_archived_reports',
          filter: filter,
          callback: (payload) {
            _onArchivedReportChange(payload, factoryId, boxName: 'lineArchive');
          },
        )
        .subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        debugPrint(
            '✅ SUBSCRIBED → line_archived_reports (factory: $factoryId)');
        _reconnectAttempts['archived_reports_channel'] = 0;
      } else if (status == RealtimeSubscribeStatus.closed) {
        debugPrint('📡 line_archived_reports: $status');
      } else {
        debugPrint(
            '❌ FAILED/STATUS → line_archived_reports: status=$status, error=$error');
        if (status == RealtimeSubscribeStatus.timedOut ||
            status == RealtimeSubscribeStatus.channelError) {
          _scheduleReconnect('archived_reports_channel', () async {
            await _tearDownProductionChannels();
            _setupProductionChannels(factoryId);
          });
        }
      }
    });

    // ─── die_cutting_archived_reports ──────────────────────────────────────────
    _crushingArchivedReportsChannel = _supabase
        .channel('rt_die_cutting_archived_reports_${factoryId}_v1')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'die_cutting_archived_reports',
          filter: filter,
          callback: (payload) {
            _onArchivedReportChange(payload, factoryId,
                boxName: 'crushingArchive', isCrushing: true);
          },
        )
        .subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        debugPrint(
            '✅ SUBSCRIBED → die_cutting_archived_reports (factory: $factoryId)');
        _reconnectAttempts['archived_reports_channel'] = 0;
      } else if (status == RealtimeSubscribeStatus.closed) {
        debugPrint('📡 die_cutting_archived_reports: $status');
      } else {
        debugPrint(
            '❌ FAILED/STATUS → die_cutting_archived_reports: status=$status, error=$error');
        if (status == RealtimeSubscribeStatus.timedOut ||
            status == RealtimeSubscribeStatus.channelError) {
          _scheduleReconnect('archived_reports_channel', () async {
            await _tearDownProductionChannels();
            _setupProductionChannels(factoryId);
          });
        }
      }
    });

    // ─── staple_archived_reports ──────────────────────────────────────────
    _stapleArchivedReportsChannel = _supabase
        .channel('rt_staple_archived_reports_${factoryId}_v1')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'staple_archived_reports',
          filter: filter,
          callback: (payload) {
            _onArchivedReportChange(payload, factoryId,
                boxName: 'stapleArchive', isCrushing: true);
          },
        )
        .subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        debugPrint(
            '✅ SUBSCRIBED → staple_archived_reports (factory: $factoryId)');
        _reconnectAttempts['archived_reports_channel'] = 0;
      } else if (status == RealtimeSubscribeStatus.closed) {
        debugPrint('📡 staple_archived_reports: $status');
      } else {
        debugPrint(
            '❌ FAILED/STATUS → staple_archived_reports: status=$status, error=$error');
        if (status == RealtimeSubscribeStatus.timedOut ||
            status == RealtimeSubscribeStatus.channelError) {
          _scheduleReconnect('archived_reports_channel', () async {
            await _tearDownProductionChannels();
            _setupProductionChannels(factoryId);
          });
        }
      }
    });
    // ─── die_cutting_production_reports ─────────────────────────────
    _dieCuttingProductionChannel = _supabase
        .channel('rt_die_cutting_reports_${factoryId}_v1')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'die_cutting_production_reports',
          filter: filter,
          callback: (payload) {
            debugPrint(
              '📥 [die_cutting_production_reports] event=${payload.eventType}',
            );
            _onDieCuttingReportChange(payload, factoryId);
          },
        )
        .subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        debugPrint(
            '✅ SUBSCRIBED → die_cutting_production_reports (factory: $factoryId)');
        _reconnectAttempts['die_cutting_reports_channel'] = 0;
      } else if (status == RealtimeSubscribeStatus.timedOut) {
        debugPrint(
            '⏱️ TIMEOUT → die_cutting_production_reports — جدولة إعادة الاتصال...');
        _scheduleReconnect('die_cutting_reports_channel', () async {
          await _tearDownProductionChannels();
          _setupProductionChannels(factoryId);
        });
      } else if (status == RealtimeSubscribeStatus.channelError) {
        debugPrint('❌ CHANNEL ERROR → die_cutting_production_reports: $error');
        _scheduleReconnect('die_cutting_reports_channel', () async {
          await _tearDownProductionChannels();
          _setupProductionChannels(factoryId);
        });
      } else {
        debugPrint('📡 die_cutting_production_reports: $status ${error ?? ""}');
      }
    });
    // ─── staple_production_reports ─────────────────────────────
    _stapleProductionChannel = _supabase
        .channel('rt_staple_reports_${factoryId}_v1')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: 'staple_production_reports',
          filter: filter,
          callback: (payload) {
            debugPrint(
              '📥 [staple_production_reports] event=${payload.eventType}',
            );
            _onStapleReportChange(payload, factoryId);
          },
        )
        .subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        debugPrint(
            '✅ SUBSCRIBED → staple_production_reports (factory: $factoryId)');
        _reconnectAttempts['staple_reports_channel'] = 0;
      } else if (status == RealtimeSubscribeStatus.timedOut) {
        debugPrint(
            '⏱️ TIMEOUT → staple_production_reports — جدولة إعادة الاتصال...');
        _scheduleReconnect('staple_reports_channel', () async {
          await _tearDownProductionChannels();
          _setupProductionChannels(factoryId);
        });
      } else if (status == RealtimeSubscribeStatus.channelError) {
        debugPrint('❌ CHANNEL ERROR → staple_production_reports: $error');
        _scheduleReconnect('staple_reports_channel', () async {
          await _tearDownProductionChannels();
          _setupProductionChannels(factoryId);
        });
      } else {
        debugPrint('📡 staple_production_reports: $status ${error ?? ""}');
      }
    });
  }

  /// إغلاق قنوات الإنتاج وتحريرها
  Future<void> _tearDownProductionChannels() async {
    try {
      if (_productionChannel != null) {
        await _supabase.removeChannel(_productionChannel!);
        _productionChannel = null;
      }
      if (_lineProductionChannel != null) {
        await _supabase.removeChannel(_lineProductionChannel!);
        _lineProductionChannel = null;
      }
      if (_liveSessionsChannel != null) {
        await _supabase.removeChannel(_liveSessionsChannel!);
        _liveSessionsChannel = null;
      }
      if (_flexoArchivedReportsChannel != null) {
        await _supabase.removeChannel(_flexoArchivedReportsChannel!);
        _flexoArchivedReportsChannel = null;
      }
      if (_lineArchivedReportsChannel != null) {
        await _supabase.removeChannel(_lineArchivedReportsChannel!);
        _lineArchivedReportsChannel = null;
      }
      if (_crushingArchivedReportsChannel != null) {
        await _supabase.removeChannel(_crushingArchivedReportsChannel!);
        _crushingArchivedReportsChannel = null;
      }
      if (_dieCuttingProductionChannel != null) {
        await _supabase.removeChannel(_dieCuttingProductionChannel!);
        _dieCuttingProductionChannel = null;
      }
      if (_stapleProductionChannel != null) {
        await _supabase.removeChannel(_stapleProductionChannel!);
        _stapleProductionChannel = null;
      }
      if (_stapleArchivedReportsChannel != null) {
        await _supabase.removeChannel(_stapleArchivedReportsChannel!);
        _stapleArchivedReportsChannel = null;
      }
    } catch (e) {
      debugPrint('❌ _tearDownProductionChannels error: $e');
    }
  }

  // ==============================================================
  // Real-time Callbacks
  // ==============================================================

  // ─── die_cutting_production_reports ───────────────────────────────
  void _onStapleReportChange(
    PostgresChangePayload payload,
    String myFactoryId,
  ) async {
    try {
      final isDelete = payload.eventType == PostgresChangeEvent.delete;
      Map<String, dynamic> record = isDelete
          ? (payload.oldRecord.isNotEmpty
              ? payload.oldRecord
              : payload.newRecord)
          : payload.newRecord;

      if (record.isEmpty) return;
      final recordFactoryId = record['factory_id']?.toString();
      if (!isDelete && recordFactoryId != myFactoryId) return;

      if (!Hive.isBoxOpen('staple_production_reports_box')) return;
      final box =
          Hive.box<StapleProductionReport>('staple_production_reports_box');
      final syncId = record['sync_id']?.toString() ?? record['id']?.toString();

      if (isDelete) {
        final payloadSyncId = record['sync_id']?.toString();
        final payloadId = record['id']?.toString();
        if (payloadSyncId == null && payloadId == null) return;

        bool deleted = false;
        if (payloadSyncId != null && box.containsKey(payloadSyncId)) {
          await box.delete(payloadSyncId);
          deleted = true;
        } else if (payloadId != null && box.containsKey(payloadId)) {
          await box.delete(payloadId);
          deleted = true;
        }

        if (!deleted) {
          final keysToRemove = box.keys.where((k) {
            final existing = box.get(k);
            return existing != null &&
                (existing.id == payloadSyncId || existing.id == payloadId);
          }).toList();
          for (var k in keysToRemove) {
            await box.delete(k);
          }
        }
      } else {
        if (syncId == null) return;
        final existing = box.get(syncId);
        if (existing != null) {
          if (!record.containsKey('status') || record['status'] == null) {
            record['status'] = existing.status;
          }
        }
        await box.put(syncId, StapleProductionReport.fromJson(record));
        debugPrint('✅ [staple_production_reports] تم حفظ محلياً: $syncId');

        // ─── تسجيل وصول تقرير استابل حديث لمنع إشعار إلغاء الأوردر الكاذب ──
        if (payload.eventType == PostgresChangeEvent.insert) {
          final machineName = record['machine_name']?.toString() ?? '';
          final clientName = record['client_name']?.toString() ??
              record['customer_name']?.toString() ??
              '';
          final productName = record['product_name']?.toString() ??
              record['item_name']?.toString() ??
              '';
          _recordRecentProductionReport(
            machineName: machineName,
            clientName: clientName,
            productName: productName,
          );

          // ─── إشعار Windows عند انتهاء أوردر استابل (INSERT فقط) ──
          if (!_isOwnAction(record)) {
            final quantityRaw =
                record['quantity'] ?? record['production_quantity'];
            final quantity = quantityRaw != null ? quantityRaw.toString() : '';
            const title = "📊 تقرير استابل جديد (انتهى أوردر)";
            final bodyParts = <String>[
              if (machineName.trim().isNotEmpty) "الماكينة: $machineName",
              if (clientName.trim().isNotEmpty) "العميل: $clientName",
              if (productName.trim().isNotEmpty) "الصنف: $productName",
              if (quantity.trim().isNotEmpty) "الكمية: $quantity",
            ];
            final body = bodyParts.isNotEmpty
                ? bodyParts.join(' | ')
                : "تم إضافة تقرير إنتاج استابل جديد";
            final payloadData = <String, dynamic>{
              'table_name': 'staple_production_reports',
              'event_type': 'INSERT',
              'department': record['department']?.toString() ?? 'staple',
              'client_name': clientName,
              'product_name': productName,
              'sync_id': syncId,
            };

            UIUtils.showTopOverlay(
              title: title,
              message: body,
              onTap: () =>
                  NotificationNavigationService.handleNavigation(payloadData),
            );
            UIUtils.showDesktopNotification(
              title: title,
              body: body,
              payloadData: payloadData,
            );
          }
        }
      }
    } catch (e) {
      debugPrint('❌ _onStapleReportChange error: $e');
    }
  }

  void _onDieCuttingReportChange(
    PostgresChangePayload payload,
    String myFactoryId,
  ) async {
    try {
      final isDelete = payload.eventType == PostgresChangeEvent.delete;
      Map<String, dynamic> record = isDelete
          ? (payload.oldRecord.isNotEmpty
              ? payload.oldRecord
              : payload.newRecord)
          : payload.newRecord;

      if (record.isEmpty) return;

      final recordFactoryId = record['factory_id']?.toString();
      if (!isDelete && recordFactoryId != myFactoryId) return;

      if (!Hive.isBoxOpen('die_cutting_production_reports')) {
        await Hive.openBox<DieCuttingProductionReport>(
            'die_cutting_production_reports');
      }
      final box = Hive.box<DieCuttingProductionReport>(
          'die_cutting_production_reports');

      final payloadSyncId = record['sync_id']?.toString();
      final payloadId = record['id']?.toString();

      if (isDelete) {
        if (payloadSyncId != null && box.containsKey(payloadSyncId)) {
          await box.delete(payloadSyncId);
        } else if (payloadId != null && box.containsKey(payloadId)) {
          await box.delete(payloadId);
        }
      } else {
        final stableKey = payloadSyncId ?? payloadId;
        if (stableKey == null) return;

        final reportObj = DieCuttingProductionReport.fromJson(record);
        await box.put(stableKey, reportObj);
        debugPrint(
            '✅ [die_cutting_production_reports] تم حفظ محلياً: $stableKey');

        if (payload.eventType == PostgresChangeEvent.insert) {
          final customerName = record['customer_name']?.toString() ?? '';
          final itemName = record['item_name']?.toString() ?? '';
          final machineName = record['machine_name']?.toString() ?? '';
          _recordRecentProductionReport(
            machineName: machineName,
            clientName: customerName,
            productName: itemName,
          );

          if (!_isOwnAction(record)) {
            final quantityRaw =
                record['production_quantity'] ?? record['quantity'];
            final quantity = quantityRaw != null ? quantityRaw.toString() : '';
            const title = "📊 تقرير تكسير جديد (انتهى أوردر)";
            final bodyParts = <String>[
              if (machineName.trim().isNotEmpty) "الماكينة: $machineName",
              if (customerName.trim().isNotEmpty) "العميل: $customerName",
              if (itemName.trim().isNotEmpty) "الصنف: $itemName",
              if (quantity.trim().isNotEmpty) "الكمية: $quantity",
            ];
            final body = bodyParts.isNotEmpty
                ? bodyParts.join(' | ')
                : "تم إضافة تقرير إنتاج تكسير جديد";
            final payloadData = <String, dynamic>{
              'table_name': 'die_cutting_production_reports',
              'event_type': 'INSERT',
              'department': record['department']?.toString() ?? 'crushing',
              'client_name': customerName,
              'product_name': itemName,
              'sync_id': stableKey,
            };

            UIUtils.showTopOverlay(
              title: title,
              message: body,
              onTap: () =>
                  NotificationNavigationService.handleNavigation(payloadData),
            );

            UIUtils.showDesktopNotification(
              title: title,
              body: body,
              payloadData: payloadData,
            );
          }
        }
      }
    } catch (e) {
      debugPrint('❌ _onDieCuttingReportChange: $e');
    }
  }

  // ─── flexo_production_reports & line_production_reports → flexo_production_reports_box ───
  void _onProductionReportChange(
    PostgresChangePayload payload,
    String myFactoryId,
    String tableName,
  ) async {
    try {
      final isDelete = payload.eventType == PostgresChangeEvent.delete;

      // ⚠️ عند DELETE: oldRecord يكون فارغاً إذا لم يكن REPLICA IDENTITY FULL مفعّلاً.
      // نستخدم newRecord كـ fallback لاستخراج المعرّف (id/sync_id).
      Map<String, dynamic> record;
      if (isDelete) {
        record = payload.oldRecord.isNotEmpty
            ? payload.oldRecord
            : payload.newRecord;
      } else {
        record = payload.newRecord;
      }

      if (record.isEmpty) {
        debugPrint('⚠️ [$tableName] DELETE payload فارغ تماماً! '
            'تأكد من: ALTER TABLE $tableName REPLICA IDENTITY FULL;');
        return;
      }

      final recordFactoryId = record['factory_id']?.toString();
      if (!isDelete && recordFactoryId != myFactoryId) {
        debugPrint('⏭️ [$tableName] تجاهل: factory مختلف');
        return;
      }

      if (!Hive.isBoxOpen('flexo_production_reports_box')) {
        debugPrint('⚠️ [$tableName] Box flexo_production_reports_box مغلق!');
        return;
      }
      final box =
          Hive.box<FlexoProductionReport>('flexo_production_reports_box');
      final stableKey =
          record['sync_id']?.toString() ?? record['id']?.toString();

      if (isDelete) {
        // ✅ نستخرج كلا المعرّفين من oldRecord للمقارنة الشاملة
        final payloadSyncId = record['sync_id']?.toString();
        final payloadId = record['id']?.toString();
        if (payloadSyncId == null && payloadId == null) return;

        bool deleted = false;

        // 1️⃣ بحث مباشر بالمفتاح (الأسرع)
        for (final candidateKey in [payloadSyncId, payloadId]) {
          if (candidateKey != null && box.containsKey(candidateKey)) {
            await box.delete(candidateKey);
            deleted = true;
            debugPrint('🗑️ [$tableName] حُذف مباشرةً بالمفتاح=$candidateKey');
            break;
          }
        }

        // 2️⃣ بحث خطي شامل — يقارن (id, sync_id) من payload مع (id, sync_id) من كل سجل
        if (!deleted) {
          for (int i = 0; i < box.length; i++) {
            final v = box.getAt(i);
            if (v == null) continue;
            final vSyncId = v.syncId;
            final vId = v.id;
            // مطابقة أي من المعرّفات الأربع
            final match = (payloadSyncId != null &&
                    (vSyncId == payloadSyncId || vId == payloadSyncId)) ||
                (payloadId != null &&
                    (vSyncId == payloadId || vId == payloadId));
            if (match) {
              final foundKey = box.keyAt(i);
              await box.delete(foundKey);
              deleted = true;
              debugPrint('🗑️ [$tableName] حُذف (خطي) key=$foundKey '
                  '(payload: sync_id=$payloadSyncId | id=$payloadId)');
              break;
            }
          }
        }

        if (!deleted) {
          debugPrint('⚠️ [$tableName] Ghost Record — لم يُعثر على سجل '
              '(payload: sync_id=$payloadSyncId | id=$payloadId)');
        }
      } else {
        if (stableKey == null) {
          debugPrint('⚠️ [$tableName] لا يوجد sync_id أو id!');
          return;
        }
        final clientName = record['client_name'] ?? record['clientName'] ?? '';
        debugPrint(
            '🌟 وصلت بيانات جديدة [$tableName]: $clientName (key: $stableKey)');

        dynamic existingKey = stableKey;
        FlexoProductionReport? existingRecord;
        for (var i = 0; i < box.length; i++) {
          final item = box.getAt(i);
          if (item != null && item.syncId == stableKey) {
            existingKey = box.keyAt(i);
            existingRecord = item;
            break;
          }
        }

        Map<String, dynamic> updatedData = Map<String, dynamic>.from(record);
        updatedData['sync_id'] = stableKey;
        if (existingRecord != null &&
            existingRecord.department != null &&
            existingRecord.department!.isNotEmpty) {
          updatedData['department'] = existingRecord.department;
        }
        final reportObj = FlexoProductionReport.fromJson(updatedData);
        await box.put(existingKey, reportObj);
        debugPrint('✅ [$tableName] تم حفظ محلياً: $stableKey');

        if (payload.eventType == PostgresChangeEvent.insert) {
          final productName = record['product']?.toString() ??
              record['product_name']?.toString() ??
              '';
          final machineName = record['machine_name']?.toString() ??
              record['machineName']?.toString() ??
              '';
          _recordRecentProductionReport(
            machineName: machineName,
            clientName: clientName.toString(),
            productName: productName,
          );

          if (!_isOwnAction(record)) {
            final quantityRaw =
                record['quantity'] ?? record['production_quantity'];
            final quantity = quantityRaw != null ? quantityRaw.toString() : '';
            const title = "📊 تقرير إنتاج جديد (انتهى أوردر)";
            final bodyParts = <String>[
              if (machineName.trim().isNotEmpty) "الماكينة: $machineName",
              if (clientName.toString().trim().isNotEmpty)
                "العميل: $clientName",
              if (productName.trim().isNotEmpty) "الصنف: $productName",
              if (quantity.trim().isNotEmpty) "الكمية: $quantity",
            ];
            final body = bodyParts.isNotEmpty
                ? bodyParts.join(' | ')
                : "تم إضافة تقرير إنتاج جديد";
            final dept =
                record['department']?.toString().trim().isNotEmpty == true
                    ? record['department'].toString().trim()
                    : (tableName == 'line_production_reports'
                        ? 'production_line'
                        : 'flexo');
            final payloadData = <String, dynamic>{
              'table_name': tableName,
              'event_type': 'INSERT',
              'department': dept,
              'client_name': clientName.toString(),
              'product_name': productName,
              'sync_id': stableKey,
            };

            UIUtils.showTopOverlay(
              title: title,
              message: body,
              onTap: () =>
                  NotificationNavigationService.handleNavigation(payloadData),
            );

            UIUtils.showDesktopNotification(
              title: title,
              body: body,
              payloadData: payloadData,
            );
          }
        }
      }
    } catch (e) {
      debugPrint('❌ _onFlexoProductionReportChange: $e');
    }
  }

  // ─── archived_reports → crushingArchive / lineArchive / flexoArchive ──
  void _onArchivedReportChange(
    PostgresChangePayload payload,
    String myFactoryId, {
    required String boxName,
    bool isCrushing = false,
  }) async {
    try {
      final isDelete = payload.eventType == PostgresChangeEvent.delete;

      Map<String, dynamic> record;
      if (isDelete) {
        record = payload.oldRecord.isNotEmpty
            ? payload.oldRecord
            : payload.newRecord;
      } else {
        record = payload.newRecord;
      }

      if (record.isEmpty) return;
      if (!isDelete && record['factory_id']?.toString() != myFactoryId) return;

      // ✅ جدول die_cutting_archived_reports لا يحتوي على عمود department
      // نضيفه يدوياً حتى يعمل _reportToHive بشكل صحيح
      if (isCrushing && record['department'] == null) {
        record = Map<String, dynamic>.from(record);
        record['department'] = 'crushing';
      }

      final hiveRecord = isDelete ? record : _reportToHive(record);
      final Box targetBox = Hive.isBoxOpen(boxName)
          ? Hive.box(boxName)
          : await Hive.openBox(boxName);
      final syncId = record['sync_id']?.toString() ?? record['id']?.toString();
      if (syncId == null || syncId.isEmpty) return;

      if (isDelete) {
        final payloadSyncId = record['sync_id']?.toString();
        final payloadId = record['id']?.toString();
        bool deleted = false;

        for (final candidateKey in [payloadSyncId, payloadId]) {
          if (candidateKey != null && targetBox.containsKey(candidateKey)) {
            await targetBox.delete(candidateKey);
            deleted = true;
            break;
          }
        }

        if (!deleted) {
          for (int i = 0; i < targetBox.length; i++) {
            final v = targetBox.getAt(i);
            if (v is! Map) continue;
            final vData = (v['data'] is Map) ? v['data'] as Map : v;
            final vSyncId = vData['sync_id']?.toString();
            final vId = vData['id']?.toString();
            final boxKey = targetBox.keyAt(i)?.toString();

            final match = (payloadSyncId != null &&
                    (vSyncId == payloadSyncId ||
                        vId == payloadSyncId ||
                        boxKey == payloadSyncId)) ||
                (payloadId != null &&
                    (vSyncId == payloadId ||
                        vId == payloadId ||
                        boxKey == payloadId));

            if (match) {
              await targetBox.delete(targetBox.keyAt(i));
              break;
            }
          }
        }
      } else {
        hiveRecord['sync_id'] = syncId;
        final archiveEntry = {
          'type': 'REPORT',
          'data': hiveRecord,
          'archiveDate': isCrushing
              ? (record['report_date']?.toString() ??
                  DateTime.now().toIso8601String())
              : (record['date']?.toString() ??
                  DateTime.now().toIso8601String()),
        };
        await targetBox.put(syncId, archiveEntry);
      }
    } catch (e) {
      debugPrint('❌ _onArchivedReportChange: $e');
    }
  }

  // ─── live_sessions → flexo_live_sessions ────────────────────────
  void _onLiveSessionChange(
    PostgresChangePayload payload,
    String myFactoryId,
  ) async {
    try {
      final isDelete = payload.eventType == PostgresChangeEvent.delete;

      // ⚠️ عند DELETE: Supabase يرسل oldRecord فقط إذا كان REPLICA IDENTITY FULL مفعّلاً.
      // إذا كان oldRecord فارغاً، نحاول استخدام newRecord كـ fallback.
      Map<String, dynamic> record;
      if (isDelete) {
        record = payload.oldRecord.isNotEmpty
            ? payload.oldRecord
            : payload.newRecord;
      } else {
        record = payload.newRecord;
      }

      if (record.isEmpty) {
        debugPrint(
          '⚠️ [live_sessions] DELETE payload فارغ تماماً! '
          'تأكد من تفعيل: ALTER TABLE live_sessions REPLICA IDENTITY FULL;',
        );
        return;
      }

      final recordFactoryId = record['factory_id']?.toString();
      if (!isDelete && recordFactoryId != myFactoryId) return;

      if (!Hive.isBoxOpen('flexo_live_sessions')) {
        await Hive.openBox<LiveSession>('flexo_live_sessions');
      }
      final box = Hive.box<LiveSession>('flexo_live_sessions');

      // محاولة استخراج المفتاح الثابت من أكثر من حقل ممكن
      final stableKey =
          record['sync_id']?.toString() ?? record['id']?.toString();

      if (stableKey == null) {
        debugPrint(
            '⚠️ [live_sessions] DELETE: لا يوجد sync_id أو id في payload!');
        return;
      }

      if (isDelete) {
        // ── بحث شامل في الصندوق للعثور على المفتاح وحفظ نسخة احتياطية قبل الحذف ──
        dynamic keyToDelete;
        LiveSession? localSessionBackup;

        // أولاً: بحث مباشر بالـ stableKey
        if (box.containsKey(stableKey)) {
          keyToDelete = stableKey;
          localSessionBackup = box.get(stableKey);
        } else {
          // ثانياً: بحث بالمرور على الكل ومقارنة session.id
          for (var i = 0; i < box.length; i++) {
            final session = box.getAt(i);
            if (session != null && session.id == stableKey) {
              keyToDelete = box.keyAt(i);
              localSessionBackup = session;
              break;
            }
          }
        }

        // fallback إضافي من صندوق live_sessions إن وجد
        if (localSessionBackup == null && Hive.isBoxOpen('live_sessions')) {
          final legacyBox = Hive.box<LiveSession>('live_sessions');
          localSessionBackup = legacyBox.get(stableKey);
          if (localSessionBackup == null) {
            for (var i = 0; i < legacyBox.length; i++) {
              final s = legacyBox.getAt(i);
              if (s != null && s.id == stableKey) {
                localSessionBackup = s;
                break;
              }
            }
          }
        }

        String pickField(List<String?> candidates, [String fallback = '']) {
          for (final c in candidates) {
            if (c != null &&
                c.trim().isNotEmpty &&
                c.trim().toLowerCase() != 'null') {
              return c.trim();
            }
          }
          return fallback;
        }

        final machineName = pickField([
          payload.oldRecord['machine_name']?.toString(),
          localSessionBackup?.machineName,
          record['machine_name']?.toString(),
        ]);
        final clientName = pickField([
          payload.oldRecord['client_name']?.toString(),
          localSessionBackup?.clientName,
          record['client_name']?.toString(),
        ]);
        final productName = pickField([
          payload.oldRecord['product_name']?.toString(),
          localSessionBackup?.productName,
          record['product_name']?.toString(),
        ]);
        final department = pickField([
          payload.oldRecord['department']?.toString(),
          localSessionBackup?.department,
          record['department']?.toString(),
        ], machineName == 'خط الإنتاج' ? 'production_line' : 'flexo');

        if (keyToDelete != null) {
          await box.delete(keyToDelete);
          if (Hive.isBoxOpen('live_sessions')) {
            await Hive.box<LiveSession>('live_sessions').delete(stableKey);
          }
          debugPrint('🗑️ [live_sessions] حُذف محلياً: $stableKey');
        } else {
          debugPrint(
              '⚠️ [live_sessions] لم يُعثر على الجلسة محلياً: $stableKey (ربما حُذف مسبقاً)');
        }

        // ─── حماية من إشعار "إلغاء أوردر" الكاذب عند إنهاء الأوردر ──────────
        // عند إنهاء الأوردر يتم إدراج تقرير إنتاج وحذف الجلسة في نفس اللحظة؛
        // نتحقق أولاً من وصول تقرير خلال آخر 10 ثوانٍ، وإن لم يصل ننتظر ثانيتين
        // تحسباً لوصول حدث DELETE قبل حدث INSERT لقناة التقارير.
        if (_hasRecentProductionReport(
          machineName: machineName,
          clientName: clientName,
          productName: productName,
          window: const Duration(seconds: 10),
        )) {
          debugPrint(
              '⏭️ [live_sessions] تجاهل إشعار إلغاء الأوردر — وصل تقرير إنتاج لنفس الجلسة مؤخراً ($machineName | $clientName)');
          return;
        }

        await Future.delayed(const Duration(seconds: 2));
        if (_isDisposed) return;

        if (_hasRecentProductionReport(
          machineName: machineName,
          clientName: clientName,
          productName: productName,
          window: const Duration(seconds: 12),
        )) {
          debugPrint(
              '⏭️ [live_sessions] تجاهل إشعار إلغاء الأوردر بعد الانتظار — وصل تقرير إنتاج لنفس الجلسة ($machineName | $clientName)');
          return;
        }

        // ─── إشعار Windows Toast عند إلغاء تشغيل الأوردر ──────────
        const title = '❌ إلغاء تشغيل أوردر';
        final bodyParts = <String>[
          if (machineName.isNotEmpty) 'الماكينة: $machineName',
          if (clientName.isNotEmpty) 'العميل: $clientName',
          if (productName.isNotEmpty) 'الصنف: $productName',
        ];
        final body = bodyParts.isNotEmpty
            ? bodyParts.join(' | ')
            : 'تم إلغاء تشغيل جلسة الإنتاج الحالية';

        final payloadData = <String, dynamic>{
          'table_name': 'live_sessions',
          'event_type': 'DELETE',
          'department': department,
          if (clientName.isNotEmpty) 'client_name': clientName,
          if (productName.isNotEmpty) 'product_name': productName,
          'sync_id': stableKey,
        };

        if (keyToDelete != null) {
          UIUtils.showTopOverlay(
            title: title,
            message: body,
            backgroundColor: Colors.red.shade700,
            icon: Icons.cancel_outlined,
            onTap: () =>
                NotificationNavigationService.handleNavigation(payloadData),
          );
        }
        UIUtils.showDesktopNotification(
          title: title,
          body: body,
          payloadData: payloadData,
        );
      } else {
        var session = LiveSession.fromJson(record);
        dynamic existingKey = stableKey;
        LiveSession? existingSession;
        for (var i = 0; i < box.length; i++) {
          final item = box.getAt(i);
          if (item != null && item.id == stableKey) {
            existingKey = box.keyAt(i);
            existingSession = item;
            break;
          }
        }
        if (existingSession != null) {
          final keepLayers =
              (session.paperLayers == null || session.paperLayers!.isEmpty) &&
                  (existingSession.paperLayers != null &&
                      existingSession.paperLayers!.isNotEmpty);
          final keepProductCode = session.productCode.trim().isEmpty &&
              existingSession.productCode.trim().isNotEmpty;
          if (keepLayers || keepProductCode) {
            session = session.copyWith(
              dimensions: session.dimensions ?? existingSession.dimensions,
              isSheet: session.isSheet ?? existingSession.isSheet,
              imagePaths: session.imagePaths ?? existingSession.imagePaths,
              factoryId: session.factoryId ?? existingSession.factoryId,
              createdByDeviceId: session.createdByDeviceId ??
                  existingSession.createdByDeviceId,
              technicianId:
                  session.technicianId ?? existingSession.technicianId,
              department: session.department ?? existingSession.department,
              shift: session.shift ?? existingSession.shift,
              paperLayers: keepLayers ? existingSession.paperLayers : null,
              productCode: keepProductCode ? existingSession.productCode : null,
            );
          }
        }
        await box.put(existingKey, session);
        debugPrint('✅ [live_sessions] تم حفظ/تحديث: $stableKey');

        // ─── إشعار Windows عند بدء تشغيل أوردر جديد (INSERT فقط) ──
        if (payload.eventType == PostgresChangeEvent.insert &&
            !_isOwnAction(record)) {
          final machineName = record['machine_name']?.toString() ?? '';
          final clientName = record['client_name']?.toString() ?? '';
          final productName = record['product_name']?.toString() ?? '';
          const title = "🚀 بدء تشغيل أوردر جديد";
          final bodyParts = <String>[
            if (machineName.trim().isNotEmpty) "الماكينة: $machineName",
            if (clientName.trim().isNotEmpty) "العميل: $clientName",
            if (productName.trim().isNotEmpty) "الصنف: $productName",
          ];
          final body = bodyParts.isNotEmpty
              ? bodyParts.join(' | ')
              : "تم بدء تشغيل جلسة إنتاج جديدة";
          final dept = session.department ??
              (machineName.trim() == 'خط الإنتاج'
                  ? 'production_line'
                  : 'flexo');
          final payloadData = <String, dynamic>{
            'table_name': 'live_sessions',
            'event_type': 'INSERT',
            'department': dept,
            'client_name': clientName,
            'product_name': productName,
            'sync_id': stableKey,
          };

          UIUtils.showTopOverlay(
            title: title,
            message: body,
            onTap: () =>
                NotificationNavigationService.handleNavigation(payloadData),
          );
          UIUtils.showDesktopNotification(
            title: title,
            body: body,
            payloadData: payloadData,
          );
        }
      }
    } catch (e) {
      debugPrint('❌ _onLiveSessionChange: $e');
    }
  }

  // ==============================================================
  // Helpers — خاصة بتقارير الإنتاج
  // ==============================================================

  Map<String, dynamic> _reportToHive(Map<String, dynamic> r) {
    String? dept = r['department']?.toString();
    if (dept == null || dept.trim().isEmpty || dept == 'null') {
      final machineName =
          (r['machineName'] ?? r['machine_name'])?.toString() ?? '';
      if (machineName == 'خط الإنتاج') {
        dept = 'production_line';
      }
      dept ??= 'flexo';
    }

    final dims = r['dimensions'] is Map
        ? Map<String, dynamic>.from(r['dimensions'])
        : <String, dynamic>{};

    final rawW = r['weight'] ?? r['weight_tons'] ?? dims['weight'] ?? 0;
    final double weightVal = rawW is num
        ? rawW.toDouble()
        : (double.tryParse(rawW.toString()) ?? 0.0);

    final rawLayers = r['paperLayers'] ??
        r['paper_layers'] ??
        dims['paperLayers'] ??
        dims['paper_layers'] ??
        [];
    final List<dynamic> layersList = rawLayers is List ? rawLayers : [];

    // ─── دعم أسماء أعمدة جدول die_cutting_archived_reports ───────────────────
    // الجدول يستخدم: customer_name, item_name, item_code, production_quantity,
    // waste_quantity, work_order, report_date بدلاً من الأسماء المعتادة
    final clientName = r['clientName'] ??
        r['client_name'] ??
        r['customer_name'] ??
        r['customerName'];
    final product =
        r['product'] ?? r['product_name'] ?? r['item_name'] ?? r['itemName'];
    final productCode = r['productCode'] ??
        r['product_code'] ??
        r['item_code'] ??
        r['itemCode'];
    final orderNumber = r['orderNumber'] ??
        r['order_number'] ??
        r['work_order'] ??
        r['workOrder'];
    final formNumber = r['formNumber'] ?? r['form_number'];
    final startTime = r['startTime'] ??
        r['start_time'] ??
        r['run_time_start'] ??
        r['runTimeStart'];
    final endTime =
        r['endTime'] ?? r['end_time'] ?? r['run_time_end'] ?? r['runTimeEnd'];
    // التاريخ: يدعم كلاً من 'date' و 'report_date'
    final date = r['date'] ?? r['report_date'] ?? r['reportDate'];
    // الكمية: يدعم production_quantity أيضاً
    final quantity =
        r['quantity'] ?? r['production_quantity'] ?? r['productionQuantity'];
    // الهالك: يدعم waste_quantity أيضاً
    final lineWaste = r['lineWaste'] ??
        r['line_waste'] ??
        r['waste_quantity'] ??
        r['wasteQuantity'];

    return {
      'sync_id': r['sync_id'],
      'id': r['id'] ?? r['sync_id'],
      'department': dept,
      'date': date,
      'clientName': clientName,
      'customer_name': clientName,
      'product': product,
      'item_name': product,
      'productCode': productCode,
      'item_code': productCode,
      'orderNumber': orderNumber,
      'work_order': orderNumber,
      'formNumber': formNumber,
      'form_number': formNumber,
      'startTime': startTime,
      'run_time_start': r['run_time_start'] ??
          r['runTimeStart'] ??
          r['startTime'] ??
          r['start_time'],
      'endTime': endTime,
      'run_time_end':
          r['run_time_end'] ?? r['runTimeEnd'] ?? r['endTime'] ?? r['end_time'],
      'downtimeStart': r['downtimeStart'] ?? r['downtime_start'],
      'downtimeEnd': r['downtimeEnd'] ?? r['downtime_end'],
      'totalDowntime': r['totalDowntime'] ?? r['total_downtime'],
      'machineName': r['machineName'] ?? r['machine_name'],
      'technicianName': r['technicianName'] ?? r['technician_name'],
      'technician_id': r['technician_id'] ?? r['technicianId'],
      'quantity': quantity,
      'production_quantity': quantity,
      'weight': weightVal,
      'paperLayers': layersList,
      'lineWaste': lineWaste,
      'waste_quantity': lineWaste,
      'line_waste': lineWaste,
      'printWaste': r['printWaste'] ?? r['print_waste'],
      'notes': r['notes'],
      'isSheet': r['isSheet'] ?? r['is_sheet'] ?? false,
      'factory_id': r['factory_id'],
      if (!(dept == 'crushing' || dept == 'die_cutting'))
        'colors': r['colors'] ?? [],
      'dimensions': dims,
    };
  }

  // ==============================================================
  // Direct Push (Direct Batch Upsert) لتقارير الإنتاج والأرشيف
  // ==============================================================

  /// الرفع المباشر المتزامن لكافة التقارير والأرشيف إلى جداول flexo_production_reports و archived_reports
  Future<void> directPushAllReports() async {
    try {
      final factoryId = await SupabaseManager.getFactoryId();
      if (factoryId == null) {
        throw Exception('المصنع غير محدد (يجب تسجيل الدخول)');
      }

      final prodBox = Hive.isBoxOpen('flexo_production_reports_box')
          ? Hive.box<FlexoProductionReport>('flexo_production_reports_box')
          : await Hive.openBox<FlexoProductionReport>(
              'flexo_production_reports_box');

      final flexoArchiveBox = Hive.isBoxOpen('flexoArchive')
          ? Hive.box('flexoArchive')
          : await Hive.openBox('flexoArchive');
      final lineArchiveBox = Hive.isBoxOpen('lineArchive')
          ? Hive.box('lineArchive')
          : await Hive.openBox('lineArchive');
      final crushingArchiveBox = Hive.isBoxOpen('crushingArchive')
          ? Hive.box('crushingArchive')
          : await Hive.openBox('crushingArchive');

      if (prodBox.isEmpty &&
          flexoArchiveBox.isEmpty &&
          lineArchiveBox.isEmpty &&
          crushingArchiveBox.isEmpty) {
        debugPrint(
            '⚠️ [directPushAllReports] الصناديق المحلية للتقارير والأرشيف فارغة.');
        return;
      }

      // ─── 1. تجميع وتنظيف تقارير الإنتاج (flexo_production_reports) ───
      final rawProdRecords = <Map<String, dynamic>>[];
      for (final key in prodBox.keys) {
        final item = prodBox.get(key);
        if (item == null) continue;
        final payload = _normalizeReportPayload(item.toJson(), factoryId);
        if (payload != null) {
          rawProdRecords.add(payload);
        }
      }

      final Map<String, Map<String, dynamic>> uniqueProdRecords = {};
      for (var record in rawProdRecords) {
        final syncId = record['sync_id']?.toString();
        if (syncId != null && syncId.trim().isNotEmpty) {
          uniqueProdRecords[syncId] = record;
        }
      }
      final List<Map<String, dynamic>> productionReportsList =
          uniqueProdRecords.values.toList();

      // ─── 2. تجميع وتنظيف تقارير الأرشيف من كلا الـ boxes (archived_reports) ───
      final rawArchivedRecords = <Map<String, dynamic>>[];
      for (final archiveBox in [
        flexoArchiveBox,
        lineArchiveBox,
        crushingArchiveBox
      ]) {
        for (final key in archiveBox.keys) {
          final item = archiveBox.get(key);
          if (item is! Map) continue;
          final itemMap = Map<String, dynamic>.from(item);
          final reportData = itemMap['data'] is Map
              ? Map<String, dynamic>.from(itemMap['data'])
              : itemMap;
          final payload = _normalizeReportPayload(reportData, factoryId);
          if (payload != null) {
            rawArchivedRecords.add(payload);
          }
        }
      }

      final Map<String, Map<String, dynamic>> uniqueArchivedRecords = {};
      for (var record in rawArchivedRecords) {
        final syncId = record['sync_id']?.toString();
        if (syncId != null && syncId.trim().isNotEmpty) {
          uniqueArchivedRecords[syncId] = record;
        }
      }
      final List<Map<String, dynamic>> archivedReportsList =
          uniqueArchivedRecords.values.toList();

      // ─── 3. الرفع المباشر لجداول Supabase ───
      final flexoReports = productionReportsList
          .where((r) => r['department'] != 'production_line')
          .toList();
      final lineReports = productionReportsList
          .where((r) => r['department'] == 'production_line')
          .toList();

      if (flexoReports.isNotEmpty) {
        debugPrint(
            '📤 [directPushAllReports] جاري رفع ${flexoReports.length} تقرير إنتاج إلى flexo_production_reports...');
        await _safeUpsertReports('flexo_production_reports', flexoReports);
        debugPrint(
            '✅ [directPushAllReports] تم رفع ${flexoReports.length} تقرير إنتاج بنجاح!');
      }

      if (lineReports.isNotEmpty) {
        debugPrint(
            '📤 [directPushAllReports] جاري رفع ${lineReports.length} تقرير إنتاج خط إلى line_production_reports...');
        await _safeUpsertReports('line_production_reports', lineReports);
        debugPrint(
            '✅ [directPushAllReports] تم رفع ${lineReports.length} تقرير إنتاج خط بنجاح!');
      }

      final flexoArchivedReports = archivedReportsList
          .where((r) =>
              r['department'] != 'production_line' &&
              r['department'] != 'crushing' &&
              r['department'] != 'die_cutting')
          .toList();
      final lineArchivedReports = archivedReportsList
          .where((r) => r['department'] == 'production_line')
          .toList();
      final crushingArchivedReports = archivedReportsList
          .where((r) =>
              r['department'] == 'crushing' || r['department'] == 'die_cutting')
          .toList();

      if (flexoArchivedReports.isNotEmpty) {
        debugPrint(
            '📤 [directPushAllReports] جاري رفع ${flexoArchivedReports.length} تقرير أرشيف إلى flexo_archived_reports...');
        await _safeUpsertReports(
            'flexo_archived_reports', flexoArchivedReports);
      }
      if (lineArchivedReports.isNotEmpty) {
        debugPrint(
            '📤 [directPushAllReports] جاري رفع ${lineArchivedReports.length} تقرير أرشيف إلى line_archived_reports...');
        await _safeUpsertReports('line_archived_reports', lineArchivedReports);
      }
      if (crushingArchivedReports.isNotEmpty) {
        debugPrint(
            '📤 [directPushAllReports] جاري رفع ${crushingArchivedReports.length} تقرير أرشيف إلى die_cutting_archived_reports...');
        final cleanCrushingReports = crushingArchivedReports.map((r) {
          final reportObj = DieCuttingProductionReport.fromJson(r);
          return reportObj.toSupabaseMap();
        }).toList();
        await _safeUpsertReports(
            'die_cutting_archived_reports', cleanCrushingReports);
      }

      // ─── 4. تنظيف طابور المزامنة من السجلات التي رُفعت بالفعل ───
      final queueBox = Hive.isBoxOpen('sync_queue')
          ? Hive.box('sync_queue')
          : await Hive.openBox('sync_queue');
      final keysToDelete = <dynamic>[];
      for (var i = 0; i < queueBox.length; i++) {
        final item = queueBox.getAt(i);
        if (item is Map &&
            (item['table']?.toString() == 'flexo_production_reports' ||
                item['table']?.toString() == 'line_production_reports' ||
                item['table']?.toString() == 'flexo_archived_reports' ||
                item['table']?.toString() == 'line_archived_reports' ||
                item['table']?.toString() == 'die_cutting_archived_reports')) {
          keysToDelete.add(queueBox.keyAt(i));
        }
      }
      for (final k in keysToDelete) {
        await queueBox.delete(k);
      }
      debugPrint(
          '🧹 [directPushAllReports] تم مسح ${keysToDelete.length} سجل من sync_queue.');
    } catch (e) {
      debugPrint('❌ directPushAllReports error: $e');
      rethrow;
    }
  }

  /// مساعد لتوحيد هيكل التقارير وتنظيفها (Sanitization)
  Map<String, dynamic>? _normalizeReportPayload(
      Map<String, dynamic> r, String factoryId) {
    final String syncId = (r['sync_id']?.toString().trim().isNotEmpty == true)
        ? r['sync_id'].toString().trim()
        : ((r['id']?.toString().trim().isNotEmpty == true)
            ? r['id'].toString().trim()
            : '');
    if (syncId.isEmpty) return null;

    final dims = (r['dimensions'] is Map)
        ? Map<String, dynamic>.from(r['dimensions'])
        : <String, dynamic>{};

    final rawW = r['weight'] ?? r['weight_tons'] ?? dims['weight'] ?? 0;
    final double weightVal = rawW is num
        ? rawW.toDouble()
        : (double.tryParse(rawW.toString()) ?? 0.0);

    final rawLayers = r['paperLayers'] ??
        r['paper_layers'] ??
        dims['paperLayers'] ??
        dims['paper_layers'] ??
        [];
    final List<dynamic> layersList = rawLayers is List ? rawLayers : [];

    dims['weight'] = weightVal;
    dims['paperLayers'] = layersList;

    final resolvedDept = r['department']?.toString() ??
        ((r['machine_name']?.toString() == 'خط الإنتاج' ||
                r['machineName']?.toString() == 'خط الإنتاج')
            ? 'production_line'
            : 'flexo');
    final bool isCrushing = (resolvedDept == 'crushing' ||
        resolvedDept == 'die_cutting' ||
        r['machine_name']?.toString().contains('تكسير') == true ||
        r['machineName']?.toString().contains('تكسير') == true);

    final payload = <String, dynamic>{
      'sync_id': syncId,
      'factory_id': r['factory_id']?.toString().trim().isNotEmpty == true
          ? r['factory_id'].toString().trim()
          : factoryId,
      'date': r['date']?.toString() ?? DateTime.now().toIso8601String(),
      'client_name':
          r['client_name']?.toString() ?? r['clientName']?.toString() ?? '',
      'product_name':
          r['product']?.toString() ?? r['product_name']?.toString() ?? '',
      'product_code':
          r['product_code']?.toString() ?? r['productCode']?.toString() ?? '',
      'dimensions': dims,
      if (!isCrushing)
        'colors': (r['colors'] is List) ? List<dynamic>.from(r['colors']) : [],
      'quantity': int.tryParse(r['quantity']?.toString() ?? '') ?? 0,
      'notes': r['notes']?.toString(),
      'order_number':
          r['order_number']?.toString() ?? r['orderNumber']?.toString(),
      'start_time': r['start_time']?.toString() ?? r['startTime']?.toString(),
      'end_time': r['end_time']?.toString() ?? r['endTime']?.toString(),
      'line_waste':
          int.tryParse((r['line_waste'] ?? r['lineWaste'])?.toString() ?? ''),
      'print_waste':
          int.tryParse((r['print_waste'] ?? r['printWaste'])?.toString() ?? ''),
      'downtime_start':
          r['downtime_start']?.toString() ?? r['downtimeStart']?.toString(),
      'downtime_end':
          r['downtime_end']?.toString() ?? r['downtimeEnd']?.toString(),
      'total_downtime':
          r['total_downtime']?.toString() ?? r['totalDowntime']?.toString(),
      'machine_name':
          r['machine_name']?.toString() ?? r['machineName']?.toString(),
      'technician_name':
          r['technician_name']?.toString() ?? r['technicianName']?.toString(),
      'technician_id':
          r['technician_id']?.toString() ?? r['technicianId']?.toString(),
      'department': resolvedDept,
      'paper_layers': layersList,
      'weight': weightVal,
      'is_sheet': r['is_sheet'] == true ||
          r['isSheet'] == true ||
          r['is_sheet'] == 'true',
    };

    // الحذف القاطع لمفتاح 'id' من جميع الخرائط (Unconditional Remove)
    payload.remove('id');

    // إزالة أو تنظيف أي قيم null
    payload.removeWhere((key, value) =>
        value == null ||
        (value is String && value.trim().toLowerCase() == 'null'));

    return payload;
  }

  /// رفع آمن مع التعامل مع احتمال اختلاف أعمدة الجدول بالسحابة
  Future<void> _safeUpsertReports(
      String table, List<Map<String, dynamic>> records) async {
    if (records.isEmpty) return;

    if (table.endsWith('_archived_reports') || table == 'archived_reports') {
      for (final r in records) {
        r.remove('status');
      }
    }

    // إزالة الحقول غير الموجودة في جداول التكسير وتأكيد استخدام report_date بدلاً من date
    if (table == 'die_cutting_archived_reports' ||
        table == 'die_cutting_production_reports') {
      for (var r in records) {
        if (r.containsKey('date') && !r.containsKey('report_date')) {
          r['report_date'] = r.remove('date');
        } else {
          r.remove('date');
        }
        r.remove('colors');
        r.remove('department');
        r.remove('shift_name');
        r.remove('shift');
        r.remove('status');
      }
    }

    // Ensure all records have an id if we need to fallback
    for (var r in records) {
      if (r['id'] == null && r['sync_id'] != null) {
        r['id'] = r['sync_id'];
      }
    }

    try {
      final res = await _supabase
          .from(table)
          .upsert(records, onConflict: 'sync_id')
          .select();
      if (res.isEmpty) {
        throw Exception(
            'السيرفر قبل الرفع 2xx لكن لم يعِد أي صف مرفوع لجدول $table');
      }
      debugPrint(
          '✅ [directPushAllReports] تم التحقق من ${res.length} صف في $table');
    } on PostgrestException catch (e) {
      if (e.code == '42P10' ||
          e.message.toLowerCase().contains('unique or exclusion constraint')) {
        debugPrint(
            '⚠️ [directPushAllReports] جدول $table لا يحتوي على قيد فريد لـ sync_id. المحاولة بـ id...');
        final res = await _supabase.from(table).upsert(records).select();
        if (res.isEmpty) {
          throw Exception(
              'السيرفر قبل الرفع 2xx لكن لم يعِد أي صف مرفوع لجدول $table');
        }
      } else if (e.code == 'PGRST204' ||
          e.code == '42703' ||
          e.message.toLowerCase().contains('column')) {
        debugPrint(
            '⚠️ [directPushAllReports] حقل غير موجود في جدول $table (${e.message})، جاري إزالة الأعمدة الاختيارية وإعادة الرفع...');
        for (var r in records) {
          if (e.message.contains("'status'") || e.message.contains('status')) {
            r.remove('status');
          }
          if (e.message.contains('colors')) r.remove('colors');
          if (e.message.contains('department')) r.remove('department');
          if (e.message.contains('technician_id')) r.remove('technician_id');
          if (e.message.contains('is_sheet')) r.remove('is_sheet');
          if (e.message.contains('paperLayers') ||
              e.message.contains('paper_layers')) {
            r.remove('paperLayers');
            r.remove('paper_layers');
          }
        }
        try {
          final res = await _supabase
              .from(table)
              .upsert(records, onConflict: 'sync_id')
              .select();
          if (res.isEmpty) {
            throw Exception(
                'السيرفر قبل الرفع الاحتياطي 2xx لكن لم يعِد أي صف لجدول $table');
          }
        } on PostgrestException catch (fallbackErr) {
          if (fallbackErr.code == '42P10' ||
              fallbackErr.message
                  .toLowerCase()
                  .contains('unique or exclusion constraint')) {
            final res = await _supabase.from(table).upsert(records).select();
            if (res.isEmpty) {
              throw Exception(
                  'السيرفر قبل الرفع الاحتياطي 2xx لكن لم يعِد أي صف لجدول $table');
            }
          } else {
            rethrow;
          }
        }
      } else {
        rethrow;
      }
    }
  }
}
