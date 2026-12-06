import 'dart:async';
import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/screens/client_items_screen.dart';
import 'package:smart_sheet/screens/add_sheet_size_screen.dart';
import 'package:smart_sheet/widgets/saved_size_search_bar.dart';
import 'package:smart_sheet/utils/ui_utils.dart';
import 'package:smart_sheet/services/sync_service.dart';
import 'package:smart_sheet/services/image_sync_service.dart';
import 'package:smart_sheet/services/supabase_manager.dart';
import 'package:smart_sheet/utils/permission_helper.dart';
import 'package:smart_sheet/models/worker_model.dart';
import 'package:smart_sheet/widgets/smart_sheet_card.dart';

// تعريف أنواع الترتيب
enum SortType {
  alphabetical,
  newest,
}

class SavedSizesScreen extends StatefulWidget {
  const SavedSizesScreen({super.key});

  @override
  State<SavedSizesScreen> createState() => _SavedSizesScreenState();
}

class _SavedSizesScreenState extends State<SavedSizesScreen> {
  String searchQuery = "";
  SortType _currentSort = SortType.alphabetical;
  bool isSearching = false;
  late Box _savedSheetSizesBox;
  bool _isLoading = true;
  Timer? _searchDebounce;
  late TextEditingController _searchController;
  late FocusNode _searchFocusNode;

  @override
  void initState() {
    super.initState();
    _searchController = TextEditingController();
    _searchFocusNode = FocusNode();
    _initBox();
  }

  Future<void> _initBox() async {
    _savedSheetSizesBox = await Hive.openBox('savedSheetSizes');
    setState(() => _isLoading = false);
  }

  @override
  void dispose() {
    FocusManager.instance.primaryFocus?.unfocus();
    _searchController.dispose();
    _searchFocusNode.dispose();
    _searchDebounce?.cancel();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    if (_isLoading) {
      return const Scaffold(body: Center(child: CircularProgressIndicator()));
    }

    return Scaffold(
      appBar: AppBar(
        title: isSearching
            ? SavedSizeSearchBar(
                controller: _searchController,
                focusNode: _searchFocusNode,
                onChanged: (v) {
                  if (_searchDebounce?.isActive ?? false) {
                    _searchDebounce!.cancel();
                  }
                  _searchDebounce =
                      Timer(const Duration(milliseconds: 300), () {
                    if (mounted) setState(() => searchQuery = v);
                  });
                })
            : const Text("سجل العملاء"),
        centerTitle: true,
        actions: [
          IconButton(
            icon: Icon(isSearching ? Icons.close : Icons.search),
            onPressed: () => setState(() {
              isSearching = !isSearching;
              if (!isSearching) {
                searchQuery = "";
                _searchController.clear();
                _searchFocusNode.unfocus();
              } else {
                _searchFocusNode.requestFocus();
              }
            }),
          ),
          PopupMenuButton<SortType>(
            icon: const Icon(Icons.sort),
            onSelected: (val) => setState(() => _currentSort = val),
            itemBuilder: (ctx) => [
              const PopupMenuItem(
                  value: SortType.alphabetical, child: Text("ترتيب أبجدي")),
              const PopupMenuItem(
                  value: SortType.newest, child: Text("الأحدث أولاً")),
            ],
          ),
        ],
      ),
      body: ValueListenableBuilder(
        valueListenable: Hive.box<Worker>('workers_flexo').listenable(),
        builder: (context, _, __) {
          return ValueListenableBuilder(
            valueListenable: _savedSheetSizesBox.listenable(),
            builder: (context, Box box, _) {
              final clients = _getUniqueClients(box);

              return Column(
                children: [
                  _buildClientsCountBar(clients.length),
                  Expanded(
                    child: clients.isEmpty
                        ? Center(
                            child: Text(
                              searchQuery.isEmpty
                                  ? "لا يوجد عملاء مسجلون حالياً"
                                  : "لا توجد نتائج لبحثك",
                              style: const TextStyle(
                                  color: Colors.grey, fontSize: 16),
                            ),
                          )
                        : ListView.builder(
                            padding: const EdgeInsets.only(
                                bottom: 80, left: 8, right: 8, top: 4),
                            itemCount: clients.length,
                            itemBuilder: (context, index) {
                              final String clientName = clients[index];
                              final clientItems = box.values.where((e) =>
                                  e is Map &&
                                  (e['clientName']?.toString().trim() ?? '') ==
                                      clientName &&
                                  e['isClientRecord'] != true);
                              final Set<String> uniqueCodes = {};
                              for (var item in clientItems) {
                                final pCode =
                                    item['productCode']?.toString().trim() ??
                                        '';
                                final uniqueId = pCode.isNotEmpty
                                    ? pCode
                                    : (item['sync_id'] ??
                                            item['id'] ??
                                            item.hashCode)
                                        .toString();
                                uniqueCodes.add(uniqueId);
                              }
                              final int itemCount = uniqueCodes.length;

                              return _ClientCard(
                                clientName: clientName,
                                itemCount: itemCount,
                                onTap: () => Navigator.push(
                                  context,
                                  MaterialPageRoute(
                                    settings: RouteSettings(
                                        name: 'ClientItemsScreen_$clientName'),
                                    builder: (ctx) => ClientItemsScreen(
                                        clientName: clientName),
                                  ),
                                ),
                                onEdit: () => _navigateToEditClient(clientName),
                                onDelete: () =>
                                    _confirmDeleteClient(clientName),
                              );
                            },
                          ),
                  ),
                ],
              );
            },
          );
        },
      ),
    );
  }

  Widget _buildClientsCountBar(int totalClients) {
    return Container(
      margin: const EdgeInsets.fromLTRB(12, 12, 12, 6),
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        gradient: LinearGradient(
          colors: [Colors.blue.shade800, Colors.indigo.shade900],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
        borderRadius: BorderRadius.circular(12),
        boxShadow: [
          BoxShadow(
              color: Colors.black.withValues(alpha: 0.1),
              blurRadius: 4,
              offset: const Offset(0, 2)),
        ],
      ),
      child: Row(
        mainAxisAlignment: MainAxisAlignment.spaceBetween,
        children: [
          Row(
            children: [
              const Icon(Icons.people_alt_outlined,
                  color: Colors.white70, size: 20),
              const SizedBox(width: 8),
              Text(
                '$totalClients عميل مسجل',
                style: const TextStyle(
                    color: Colors.white,
                    fontSize: 16,
                    fontWeight: FontWeight.bold),
              ),
            ],
          ),
          if (PermissionHelper.canManageClientsAdd)
            IconButton(
              icon: const Icon(Icons.person_add),
              color: Colors.white,
              onPressed: () {
                Navigator.push(
                  context,
                  MaterialPageRoute(
                    builder: (context) => const AddSheetSizeScreen(),
                  ),
                );
              },
            ),
        ],
      ),
    );
  }

  void _navigateToEditClient(String clientName) {
    // جلب كافة السجلات المرتبطة بهذا العميل
    final allClientRecords = _savedSheetSizesBox.toMap().entries.where((e) {
      if (e.value is! Map) return false;
      return (e.value['clientName']?.toString().trim() ?? '') ==
          clientName.trim();
    }).toList();

    if (allClientRecords.isEmpty) return;

    // نبحث عن سجل العميل الأساسي
    final clientRecordIndex =
        allClientRecords.indexWhere((e) => e.value['isClientRecord'] == true);

    if (clientRecordIndex != -1) {
      final clientRecord = allClientRecords[clientRecordIndex];
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => AddSheetSizeScreen(
            existingData: Map<String, dynamic>.from(clientRecord.value),
            existingDataKey: clientRecord.key,
            isClientOnlyMode: true,
          ),
        ),
      );
    } else {
      // إذا لم يكن هناك سجل عميل أساسي، نفتح نموذج جديد بالاسم فقط لإنشاء "سجل عميل"
      Navigator.push(
        context,
        MaterialPageRoute(
          builder: (_) => AddSheetSizeScreen(
            clientName: clientName,
            isClientOnlyMode: true,
          ),
        ),
      );
    }
  }

  void _confirmDeleteClient(String clientName) {
    UIUtils.showDeleteConfirmation(
      context: context,
      title: "حذف العميل نهائياً",
      content:
          "هل أنت متأكد من حذف العميل \"$clientName\" وجميع الأصناف المرتبطة به؟\nسيتم حذف كافة البيانات المتعلقة بهذا العميل.",
      onConfirm: () => _deleteClientWithUndo(clientName),
    );
  }

  void _deleteClientWithUndo(String clientName) async {
    final box = _savedSheetSizesBox;
    final List<MapEntry<dynamic, dynamic>> backup = [];
    final keysToRemove = [];
    final List<Map<String, dynamic>> syncPayloads = [];

    for (var i = 0; i < box.length; i++) {
      final key = box.keyAt(i);
      final record = box.getAt(i);
      if (record is Map &&
          (record['clientName']?.toString().trim() ?? '') ==
              clientName.trim()) {
        backup.add(MapEntry(key, record));
        keysToRemove.add(key);
        // جمع sync_ids للحذف السحابي
        final syncId = record['sync_id']?.toString();
        if (syncId != null) {
          syncPayloads.add({'sync_id': syncId, 'id': syncId});
        }
      }
    }

    if (keysToRemove.isEmpty) return;

    final factoryId = await SupabaseManager.getFactoryId() ?? '';

    // ── حذف صور Cloudinary لجميع أصناف العميل قبل حذف السجلات ──
    if (factoryId.isNotEmpty) {
      for (final entry in backup) {
        final record = entry.value;
        if (record is! Map) continue;
        final recordSyncId = record['sync_id']?.toString();
        if (recordSyncId == null || recordSyncId.isEmpty) continue;
        final recordImagePaths =
            record['imagePaths'] ?? record['image_paths'];
        if (recordImagePaths is! List) continue;
        for (final rawPath in recordImagePaths) {
          if (rawPath is String && rawPath.startsWith('http')) {
            try {
              await ImageSyncService().cancelImage(
                factoryId: factoryId,
                recordSyncId: recordSyncId,
                imageReference: rawPath,
              );
            } catch (e) {
              // لا نعيق حذف العميل إذا فشل حذف صورة من Cloudinary
              debugPrint(
                '⚠️ [SavedSizes] فشل حذف صورة من Cloudinary للسجل $recordSyncId: $e',
              );
            }
          }
        }
      }
    }

    await box.deleteAll(keysToRemove);

    // مزامنة الحذف سحابياً
    for (final payload in syncPayloads) {
      SyncService.instance
          .pushToQueue('customers', payload, operation: 'delete');
    }

    if (mounted) {
      final messenger = ScaffoldMessenger.of(context);
      messenger.clearSnackBars();
      UIUtils.showUndoSnackBar(
        context: context,
        message: 'تم حذف العميل "$clientName"',
        onUndo: () async {
          messenger.clearSnackBars();
          for (var entry in backup) {
            await box.put(entry.key, entry.value);
          }
          // إعادة السجلات سحابياً
          for (final entry in backup) {
            if (entry.value is Map) {
              SyncService.instance.pushToQueue(
                'customers',
                Map<String, dynamic>.from(entry.value),
              );
            }
          }
        },
      );
    }
  }

  List<String> _getUniqueClients(Box box) {
    final Map<String, DateTime> clientMap = {};
    final Map<String, String> clientCodeMap = {}; // تخزين كود لكل عميل للبحث
    final String query = _normalizeString(searchQuery);

    for (var i = 0; i < box.length; i++) {
      final record = box.getAt(i);
      if (record is Map) {
        final String name = (record['clientName'] ?? '').toString().trim();
        if (name.isEmpty) continue;

        final String code = (record['productCode'] ?? '').toString().trim();
        final DateTime date = DateTime.tryParse(record['date'] ?? '') ??
            DateTime.fromMillisecondsSinceEpoch(0);

        // تحديث التاريخ وتخزين الكود (نفضل كود سجل العميل الأساسي إن وجد)
        if (!clientMap.containsKey(name) || date.isAfter(clientMap[name]!)) {
          clientMap[name] = date;
        }

        // نأخذ الكود فقط من سجل العميل الأساسي لضمان عدم الخلط بين كود الصنف وكود العميل
        if (record['isClientRecord'] == true) {
          clientCodeMap[name] = code;
        }
      }
    }

    // تصفية بحسب البحث (بالاسم أو بالكود)
    List<String> names = clientMap.keys.where((name) {
      if (query.isEmpty) return true;
      final String normalizedName = _normalizeString(name);
      final String normalizedCode = _normalizeString(clientCodeMap[name] ?? "");
      return normalizedName.contains(query) || normalizedCode.contains(query);
    }).toList();

    // الترتيب
    if (_currentSort == SortType.alphabetical) {
      names.sort((a, b) => a.compareTo(b));
    } else {
      names.sort((a, b) => clientMap[b]!.compareTo(clientMap[a]!));
    }

    return names;
  }

  String _normalizeString(String input) {
    if (input.isEmpty) return "";
    String normalized = input.trim().toLowerCase();
    normalized = normalized.replaceAll(RegExp(r'[أإآ]'), 'ا');
    normalized = normalized.replaceAll('ة', 'ه');
    normalized = normalized.replaceAll('ى', 'ي');
    const arabicNumbers = ['٠', '١', '٢', '٣', '٤', '٥', '٦', '٧', '٨', '٩'];
    for (int i = 0; i < arabicNumbers.length; i++) {
      normalized = normalized.replaceAll(arabicNumbers[i], i.toString());
    }
    return normalized;
  }
}

class _ClientCard extends StatelessWidget {
  final String clientName;
  final int itemCount;
  final VoidCallback onTap;
  final VoidCallback onEdit;
  final VoidCallback onDelete;

  const _ClientCard({
    required this.clientName,
    required this.itemCount,
    required this.onTap,
    required this.onEdit,
    required this.onDelete,
  });

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return SmartSheetCard(
      margin: const EdgeInsets.symmetric(vertical: 6, horizontal: 4),
      padding: const EdgeInsets.symmetric(vertical: 4),
      onTap: onTap,
      child: ListTile(
        leading: CircleAvatar(
          backgroundColor: Colors.blue.shade700,
          child: const Icon(Icons.person, color: Colors.white),
        ),
        title: Text(
          clientName,
          style: TextStyle(
            fontWeight: FontWeight.bold,
            fontSize: 16,
            color: isDark ? Colors.white : theme.colorScheme.onSurface,
          ),
        ),
        subtitle: Text(
          '$itemCount صنف مسجل',
          style: TextStyle(
            color: isDark
                ? Colors.white70
                : theme.colorScheme.onSurface.withValues(alpha: 0.7),
          ),
        ),
        trailing: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            if (PermissionHelper.canManageClientsEdit)
              IconButton(
                icon: const Icon(Icons.edit, color: Colors.blue, size: 20),
                onPressed: onEdit,
                tooltip: "تعديل بيانات العميل",
              ),
            if (PermissionHelper.canManageClientsDelete)
              IconButton(
                icon: const Icon(Icons.delete, color: Colors.red, size: 20),
                onPressed: onDelete,
                tooltip: "حذف العميل",
              ),
            Icon(
              Icons.arrow_forward_ios,
              size: 16,
              color: isDark
                  ? Colors.white54
                  : theme.colorScheme.onSurface.withValues(alpha: 0.5),
            ),
          ],
        ),
      ),
    );
  }
}
