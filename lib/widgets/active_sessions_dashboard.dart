import 'package:flutter/material.dart';
import 'package:hive_flutter/hive_flutter.dart';
import 'package:smart_sheet/models/live_session.dart';
import 'package:smart_sheet/models/downtime_interval.dart';
import 'package:smart_sheet/models/worker_model.dart';
import 'package:smart_sheet/widgets/session_card.dart';
import 'package:smart_sheet/services/sync_service.dart';
import 'package:smart_sheet/services/server_time_service.dart';

class ActiveSessionsDashboard extends StatelessWidget {
  final String? department;
  final Function(LiveSession) onFinishSession;
  final Function(LiveSession) onCancelSession; // ✅ إضافة دالة الإلغاء

  const ActiveSessionsDashboard({
    super.key,
    this.department,
    required this.onFinishSession,
    required this.onCancelSession, // ✅ تمرير الدالة للمُنشئ
  });

  @override
  Widget build(BuildContext context) {
    if (!Hive.isBoxOpen('flexo_live_sessions')) {
      return FutureBuilder(
        future: Hive.openBox<LiveSession>('flexo_live_sessions'),
        builder: (context, snapshot) {
          if (snapshot.connectionState == ConnectionState.done &&
              Hive.isBoxOpen('flexo_live_sessions')) {
            return _buildDashboardContent(
                context, Hive.box<LiveSession>('flexo_live_sessions'));
          }
          return const SizedBox.shrink();
        },
      );
    }
    return _buildDashboardContent(
        context, Hive.box<LiveSession>('flexo_live_sessions'));
  }

  Widget _buildDashboardContent(BuildContext context, Box<LiveSession> box) {
    return ValueListenableBuilder(
      valueListenable: box.listenable(),
      builder: (context, Box<LiveSession> openBox, _) {
        final sessions = openBox.values
            .where((s) {
              if (department == 'production_line') {
                return s.department == 'production_line';
              } else if (department == 'crushing' ||
                  department == 'die_cutting') {
                return s.department == 'crushing' ||
                    s.department == 'die_cutting';
              } else if (department == 'flexo' || department == null) {
                // ✅ FIX: null يُعامَل كـ 'flexo' (الحالة الافتراضية لشاشة تقرير الإنتاج)
                return s.department == 'flexo' || s.department == null;
              } else {
                return s.department == department;
              }
            })
            .where((session) {
              // ✅ استبعاد الجلسات المجدولة (status == 'scheduled') — لا تظهر ضمن الجارية
              if (session.status == 'scheduled') return false;
              // ✅ استبعاد أي جلسة تابعة لعامل منتهية خدمته (status == 'terminated')
              // ضمان دائم حتى بعد Restart / إعادة مزامنة من السحابة
              if (!Hive.isBoxOpen('workers')) return true;
              final workerBox = Hive.box<Worker>('workers');
              final isTerminated = workerBox.values.any((w) {
                final byId = w.status == 'terminated' &&
                    w.id != null &&
                    session.technicianId != null &&
                    session.technicianId == w.id;
                final byName = w.status == 'terminated' &&
                    session.technicianName.trim().isNotEmpty &&
                    session.technicianName.trim() == w.name.trim();
                return byId || byName;
              });
              return !isTerminated;
            })
            .toList()
            .reversed
            .toList();

        if (sessions.isEmpty) {
          return const SizedBox.shrink();
        }

        return Container(
          height: 280,
          padding: const EdgeInsets.symmetric(vertical: 8),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Padding(
                padding: EdgeInsets.symmetric(horizontal: 16, vertical: 4),
                child: Row(
                  children: [
                    Icon(Icons.bolt, color: Colors.amber, size: 20),
                    SizedBox(width: 8),
                    Text(
                      'أوامر التشغيل الجارية',
                      style: TextStyle(
                        fontWeight: FontWeight.bold,
                        fontSize: 14,
                      ),
                    ),
                  ],
                ),
              ),
              Expanded(
                child: ListView.builder(
                  scrollDirection: Axis.horizontal,
                  padding: const EdgeInsets.symmetric(horizontal: 8),
                  itemCount: sessions.length,
                  itemBuilder: (context, index) {
                    final session = sessions[index];
                    // ✅ التحقق من وجود تعارض (أكثر من جلسة نشطة لنفس الماكينة)
                    final hasConflict = sessions
                            .where((s) => s.machineName == session.machineName)
                            .length >
                        1;

                    return SessionCard(
                      session: session,
                      onFinish: () => onFinishSession(session),
                      onCancel: () =>
                          onCancelSession(session), // ✅ تمرير الدالة للبطاقة
                      onToggleDowntime: (shouldResume) =>
                          _toggleDowntime(session, shouldResume),
                      hasConflict: hasConflict, // ✅ تمرير حالة التعارض
                    );
                  },
                ),
              ),
            ],
          ),
        );
      },
    );
  }

  void _toggleDowntime(LiveSession session, bool shouldResume) {
    if (shouldResume) {
      // End the last downtime interval
      if (session.downtimeIntervals.isNotEmpty) {
        final last = session.downtimeIntervals.last;
        last.end ??= ServerTimeService.nowUtc;
      }
      session.isRunning = true;
    } else {
      // Start a new downtime interval
      session.downtimeIntervals
          .add(DowntimeInterval(start: ServerTimeService.nowUtc));
      session.isRunning = false;
    }
    session.lastStateChange = ServerTimeService.nowUtc;
    session.save();

    // 📡 إرسال التحديث للسحابة ليعكس العطل على الديسكتوب
    SyncService.instance.pushToQueue(
      'live_sessions',
      session.toJson(),
      operation: 'upsert',
    );
  }
}
