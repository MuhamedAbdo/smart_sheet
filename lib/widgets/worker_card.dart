import 'package:flutter/material.dart';

import '../../models/worker_model.dart';
import 'package:smart_sheet/widgets/smart_sheet_card.dart';

class WorkerCard extends StatefulWidget {
  final Worker worker;
  final VoidCallback? onEdit;
  final VoidCallback? onDelete;
  final VoidCallback? onTerminate;
  final VoidCallback? onReinstate;
  final VoidCallback? onTransfer;
  final VoidCallback? onEditTerminatedAt;
  final VoidCallback onTap;
  final bool isTerminatedSection;

  const WorkerCard({
    super.key,
    required this.worker,
    required this.onEdit,
    required this.onDelete,
    this.onTerminate,
    this.onReinstate,
    this.onTransfer,
    this.onEditTerminatedAt,
    required this.onTap,
    this.isTerminatedSection = false,
  });

  @override
  State<WorkerCard> createState() => _WorkerCardState();
}

class _WorkerCardState extends State<WorkerCard> {
  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final textTheme = theme.textTheme;
    final colorScheme = theme.colorScheme;

    return SmartSheetCard(
      margin: const EdgeInsets.symmetric(vertical: 8, horizontal: 16),
      padding: const EdgeInsets.all(16),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Icon(
                Icons.person,
                color: colorScheme.primary,
                size: 24,
              ),
              const SizedBox(width: 10),
              Expanded(
                child: Text(
                  "👤 ${widget.worker.name}",
                  style: TextStyle(
                    fontSize: 17,
                    fontWeight: FontWeight.bold,
                    color: colorScheme.primary,
                  ),
                ),
              ),
              _buildStatusDot(),
              if (widget.worker.isTerminated) ...[
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                  decoration: BoxDecoration(
                    color: Colors.red.withValues(alpha: 0.2),
                    borderRadius: BorderRadius.circular(12),
                    border: Border.all(color: Colors.red.withValues(alpha: 0.5)),
                  ),
                  child: const Text(
                    'منتهية الخدمة',
                    style: TextStyle(
                      fontSize: 11,
                      fontWeight: FontWeight.bold,
                      color: Colors.red,
                    ),
                  ),
                ),
              ],
            ],
          ),
          _buildInfoRow(
            'الوظيفة:',
            widget.worker.job,
            labelColor: textTheme.bodyMedium?.color?.withValues(alpha: 0.8),
            textColor: textTheme.bodyMedium?.color,
          ),
          const SizedBox(height: 5),
          _buildInfoRow(
            'القسم:',
            _getDepartmentArabicName(widget.worker.department),
            labelColor: textTheme.bodyMedium?.color?.withValues(alpha: 0.8),
            textColor: colorScheme.secondary,
          ),
          // إظهار تفاصيل الإنهاء في قسم المنتهية خدمتهم
          if (widget.isTerminatedSection && widget.worker.isTerminated) ...[
            const SizedBox(height: 5),
            _buildInfoRow(
              'تاريخ الإنهاء:',
              widget.worker.terminatedAt != null
                  ? '${widget.worker.terminatedAt!.day}/${widget.worker.terminatedAt!.month}/${widget.worker.terminatedAt!.year}'
                  : '—',
              labelColor: textTheme.bodyMedium?.color?.withValues(alpha: 0.8),
              textColor: Colors.red.shade700,
            ),
            const SizedBox(height: 5),
            _buildInfoRow(
              'السبب:',
              widget.worker.terminatedReason?.isNotEmpty == true
                  ? widget.worker.terminatedReason!
                  : '—',
              labelColor: textTheme.bodyMedium?.color?.withValues(alpha: 0.8),
              textColor: Colors.red.shade700,
            ),
            const SizedBox(height: 5),
            _buildInfoRow(
              'بواسطة:',
              widget.worker.terminatedBy?.isNotEmpty == true
                  ? widget.worker.terminatedBy!
                  : '—',
              labelColor: textTheme.bodyMedium?.color?.withValues(alpha: 0.8),
              textColor: Colors.red.shade700,
            ),
          ],
           const SizedBox(height: 10),
           Row(
             children: [
               Expanded(
                 child: OutlinedButton.icon(
                   onPressed: widget.onTap,
                   icon: Icon(Icons.list_alt,
                       size: 18, color: colorScheme.primary),
                   label: Text('التفاصيل',
                       maxLines: 1,
                       overflow: TextOverflow.ellipsis,
                       style: TextStyle(color: colorScheme.primary)),
                   style: OutlinedButton.styleFrom(
                       padding: const EdgeInsets.symmetric(vertical: 12)),
                 ),
               ),
               if (widget.onEdit != null) ...[
                 const SizedBox(width: 12),
                 Expanded(
                   child: OutlinedButton.icon(
                     onPressed: widget.onEdit,
                     icon:
                         Icon(Icons.edit, size: 18, color: colorScheme.primary),
                     label: Text('تعديل',
                         maxLines: 1,
                         overflow: TextOverflow.ellipsis,
                         style: TextStyle(color: colorScheme.primary)),
                     style: OutlinedButton.styleFrom(
                         padding: const EdgeInsets.symmetric(vertical: 12)),
                   ),
                 ),
               ],
               if (widget.onDelete != null) ...[
                 const SizedBox(width: 12),
                 Expanded(
                   child: ElevatedButton.icon(
                     onPressed: widget.onDelete,
                     icon:
                         const Icon(Icons.delete, size: 18, color: Colors.white),
                     label: const Text('حذف',
                         maxLines: 1,
                         overflow: TextOverflow.ellipsis,
                         style: TextStyle(color: Colors.white)),
                     style: ElevatedButton.styleFrom(
                       backgroundColor: Colors.red,
                       padding: const EdgeInsets.symmetric(vertical: 12),
                     ),
                   ),
                 ),
               ],
                if (widget.onTerminate != null ||
                    widget.onReinstate != null ||
                    widget.onTransfer != null) ...[
                  const SizedBox(width: 12),
                  PopupMenuButton<String>(
                    icon: Icon(Icons.more_vert, color: colorScheme.primary),
                    tooltip: 'إجراءات العامل',
                    onSelected: (value) {
                      if (value == 'terminate') widget.onTerminate?.call();
                      if (value == 'reinstate') widget.onReinstate?.call();
                      if (value == 'transfer') widget.onTransfer?.call();
                      if (value == 'edit_terminated_at') {
                        widget.onEditTerminatedAt?.call();
                      }
                    },
                    itemBuilder: (context) => [
                      // للعاملين النشطين: إنهاء خدمة + نقل قسم
                      if (!widget.worker.isTerminated) ...[
                        if (widget.onTerminate != null)
                          const PopupMenuItem<String>(
                            value: 'terminate',
                            child: Row(
                              children: [
                                Icon(Icons.cancel_schedule_send,
                                    size: 18, color: Colors.red),
                                SizedBox(width: 8),
                                Text('إنهاء خدمة',
                                    style: TextStyle(color: Colors.red)),
                              ],
                            ),
                          ),
                        if (widget.onTransfer != null)
                          const PopupMenuItem<String>(
                            value: 'transfer',
                            child: Row(
                              children: [
                                Icon(Icons.swap_horiz, size: 18, color: Colors.blue),
                                SizedBox(width: 8),
                                Text('نقل قسم',
                                    style: TextStyle(color: Colors.blue)),
                              ],
                            ),
                          ),
                      ],
                      // للمنتهية خدمتهم: إعادة تعيين فقط (مع اختيار القسم داخلياً)
                      if (widget.worker.isTerminated && widget.onReinstate != null)
                        const PopupMenuItem<String>(
                          value: 'reinstate',
                          child: Row(
                            children: [
                              Icon(Icons.restore, size: 18, color: Colors.green),
                              SizedBox(width: 8),
                              Text('إعادة تعيين',
                                  style: TextStyle(color: Colors.green)),
                            ],
                          ),
                        ),
                      if (widget.worker.isTerminated &&
                          widget.onEditTerminatedAt != null)
                        const PopupMenuItem<String>(
                          value: 'edit_terminated_at',
                          child: Row(
                            children: [
                              Icon(Icons.edit_calendar,
                                  size: 18, color: Colors.orange),
                              SizedBox(width: 8),
                              Text('تعديل تاريخ الإنهاء',
                                  style: TextStyle(color: Colors.orange)),
                            ],
                          ),
                        ),
                    ],
                  ),
                ],
             ],
           ),
        ],
      ),
    );
  }

  Widget _buildInfoRow(
    String label,
    String value, {
    Color? labelColor,
    Color? valueColor,
    Color? textColor,
    bool showCopyHint = false,
    TextDirection? textDirection,
  }) {
    return Padding(
      padding: const EdgeInsets.only(bottom: 5),
      child: Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          SizedBox(
            width: 100,
            child: Text(
              label,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w600,
                color: labelColor,
              ),
            ),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              value,
              textDirection: textDirection,
              textAlign:
                  textDirection == TextDirection.ltr ? TextAlign.right : null,
              style: TextStyle(
                fontSize: 14,
                fontWeight: FontWeight.w500,
                color: valueColor ?? textColor,
              ),
            ),
          ),
          if (showCopyHint)
            const Padding(
              padding: EdgeInsets.only(left: 8.0),
              child: Icon(Icons.copy, size: 14, color: Colors.grey),
            ),
        ],
      ),
    );
  }

  Widget _buildStatusDot() {
    final isOut = widget.worker.isOut;
    return Tooltip(
      message: isOut ? 'خارج العمل' : 'متواجد',
      child: Container(
        width: 12,
        height: 12,
        decoration: BoxDecoration(
          color: isOut ? Colors.orange : Colors.green,
          shape: BoxShape.circle,
          boxShadow: [
            BoxShadow(
              color:
                  (isOut ? Colors.orange : Colors.green).withValues(alpha: 0.4),
              blurRadius: 4,
              spreadRadius: 1,
            ),
          ],
        ),
      ),
    );
  }

  String _getDepartmentArabicName(String dept) {
    switch (dept) {
      case 'flexo':
        return '🖨️ قسم الفلكسو';
      case 'die_cutting':
        return '✂️ قسم التكسير';
      case 'staples':
        return '📌 قسم الدبوس والتعبئة';
      case 'production_line':
        return '⚙️ خط الإنتاج';
      case 'general_mgmt':
        return '🏢 الإدارة العامة';
      case 'technical_support':
        return '🔧 الدعم الفني';
      case 'quality_control':
        return '🔬 مراقبة الجودة';
      case 'accounting':
        return '💰 الحسابات والمالية';
      case 'stores':
        return '📦 المخازن';
      case 'sales':
        return '🤝 المبيعات';
      case 'secretariat':
        return '📋 السكرتارية';
      case 'maintenance':
        return '🛠️ قسم الصيانة';
      case 'hr':
        return '👥 قسم الموارد البشرية (HR)';
      case 'silicates':
        return '🧪 السليكات';
      default:
        // قسم مخصص أُضيف عبر Inline Add — نُظهر اسمه مباشرةً
        return dept.isNotEmpty ? '🏭 $dept' : '❓ غير محدد';
    }
  }
}
