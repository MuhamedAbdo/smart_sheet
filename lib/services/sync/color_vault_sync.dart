// lib/services/sync/color_vault_sync.dart
//
// Mixin: ColorVaultSync on SyncServiceBase
// المسؤولية: مزامنة خزنة الألوان (Color Vault) بين أجهزة المصنع الواحد
//   • الجداول: color_vault_items + color_vault_versions
//   • الصناديق: color_vault + color_versions
//   • المعرّف المشترك: sync_id (UUID) — مفاتيح Hive محلية (int) وتختلف بين الأجهزة
//   • ربط الإصدارات: color_sync_id (sync_id للون الأب)
//
// 🔑 part of sync_service.dart — نفس الـ library → يرى جميع الـ private.
//    mixin on SyncServiceBase → يرى _supabase + _scheduleReconnect + _reconnectAttempts.

part of '../sync_service.dart';

// ─── ثوابت عامة (قابلة للاختبار) ─────────────────────────────────
const String kColorVaultItemsTable = 'color_vault_items';
const String kColorVaultVersionsTable = 'color_vault_versions';
const String kColorVaultBoxName = 'color_vault';
const String kColorVersionsBoxName = 'color_versions';

/// حقول الألوان المسموح رفعها/تنزيلها من السيرفر (whitelist)
/// أي حقل خارج هذه القائمة يُتجاهل تماماً لمنع إرسال أعمدة غير موجودة.
const List<String> _colorServerFields = [
  'sync_id',
  'name',
  'hex',
  'rgb',
  'target_rgb',
  'target_hex',
  'expected_rgb',
  'expected_hex',
  'c',
  'm',
  'y',
  'k',
  'white_ink_enabled',
  'white_percentage',
  'latest_version',
  'technician_user_id',
  'technician_name',
  'technician_email',
  'department_name',
  'customer_name',
  'customer_item_name',
  'customer_item_code',
  'tinting_technician_name',
  'created_at',
];

/// حقول الإصدارات المسموح رفعها/تنزيلها من السيرفر
const List<String> _versionServerFields = [
  'sync_id',
  'color_sync_id',
  'c',
  'm',
  'y',
  'k',
  'expected_rgb',
  'expected_hex',
  'white_ink_enabled',
  'white_percentage',
  'customer_name',
  'customer_item_name',
  'customer_item_code',
  'tinting_technician_name',
  'version',
  'created_at',
];

// ==============================================================
// تحويل السجلات: Hive ↔ Server
// ==============================================================

List<int>? _toIntList(dynamic value) {
  if (value is List) {
    return value
        .map((e) => e is num ? e.toInt() : int.tryParse(e.toString()) ?? 0)
        .toList();
  }
  return null;
}

int? _toInt(dynamic value) {
  if (value is int) return value;
  if (value is num) return value.toInt();
  return int.tryParse(value?.toString() ?? '');
}

double? _toDouble(dynamic value) {
  if (value is num) return value.toDouble();
  return double.tryParse(value?.toString() ?? '');
}

bool? _toBool(dynamic value) {
  if (value is bool) return value;
  if (value == null) return null;
  final s = value.toString().trim().toLowerCase();
  if (s == 'true' || s == '1') return true;
  if (s == 'false' || s == '0') return false;
  return null;
}

String? _toStr(dynamic value) {
  if (value == null) return null;
  final s = value.toString().trim();
  return s.isEmpty || s.toLowerCase() == 'null' ? null : s;
}

/// تحويل سجل لون من Hive إلى حمولة السيرفر (whitelist + أنواع آمنة)
Map<String, dynamic> colorRecordToServerPayload(Map<String, dynamic> record) {
  final payload = <String, dynamic>{};
  for (final key in _colorServerFields) {
    final value = record[key];
    switch (key) {
      case 'rgb':
      case 'target_rgb':
      case 'expected_rgb':
        payload[key] = _toIntList(value);
        break;
      case 'c':
      case 'm':
      case 'y':
      case 'k':
      case 'latest_version':
        payload[key] = _toInt(value);
        break;
      case 'white_percentage':
        payload[key] = _toDouble(value);
        break;
      case 'white_ink_enabled':
        payload[key] = _toBool(value);
        break;
      default:
        payload[key] = _toStr(value) ?? value;
        break;
    }
  }
  return payload;
}

/// تحويل سجل لون من السيرفر إلى صيغة Hive
Map<String, dynamic> colorRowToHiveRecord(Map<String, dynamic> row) {
  final record = <String, dynamic>{};
  for (final key in _colorServerFields) {
    final value = row[key];
    switch (key) {
      case 'rgb':
      case 'target_rgb':
      case 'expected_rgb':
        final list = _toIntList(value);
        if (list != null) record[key] = list;
        break;
      case 'c':
      case 'm':
      case 'y':
      case 'k':
      case 'latest_version':
        final i = _toInt(value);
        if (i != null) record[key] = i;
        break;
      case 'white_percentage':
        final d = _toDouble(value);
        if (d != null) record[key] = d;
        break;
      case 'white_ink_enabled':
        final b = _toBool(value);
        if (b != null) record[key] = b;
        break;
      default:
        if (value != null) record[key] = value;
        break;
    }
  }
  return record;
}

/// تحويل سجل إصدار من Hive إلى حمولة السيرفر
Map<String, dynamic> versionRecordToServerPayload(
  Map<String, dynamic> record, {
  required String colorSyncId,
}) {
  final payload = <String, dynamic>{};
  for (final key in _versionServerFields) {
    if (key == 'color_sync_id') {
      payload[key] = colorSyncId;
      continue;
    }
    final value = record[key];
    switch (key) {
      case 'expected_rgb':
        payload[key] = _toIntList(value);
        break;
      case 'c':
      case 'm':
      case 'y':
      case 'k':
      case 'version':
        payload[key] = _toInt(value);
        break;
      case 'white_percentage':
        payload[key] = _toDouble(value);
        break;
      case 'white_ink_enabled':
        payload[key] = _toBool(value);
        break;
      default:
        payload[key] = _toStr(value) ?? value;
        break;
    }
  }
  return payload;
}

/// تحويل سجل إصدار من السيرفر إلى صيغة Hive (بدون color_id —
/// يُحلّ لاحقاً عبر color_sync_id لأنه مفتاح محلي يختلف بين الأجهزة)
Map<String, dynamic> versionRowToHiveRecord(Map<String, dynamic> row) {
  final record = <String, dynamic>{};
  for (final key in _versionServerFields) {
    final value = row[key];
    switch (key) {
      case 'expected_rgb':
        final list = _toIntList(value);
        if (list != null) record[key] = list;
        break;
      case 'c':
      case 'm':
      case 'y':
      case 'k':
      case 'version':
        final i = _toInt(value);
        if (i != null) record[key] = i;
        break;
      case 'white_percentage':
        final d = _toDouble(value);
        if (d != null) record[key] = d;
        break;
      case 'white_ink_enabled':
        final b = _toBool(value);
        if (b != null) record[key] = b;
        break;
      default:
        if (value != null) record[key] = value;
        break;
    }
  }
  return record;
}

// ==============================================================
// عمليات الصناديق (Box operations) — قابلة للاختبار بمعزل عن Supabase
// ==============================================================

/// إيجاد مفتاح اللون المحلي المطابق لـ sync_id معيّن
/// (المفتاح قد يكون int للسجلات المحلية أو sync_id للسجلات القادمة من الشبكة)
dynamic findColorKeyBySyncId(Box box, String syncId) {
  if (syncId.isEmpty) return null;
  if (box.containsKey(syncId)) return syncId;
  for (final key in box.keys) {
    final v = box.get(key);
    if (v is Map && v['sync_id']?.toString() == syncId) return key;
  }
  return null;
}

/// إيجاد مفتاح الإصدار المحلي المطابق لـ sync_id معيّن
dynamic findVersionKeyBySyncId(Box box, String syncId) {
  if (syncId.isEmpty) return null;
  if (box.containsKey(syncId)) return syncId;
  for (final key in box.keys) {
    final v = box.get(key);
    if (v is Map && v['sync_id']?.toString() == syncId) return key;
  }
  return null;
}

/// حلّ مفتاح اللون المحلي من color_sync_id (لربط الإصدار بلونّه)
dynamic resolveColorKeyBySyncId(Box colorBox, String? colorSyncId) {
  if (colorSyncId == null || colorSyncId.isEmpty) return null;
  return findColorKeyBySyncId(colorBox, colorSyncId);
}

/// دمج/تحديث سجل لون في الصندوق بدون تكرار.
/// يحافظ على المفتاح المحلي الحالي إن وُجد (لأن الإصدارات تشير إليه عبر color_id).
/// يُعيد المفتاح المستخدم.
Future<dynamic> upsertColorRecordInBox(
  Box box,
  Map<String, dynamic> hiveRecord,
) async {
  final syncId = hiveRecord['sync_id']?.toString();
  dynamic key;
  if (syncId != null && syncId.isNotEmpty) {
    key = findColorKeyBySyncId(box, syncId);
  }
  key ??=
      syncId != null && syncId.isNotEmpty ? syncId : await box.add(hiveRecord);
  // دمج مع السجل المحلي الموجود للحفاظ على أي حقول محلية إضافية
  final existing = box.get(key);
  if (existing is Map) {
    final merged = Map<String, dynamic>.from(existing);
    merged.addAll(hiveRecord);
    await box.put(key, merged);
  } else {
    await box.put(key, hiveRecord);
  }
  return key;
}

/// دمج/تحديث سجل إصدار في الصندوق بدون تكرار.
/// يملأ color_id من color_sync_id تلقائياً عند توفر اللون محلياً.
Future<dynamic> upsertVersionRecordInBox(
  Box verBox,
  Box colorBox,
  Map<String, dynamic> hiveRecord,
) async {
  final syncId = hiveRecord['sync_id']?.toString();
  final colorSyncId = hiveRecord['color_sync_id']?.toString();

  // حلّ color_id (المفتاح المحلي للون) من color_sync_id
  if (colorSyncId != null && colorSyncId.isNotEmpty) {
    final resolved = resolveColorKeyBySyncId(colorBox, colorSyncId);
    if (resolved != null) {
      hiveRecord['color_id'] = resolved;
    }
  }

  dynamic key;
  if (syncId != null && syncId.isNotEmpty) {
    key = findVersionKeyBySyncId(verBox, syncId);
  }
  key ??= syncId != null && syncId.isNotEmpty
      ? syncId
      : await verBox.add(hiveRecord);
  final existing = verBox.get(key);
  if (existing is Map) {
    final merged = Map<String, dynamic>.from(existing);
    merged.addAll(hiveRecord);
    await verBox.put(key, merged);
  } else {
    await verBox.put(key, hiveRecord);
  }
  return key;
}

/// إصلاح روابط color_id للإصدارات بعد وصول لون جديد:
/// أي إصدار له color_sync_id مطابق ولم يُحلّ color_id بعد يُربط الآن.
Future<int> repairVersionColorLinks(
  Box verBox,
  Box colorBox,
  String colorSyncId,
  dynamic colorKey,
) async {
  var fixed = 0;
  for (final key in verBox.keys.toList()) {
    final v = verBox.get(key);
    if (v is! Map) continue;
    if (v['color_sync_id']?.toString() != colorSyncId) continue;
    final currentColorId = v['color_id'];
    // الربط مطلوب فقط إذا كان color_id فارغاً أو غير مطابق للمفتاح الصحيح
    if (currentColorId != colorKey) {
      final updated = Map<String, dynamic>.from(v);
      updated['color_id'] = colorKey;
      await verBox.put(key, updated);
      fixed++;
    }
  }
  return fixed;
}

/// حذف لون محلياً مع كل إصداراته (يطابق سلوك _deleteColor في الواجهة)
/// يُعيد عدد الإصدارات المحذوفة
Future<int> deleteColorFromBoxes(
  Box box,
  Box verBox,
  String colorSyncId,
) async {
  final colorKey = findColorKeyBySyncId(box, colorSyncId);
  var deletedVersions = 0;

  // حذف الإصدارات المرتبطة (عبر color_sync_id أو color_id المحلي)
  final versionKeys = verBox.keys.where((k) {
    final v = verBox.get(k);
    if (v is! Map) return false;
    return v['color_sync_id']?.toString() == colorSyncId ||
        (colorKey != null && v['color_id'] == colorKey);
  }).toList();
  if (versionKeys.isNotEmpty) {
    await verBox.deleteAll(versionKeys);
    deletedVersions = versionKeys.length;
  }

  if (colorKey != null) {
    await box.delete(colorKey);
  }
  return deletedVersions;
}

// ==============================================================
// Mixin: ColorVaultSync
// ==============================================================

mixin ColorVaultSync on SyncServiceBase {
  RealtimeChannel? _colorVaultChannel;

  static const String _colorVaultChannelName = 'color_vault_channels';

  // ==============================================================
  // Public API — تستدعيها شاشات الخزنة بعد كل تعديل محلي
  // ==============================================================

  /// رفع/تحديث سجل لون في الطابور (Offline-First)
  /// [record] هو نفس الخريطة المحفوظة في صندوق color_vault
  Future<void> queueColorVaultColor(Map<String, dynamic> record) async {
    try {
      final syncId = record['sync_id']?.toString();
      if (syncId == null || syncId.isEmpty) {
        debugPrint('⚠️ [ColorVaultSync] تجاهل رفع لون بدون sync_id');
        return;
      }
      final payload = colorRecordToServerPayload(record);
      payload['sync_id'] = syncId;
      await pushToQueue(kColorVaultItemsTable, payload, operation: 'upsert');
    } catch (e) {
      debugPrint('❌ [ColorVaultSync] queueColorVaultColor: $e');
    }
  }

  /// رفع/تحديث سجل إصدار تركيبة في الطابور
  /// [record] هو نفس الخريطة المحفوظة في صندوق color_versions
  /// ويجب أن يحتوي color_sync_id (sync_id للون الأب)
  Future<void> queueColorVaultVersion(Map<String, dynamic> record) async {
    try {
      final syncId = record['sync_id']?.toString();
      final colorSyncId = record['color_sync_id']?.toString();
      if (syncId == null ||
          syncId.isEmpty ||
          colorSyncId == null ||
          colorSyncId.isEmpty) {
        debugPrint(
            '⚠️ [ColorVaultSync] تجاهل رفع إصدار بدون sync_id/color_sync_id');
        return;
      }
      final payload =
          versionRecordToServerPayload(record, colorSyncId: colorSyncId);
      payload['sync_id'] = syncId;
      await pushToQueue(kColorVaultVersionsTable, payload, operation: 'upsert');
    } catch (e) {
      debugPrint('❌ [ColorVaultSync] queueColorVaultVersion: $e');
    }
  }

  /// حذف لون وكل إصداراته من السيرفر عبر الطابور
  Future<void> deleteColorVaultColor(
    String colorSyncId, {
    List<String> versionSyncIds = const [],
  }) async {
    try {
      if (colorSyncId.isEmpty) return;
      await pushToQueue(kColorVaultItemsTable, {'sync_id': colorSyncId},
          operation: 'delete');
      for (final vid in versionSyncIds) {
        if (vid.isNotEmpty) {
          await pushToQueue(kColorVaultVersionsTable, {'sync_id': vid},
              operation: 'delete');
        }
      }
    } catch (e) {
      debugPrint('❌ [ColorVaultSync] deleteColorVaultColor: $e');
    }
  }

  // ==============================================================
  // Initial Sync — ترحيل المحلي + سحب السيرفر
  // ==============================================================

  /// المزامنة المبدئية: توليد sync_id للسجلات القديمة ورفعها،
  /// ثم سحب كل بيانات المصنع من السيرفر ودمجها في Hive.
  Future<void> _initColorVaultSync(String factoryId) async {
    try {
      final box = Hive.isBoxOpen(kColorVaultBoxName)
          ? Hive.box(kColorVaultBoxName)
          : await Hive.openBox(kColorVaultBoxName);
      final verBox = Hive.isBoxOpen(kColorVersionsBoxName)
          ? Hive.box(kColorVersionsBoxName)
          : await Hive.openBox(kColorVersionsBoxName);

      // 1) ترحيل السجلات المحلية القديمة: توليد sync_id + رفعها للسيرفر
      await _ensureLocalSyncIds(box, verBox);

      // 2) سحب الألوان من السيرفر
      try {
        final colors = await _supabase
            .from(kColorVaultItemsTable)
            .select()
            .eq('factory_id', factoryId)
            .timeout(const Duration(seconds: 10));
        var applied = 0;
        for (final row in colors) {
          await _applyColorServerRow(
              box, verBox, Map<String, dynamic>.from(row as Map));
          applied++;
        }
        debugPrint('✅ [ColorVaultSync] سحب $applied لون من السيرفر');
      } catch (e) {
        debugPrint('⚠️ [ColorVaultSync] فشل سحب الألوان: $e');
      }

      // 3) سحب الإصدارات من السيرفر (بعد الألوان لحلّ color_id مباشرة)
      try {
        final versions = await _supabase
            .from(kColorVaultVersionsTable)
            .select()
            .eq('factory_id', factoryId)
            .timeout(const Duration(seconds: 10));
        var applied = 0;
        for (final row in versions) {
          await _applyVersionServerRow(
              verBox, box, Map<String, dynamic>.from(row as Map));
          applied++;
        }
        debugPrint('✅ [ColorVaultSync] سحب $applied إصدار من السيرفر');
      } catch (e) {
        debugPrint('⚠️ [ColorVaultSync] فشل سحب الإصدارات: $e');
      }
    } catch (e) {
      debugPrint('❌ [ColorVaultSync] _initColorVaultSync: $e');
    }
  }

  /// توليد sync_id لأي سجل محلي قديم ينقصه، وحفظه في Hive،
  /// ودفعه لطابور المزامنة ليُرفع للسيرفر.
  Future<void> _ensureLocalSyncIds(Box box, Box verBox) async {
    var migrated = 0;

    // ─── الألوان أولاً (لأن الإصدارات تعتمد على sync_id اللون) ───
    final colorEntries = <dynamic, Map<String, dynamic>>{};
    for (final key in box.keys) {
      final v = box.get(key);
      if (v is Map) {
        colorEntries[key] = Map<String, dynamic>.from(v);
      }
    }
    for (final entry in colorEntries.entries) {
      final record = entry.value;
      var syncId = record['sync_id']?.toString();
      if (syncId == null || syncId.isEmpty) {
        syncId = const Uuid().v4();
        record['sync_id'] = syncId;
        await box.put(entry.key, record);
        migrated++;
      }
      // رفع السجل للتأكد من وجوده بالسيرفر (upsert آمن)
      unawaited(queueColorVaultColor(record));
    }

    // ─── الإصدارات ───
    final versionEntries = <dynamic, Map<String, dynamic>>{};
    for (final key in verBox.keys) {
      final v = verBox.get(key);
      if (v is Map) {
        versionEntries[key] = Map<String, dynamic>.from(v);
      }
    }
    for (final entry in versionEntries.entries) {
      final record = entry.value;
      var syncId = record['sync_id']?.toString();
      if (syncId == null || syncId.isEmpty) {
        syncId = const Uuid().v4();
        record['sync_id'] = syncId;
      }

      // حلّ color_sync_id من color_id المحلي إن كان ناقصاً
      var colorSyncId = record['color_sync_id']?.toString();
      if (colorSyncId == null || colorSyncId.isEmpty) {
        final localColorId = record['color_id'];
        if (localColorId != null) {
          final colorRecord = box.get(localColorId);
          if (colorRecord is Map) {
            colorSyncId = colorRecord['sync_id']?.toString();
          }
        }
        if (colorSyncId != null && colorSyncId.isNotEmpty) {
          record['color_sync_id'] = colorSyncId;
        }
      }

      await verBox.put(entry.key, record);
      unawaited(queueColorVaultVersion(record));
    }

    if (migrated > 0) {
      debugPrint(
          '🔄 [ColorVaultSync] ترحيل $migrated سجل محلي قديم بـ sync_id جديد');
    }
  }

  // ==============================================================
  // Real-time Channel Setup & Teardown
  // ==============================================================

  void _setupColorVaultChannels(String factoryId) {
    if (_isDisposed) return;

    final filter = PostgresChangeFilter(
      type: PostgresChangeFilterType.eq,
      column: 'factory_id',
      value: factoryId,
    );

    _colorVaultChannel = _supabase
        .channel('rt_color_vault_${factoryId}_v1')
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: kColorVaultItemsTable,
          filter: filter,
          callback: (payload) => _onColorVaultItemChange(payload, factoryId),
        )
        .onPostgresChanges(
          event: PostgresChangeEvent.all,
          schema: 'public',
          table: kColorVaultVersionsTable,
          filter: filter,
          callback: (payload) => _onColorVaultVersionChange(payload, factoryId),
        )
        .subscribe((status, error) {
      if (status == RealtimeSubscribeStatus.subscribed) {
        debugPrint('✅ SUBSCRIBED → color_vault (factory: $factoryId)');
        _reconnectAttempts[_colorVaultChannelName] = 0;
      } else if (status == RealtimeSubscribeStatus.timedOut ||
          status == RealtimeSubscribeStatus.channelError) {
        debugPrint('❌ color_vault channel $status: $error — إعادة جدولة');
        _scheduleReconnect(_colorVaultChannelName, () async {
          await _tearDownColorVaultChannels();
          _setupColorVaultChannels(factoryId);
        });
      }
    });
  }

  Future<void> _tearDownColorVaultChannels() async {
    if (_colorVaultChannel != null) {
      await _supabase.removeChannel(_colorVaultChannel!);
      _colorVaultChannel = null;
    }
  }

  // ==============================================================
  // Real-time Callbacks
  // ==============================================================

  Future<Box> _openColorBox() async {
    return Hive.isBoxOpen(kColorVaultBoxName)
        ? Hive.box(kColorVaultBoxName)
        : await Hive.openBox(kColorVaultBoxName);
  }

  Future<Box> _openVersionsBox() async {
    return Hive.isBoxOpen(kColorVersionsBoxName)
        ? Hive.box(kColorVersionsBoxName)
        : await Hive.openBox(kColorVersionsBoxName);
  }

  /// تطبيق سجل لون من السيرفر على الصندوق المحلي
  Future<void> _applyColorServerRow(
    Box box,
    Box verBox,
    Map<String, dynamic> row,
  ) async {
    final hiveRecord = colorRowToHiveRecord(row);
    final syncId = row['sync_id']?.toString();
    if (syncId == null || syncId.isEmpty) return;

    final key = await upsertColorRecordInBox(box, hiveRecord);

    // إصلاح روابط الإصدارات التي قد تكون سبقت اللون
    await repairVersionColorLinks(verBox, box, syncId, key);
  }

  /// تطبيق سجل إصدار من السيرفر على الصندوق المحلي
  Future<void> _applyVersionServerRow(
    Box verBox,
    Box colorBox,
    Map<String, dynamic> row,
  ) async {
    final hiveRecord = versionRowToHiveRecord(row);
    final syncId = row['sync_id']?.toString();
    final colorSyncId = row['color_sync_id']?.toString();
    if (syncId == null || syncId.isEmpty) return;
    if (colorSyncId != null && colorSyncId.isNotEmpty) {
      hiveRecord['color_sync_id'] = colorSyncId;
    }

    await upsertVersionRecordInBox(verBox, colorBox, hiveRecord);
  }

  void _onColorVaultItemChange(
    PostgresChangePayload payload,
    String myFactoryId,
  ) async {
    try {
      // تجاهل أحداث المصانع الأخرى (فلتر الخادم أساسي + تحقق دفاعي)
      final recordFactoryId =
          (payload.newRecord['factory_id'] ?? payload.oldRecord['factory_id'])
              ?.toString();
      if (recordFactoryId != null &&
          recordFactoryId.isNotEmpty &&
          recordFactoryId != myFactoryId) {
        return;
      }

      final isDelete = payload.eventType == PostgresChangeEvent.delete;
      final row = isDelete
          ? (payload.oldRecord.isNotEmpty
              ? payload.oldRecord
              : payload.newRecord)
          : payload.newRecord;
      final syncId = row['sync_id']?.toString();
      if (syncId == null || syncId.isEmpty) return;

      final box = await _openColorBox();
      final verBox = await _openVersionsBox();

      if (isDelete) {
        await deleteColorFromBoxes(box, verBox, syncId);
        debugPrint('🗑️ [color_vault_items] حذف متزامن: $syncId');
      } else {
        await _applyColorServerRow(box, verBox, row);
        debugPrint('📥 [color_vault_items] ${payload.eventType}: $syncId');
      }
    } catch (e) {
      debugPrint('❌ [ColorVaultSync] _onColorVaultItemChange: $e');
    }
  }

  void _onColorVaultVersionChange(
    PostgresChangePayload payload,
    String myFactoryId,
  ) async {
    try {
      final recordFactoryId =
          (payload.newRecord['factory_id'] ?? payload.oldRecord['factory_id'])
              ?.toString();
      if (recordFactoryId != null &&
          recordFactoryId.isNotEmpty &&
          recordFactoryId != myFactoryId) {
        return;
      }

      final isDelete = payload.eventType == PostgresChangeEvent.delete;
      final row = isDelete
          ? (payload.oldRecord.isNotEmpty
              ? payload.oldRecord
              : payload.newRecord)
          : payload.newRecord;
      final syncId = row['sync_id']?.toString();
      if (syncId == null || syncId.isEmpty) return;

      final verBox = await _openVersionsBox();
      final box = await _openColorBox();

      if (isDelete) {
        final key = findVersionKeyBySyncId(verBox, syncId);
        if (key != null) {
          await verBox.delete(key);
        }
        debugPrint('🗑️ [color_vault_versions] حذف متزامن: $syncId');
      } else {
        await _applyVersionServerRow(verBox, box, row);
        debugPrint('📥 [color_vault_versions] ${payload.eventType}: $syncId');
      }
    } catch (e) {
      debugPrint('❌ [ColorVaultSync] _onColorVaultVersionChange: $e');
    }
  }
}
