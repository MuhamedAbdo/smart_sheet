import 'dart:io';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:smart_sheet/utils/ui_utils.dart';

enum ContactSaveMode {
  insertNew,
  insertOrEdit,
}

/// خدمة مساعدة لإضافة أرقام هواتف العمال إلى سجل الهاتف على أندرويد.
class PhoneContactsService {
  static const MethodChannel _channel =
      MethodChannel('com.smart_sheet/app_control');

  /// يفتح تطبيق جهات الاتصال بالبيانات الممررة لحفظ جهة اتصال جديدة أو تعديل موجودة.
  static Future<bool> openAddContact({
    required String name,
    required String phone,
    String? secondaryPhone,
    String? email,
    ContactSaveMode mode = ContactSaveMode.insertNew,
  }) async {
    final cleanPhone = phone.trim();
    if (cleanPhone.isEmpty) {
      UIUtils.showInfoSnackBar(
        message: 'أدخل رقم الهاتف أولاً',
        backgroundColor: Colors.orange,
        icon: Icons.phone_disabled,
      );
      return false;
    }

    if (kIsWeb || !Platform.isAndroid) {
      UIUtils.showInfoSnackBar(
        message: 'إضافة الرقم لسجل الهاتف متاحة على أجهزة أندرويد فقط',
        backgroundColor: Colors.orange,
        icon: Icons.info_outline,
      );
      return false;
    }

    try {
      final cleanSecondary = (secondaryPhone ?? '').trim();
      final result = await _channel.invokeMethod<bool>('addContactToPhone', {
        'name': name.trim(),
        'phone': cleanPhone,
        'secondaryPhone':
            cleanSecondary == cleanPhone ? '' : cleanSecondary,
        'email': (email ?? '').trim(),
        'mode': mode == ContactSaveMode.insertOrEdit ? 'insertOrEdit' : 'insert',
      });
      return result == true;
    } on PlatformException catch (e) {
      debugPrint('❌ [PhoneContactsService] PlatformException: $e');
      final message = e.code == 'NO_CONTACTS_APP'
          ? 'لم يتم العثور على تطبيق جهات اتصال على الجهاز'
          : 'تعذر فتح سجل الهاتف لإضافة الرقم';
      UIUtils.showInfoSnackBar(
        message: message,
        backgroundColor: Colors.redAccent,
        icon: Icons.error_outline,
      );
      return false;
    } catch (e) {
      debugPrint('❌ [PhoneContactsService] Error: $e');
      UIUtils.showInfoSnackBar(
        message: 'تعذر فتح سجل الهاتف',
        backgroundColor: Colors.redAccent,
        icon: Icons.error_outline,
      );
      return false;
    }
  }

  /// يعرض نافذة سفلية لاختيار إنشاء جهة اتصال جديدة أو الإضافة لجهة اتصال موجودة.
  static Future<void> showAddToContactsSheet(
    BuildContext context, {
    required String name,
    required String phone,
    String? secondaryPhone,
    String? email,
  }) async {
    final cleanPhone = phone.trim();
    if (cleanPhone.isEmpty) {
      UIUtils.showInfoSnackBar(
        message: 'أدخل رقم الهاتف أولاً',
        backgroundColor: Colors.orange,
        icon: Icons.phone_disabled,
      );
      return;
    }

    if (kIsWeb || !Platform.isAndroid) {
      UIUtils.showInfoSnackBar(
        message: 'إضافة الرقم لسجل الهاتف متاحة على أجهزة أندرويد فقط',
        backgroundColor: Colors.orange,
        icon: Icons.info_outline,
      );
      return;
    }

    final cleanName = name.trim();
    final cleanSecondary = (secondaryPhone ?? '').trim();
    final hasTwoPhones =
        cleanSecondary.isNotEmpty && cleanSecondary != cleanPhone;

    await showModalBottomSheet<void>(
      context: context,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.vertical(top: Radius.circular(20)),
      ),
      builder: (sheetCtx) {
        return Directionality(
          textDirection: TextDirection.rtl,
          child: SafeArea(
            child: Padding(
              padding: const EdgeInsets.symmetric(vertical: 12),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Container(
                    width: 40,
                    height: 4,
                    margin: const EdgeInsets.only(bottom: 12),
                    decoration: BoxDecoration(
                      color: Colors.grey.withValues(alpha: 0.4),
                      borderRadius: BorderRadius.circular(2),
                    ),
                  ),
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Column(
                      children: [
                        const Text(
                          'إضافة إلى سجل الهاتف',
                          style: TextStyle(
                            fontSize: 16,
                            fontWeight: FontWeight.bold,
                          ),
                        ),
                        const SizedBox(height: 6),
                        if (cleanName.isNotEmpty)
                          Row(
                            mainAxisSize: MainAxisSize.min,
                            children: [
                              Flexible(
                                child: Text(
                                  cleanName,
                                  overflow: TextOverflow.ellipsis,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Theme.of(sheetCtx)
                                        .textTheme
                                        .bodySmall
                                        ?.color,
                                  ),
                                ),
                              ),
                              Text(
                                ' • ',
                                style: TextStyle(
                                  fontSize: 13,
                                  color: Theme.of(sheetCtx)
                                      .textTheme
                                      .bodySmall
                                      ?.color,
                                ),
                              ),
                              Directionality(
                                textDirection: TextDirection.ltr,
                                child: Text(
                                  cleanPhone,
                                  style: TextStyle(
                                    fontSize: 13,
                                    color: Theme.of(sheetCtx)
                                        .textTheme
                                        .bodySmall
                                        ?.color,
                                  ),
                                ),
                              ),
                            ],
                          )
                        else
                          Directionality(
                            textDirection: TextDirection.ltr,
                            child: Text(
                              cleanPhone,
                              style: TextStyle(
                                fontSize: 13,
                                color: Theme.of(sheetCtx)
                                    .textTheme
                                    .bodySmall
                                    ?.color,
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  const SizedBox(height: 12),
                  const Divider(height: 1),
                  ListTile(
                    leading: const CircleAvatar(
                      backgroundColor: Color(0x1A2E7D32),
                      child: Icon(Icons.person_add_alt_1, color: Colors.green),
                    ),
                    title: const Text(
                      'إنشاء جهة اتصال جديدة',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      hasTwoPhones
                          ? 'حفظ الاسم والرقمين معاً كجهة اتصال جديدة'
                          : 'فتح شاشة إضافة جهة اتصال بالاسم والرقم',
                    ),
                    onTap: () async {
                      Navigator.pop(sheetCtx);
                      await openAddContact(
                        name: cleanName,
                        phone: cleanPhone,
                        secondaryPhone: cleanSecondary,
                        email: email,
                        mode: ContactSaveMode.insertNew,
                      );
                    },
                  ),
                  ListTile(
                    leading: const CircleAvatar(
                      backgroundColor: Color(0x1A1565C0),
                      child:
                          Icon(Icons.contact_phone_outlined, color: Colors.blue),
                    ),
                    title: const Text(
                      'إضافة إلى جهة اتصال موجودة',
                      style: TextStyle(fontWeight: FontWeight.w600),
                    ),
                    subtitle: Text(
                      'اختيار جهة اتصال مسجلة وإضافة الرقم (\u200E$cleanPhone) إليها',
                    ),
                    onTap: () async {
                      Navigator.pop(sheetCtx);
                      await openAddContact(
                        name: cleanName,
                        phone: cleanPhone,
                        email: email,
                        mode: ContactSaveMode.insertOrEdit,
                      );
                    },
                  ),
                ],
              ),
            ),
          ),
        );
      },
    );
  }
}
