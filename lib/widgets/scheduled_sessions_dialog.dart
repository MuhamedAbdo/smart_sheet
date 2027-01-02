// lib/widgets/scheduled_sessions_dialog.dart

import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/models/live_session.dart';
import 'package:smart_sheet/services/sync_service.dart';
import 'package:smart_sheet/services/server_time_service.dart';
import 'package:smart_sheet/utils/ui_utils.dart';

class ScheduledSessionsDialog extends StatefulWidget {
  final String department;

  const ScheduledSessionsDialog({super.key, required this.department});

  @override
  State<ScheduledSessionsDialog> createState() =>
      _ScheduledSessionsDialogState();
}

class _ScheduledSessionsDialogState extends State<ScheduledSessionsDialog> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final isDark = theme.brightness == Brightness.dark;

    return Directionality(
      textDirection: TextDirection.rtl,
      child: Center(
        child: Container(
          margin: EdgeInsets.only(
            bottom: MediaQuery.of(context).viewInsets.bottom + 16,
            left: 16,
            right: 16,
            top: 16,
          ),
          decoration: BoxDecoration(
            color: isDark
                ? const Color(0xFF1E293B)
                : theme.colorScheme.surfaceContainerHighest
                    .withValues(alpha: 0.3),
            borderRadius: BorderRadius.circular(24.0),
          ),
          child: ConstrainedBox(
            constraints: const BoxConstraints(maxWidth: 700, maxHeight: 600),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                // Header
                Container(
                  padding: const EdgeInsets.all(16),
                  decoration: BoxDecoration(
                    color:
                        isDark ? const Color(0xFF0F172A) : Colors.blue.shade50,
                    borderRadius:
                        const BorderRadius.vertical(top: Radius.circular(24)),
                  ),
                  child: Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.all(8),
                        decoration: BoxDecoration(
                          color: Colors.blue.withValues(alpha: 0.12),
                          borderRadius: BorderRadius.circular(10),
                        ),
                        child: const Icon(Icons.schedule,
                            color: Colors.blue, size: 22),
                      ),
                      const SizedBox(width: 12),
                      Text(
                        'الأوردرات المجدولة',
                        style: theme.textTheme.titleLarge?.copyWith(
                          fontWeight: FontWeight.bold,
                          color: isDark ? Colors.white : Colors.blue.shade800,
                        ),
                      ),
                      const Spacer(),
                      IconButton(
                        icon: const Icon(Icons.close),
                        onPressed: () => Navigator.pop(context),
                      ),
                    ],
                  ),
                ),
                // Content
                Expanded(
                  child: ValueListenableBuilder(
                    valueListenable:
                        Hive.box<LiveSession>('flexo_live_sessions')
                            .listenable(),
                    builder: (context, Box<LiveSession> box, _) {
                      final scheduledSessions = box.values
                          .where((s) => s.status == 'scheduled')
                          .where((s) {
                        if (widget.department == 'production_line') {
                          return s.department == 'production_line';
                        } else if (widget.department == 'crushing' ||
                            widget.department == 'die_cutting') {
                          return s.department == 'crushing' ||
                              s.department == 'die_cutting';
                        } else if (widget.department == 'staples' ||
                            widget.department == 'staple') {
                          return s.department == 'staples' ||
                              s.department == 'staple';
                        } else if (widget.department == 'flexo') {
                          return s.department == 'flexo' ||
                              s.department == null;
                        } else {
                          return s.department == widget.department;
                        }
                      }).toList()
                        ..sort((a, b) => b.startTime.compareTo(a.startTime));

                      if (scheduledSessions.isEmpty) {
                        return Center(
                          child: Column(
                            mainAxisAlignment: MainAxisAlignment.center,
                            children: [
                              Icon(Icons.schedule_outlined,
                                  size: 64, color: Colors.grey.shade400),
                              const SizedBox(height: 16),
                              Text(
                                'لا توجد أوردرات مجدولة',
                                style: TextStyle(
                                  fontSize: 18,
                                  color: Colors.grey.shade600,
                                  fontWeight: FontWeight.w500,
                                ),
                              ),
                              const SizedBox(height: 8),
                              Text(
                                'اضغط "جدولة" في شاشة بدء التشغيل لإضافة أوردر مجدول',
                                style: TextStyle(
                                  fontSize: 14,
                                  color: Colors.grey.shade500,
                                ),
                                textAlign: TextAlign.center,
                              ),
                            ],
                          ),
                        );
                      }

                      return ListView.builder(
                        padding: const EdgeInsets.all(16),
                        itemCount: scheduledSessions.length,
                        itemBuilder: (context, index) {
                          final session = scheduledSessions[index];
                          return _buildSessionCard(context, session, isDark);
                        },
                      );
                    },
                  ),
                ),
              ],
            ),
          ),
        ),
      ),
    );
  }

  String _safeValue(String value) {
    final trimmed = value.trim();
    return trimmed.isEmpty || trimmed.toLowerCase() == 'null' ? '—' : trimmed;
  }

  Widget _buildSessionCard(
      BuildContext context, LiveSession session, bool isDark) {
    return Card(
      margin: const EdgeInsets.only(bottom: 12),
      elevation: 2,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(16)),
      child: Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Container(
                  padding:
                      const EdgeInsets.symmetric(horizontal: 10, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.blue.withValues(alpha: 0.12),
                    borderRadius: BorderRadius.circular(8),
                  ),
                  child: Text(
                    'مجدول',
                    style: TextStyle(
                      fontSize: 12,
                      fontWeight: FontWeight.bold,
                      color: Colors.blue.shade700,
                    ),
                  ),
                ),
                const Spacer(),
                Text(
                  'الماكينة: ${session.machineName}',
                  style: TextStyle(
                    fontSize: 13,
                    fontWeight: FontWeight.w600,
                    color: isDark ? Colors.grey.shade300 : Colors.grey.shade700,
                  ),
                ),
              ],
            ),
            const SizedBox(height: 12),
            Row(
              children: [
                Expanded(
                  child: _buildInfoRow('👤 العميل', session.clientName, isDark),
                ),
                Expanded(
                  child: _buildInfoRow('📦 الصنف', session.productName, isDark),
                ),
              ],
            ),
            _buildInfoRow(
                '🏷️ كود الصنف', _safeValue(session.productCode), isDark),
            const SizedBox(height: 8),
            Row(
              children: [
                Expanded(
                  child: _buildInfoRow(
                      '🔢 أمر التشغيل', session.orderNumber, isDark),
                ),
                Expanded(
                  child: _buildInfoRow(
                      '👨‍🔧 الفني', session.technicianName, isDark),
                ),
              ],
            ),
            if (session.formNumber != null &&
                session.formNumber!.isNotEmpty) ...[
              const SizedBox(height: 8),
              _buildInfoRow('📋 رقم الفورمة', session.formNumber!, isDark),
            ],
            if (session.crewMembers != null &&
                session.crewMembers!.isNotEmpty) ...[
              const SizedBox(height: 8),
              _buildInfoRow(
                  '👥 الطاقم', session.crewMembers!.join('، '), isDark),
            ],
            const SizedBox(height: 16),
            Row(
              children: [
                Expanded(
                  child: ElevatedButton.icon(
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.green,
                      foregroundColor: Colors.white,
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.play_arrow, size: 18),
                    label: const Text('بدء الآن'),
                    onPressed: () => _startScheduledSession(context, session),
                  ),
                ),
                const SizedBox(width: 12),
                Expanded(
                  child: OutlinedButton.icon(
                    style: OutlinedButton.styleFrom(
                      foregroundColor: Colors.red,
                      side: BorderSide(color: Colors.red.shade300),
                      padding: const EdgeInsets.symmetric(vertical: 12),
                      shape: RoundedRectangleBorder(
                          borderRadius: BorderRadius.circular(12)),
                    ),
                    icon: const Icon(Icons.delete_outline, size: 18),
                    label: const Text('حذف'),
                    onPressed: () => _deleteScheduledSession(context, session),
                  ),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildInfoRow(String label, String value, bool isDark) {
    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Text(
          label,
          style: TextStyle(
            fontSize: 11,
            color: isDark ? Colors.grey.shade500 : Colors.grey.shade600,
            fontWeight: FontWeight.w500,
          ),
        ),
        const SizedBox(height: 2),
        Text(
          value,
          style: TextStyle(
            fontSize: 14,
            fontWeight: FontWeight.w600,
            color: isDark ? Colors.white : Colors.black87,
          ),
          maxLines: 1,
          overflow: TextOverflow.ellipsis,
        ),
      ],
    );
  }

  Future<void> _startScheduledSession(
      BuildContext context, LiveSession session) async {
    // التحقق من عدم وجود جلسة قيد التشغيل لنفس الماكينة
    final liveBox = Hive.box<LiveSession>('flexo_live_sessions');
    final isAlreadyRunning = liveBox.values
        .any((s) => s.machineName == session.machineName && s.isRunning);

    if (isAlreadyRunning) {
      UIUtils.showInfoSnackBar(
        message: 'لا يمكن البدء: الماكينة قيد التشغيل حالياً في جلسة أخرى',
        backgroundColor: Colors.red,
      );
      return;
    }

    // تحديث الجلسة لتصبح نشطة
    final updatedSession = session.copyWith(
      status: 'pending',
      startTime: ServerTimeService.nowUtc,
      lastStateChange: ServerTimeService.nowUtc,
      isRunning: true,
    );

    // حفظ التحديث محلياً — استخدام put لأن copyWith ينشئ كائناً جديداً غير موجود في الصندوق
    await liveBox.put(session.id, updatedSession);

    // إرسال للمزامنة السحابية
    await SyncService.instance.pushToQueue(
      'live_sessions',
      updatedSession.toJson(),
      operation: 'upsert',
    );

    if (context.mounted) {
      Navigator.pop(context); // إغلاق نافذة المجدولة
      UIUtils.showInfoSnackBar(
        message: '✅ تم بدء الجلسة المجدولة بنجاح',
        backgroundColor: Colors.green,
        icon: Icons.play_arrow,
      );
    }
  }

  Future<void> _deleteScheduledSession(
      BuildContext context, LiveSession session) async {
    UIUtils.showDeleteConfirmation(
      context: context,
      title: 'حذف الأوردر المجدول',
      content: 'هل أنت متأكد من حذف هذا الأوردر المجدول؟',
      confirmLabel: 'حذف',
      onConfirm: () async {
        try {
          await session.delete();

          if (context.mounted) {
            UIUtils.showInfoSnackBar(
              message: 'تم حذف الأوردر المجدول',
              backgroundColor: Colors.orange,
              icon: Icons.delete_sweep,
            );
          }
        } catch (e) {
          debugPrint('Error deleting scheduled session: $e');
          if (context.mounted) {
            UIUtils.showInfoSnackBar(
              message: 'فشل الحذف',
              backgroundColor: Colors.red,
              icon: Icons.error,
            );
          }
        }
      },
    );
  }
}
