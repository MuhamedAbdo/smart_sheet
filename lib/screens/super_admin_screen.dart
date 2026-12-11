import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:uuid/uuid.dart';

class SuperAdminScreen extends StatefulWidget {
  const SuperAdminScreen({super.key});

  @override
  State<SuperAdminScreen> createState() => _SuperAdminScreenState();
}

class _SuperAdminScreenState extends State<SuperAdminScreen> {
  final _formKey = GlobalKey<FormState>();
  final _factoryNameController = TextEditingController();
  final _adminEmailController = TextEditingController();
  final _adminPasswordController = TextEditingController();
  bool _isLoading = false;

  @override
  void dispose() {
    _factoryNameController.dispose();
    _adminEmailController.dispose();
    _adminPasswordController.dispose();
    super.dispose();
  }

  Future<void> _createNewFactory() async {
    if (_formKey.currentState!.validate()) {
      setState(() {
        _isLoading = true;
      });

      try {
        debugPrint('🔥 جاري إضافة المصنع في قاعدة البيانات...');

        final newFactoryId =
            'FAC-${const Uuid().v4().substring(0, 8).toUpperCase()}';

        await Supabase.instance.client.from('factories').insert({
          'factory_id': newFactoryId,
          'name': _factoryNameController.text.trim(),
          'manager_email': _adminEmailController.text.trim(),
          'status': 'active',
        });

        debugPrint('✅ تم إنشاء المصنع بنجاح!');
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
            content: Text(
                "تم إنشاء المصنع بنجاح. يمكن للمدير الآن تسجيل الدخول بحساب Google."),
            backgroundColor: Colors.green,
          ),
        );

        _factoryNameController.clear();
        _adminEmailController.clear();
      } catch (e) {
        debugPrint('❌ Error creating factory: $e');
        if (!mounted) return;
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Text("خطأ: $e"),
            backgroundColor: Colors.red,
          ),
        );
      } finally {
        if (mounted) {
          setState(() {
            _isLoading = false;
          });
        }
      }
    }
  }

  Future<void> _updateFactoryStatus(String factoryId, String newStatus) async {
    try {
      await Supabase.instance.client
          .from('factories')
          .update({'status': newStatus}).eq('factory_id', factoryId);

      if (!mounted) return;

      setState(() {}); // تحديث الشاشة فوراً

      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text(newStatus == 'active'
              ? "تمت استعادة المصنع بنجاح"
              : "تم إيقاف المصنع مؤقتاً"),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      debugPrint('Error updating status: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("حدث خطأ أثناء تحديث الحالة: $e"),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Future<void> _editFactoryManager(String factoryId, String factoryName, String currentEmail) async {
    final newEmailController = TextEditingController(text: currentEmail);

    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("تعديل مدير المصنع"),
        content: SizedBox(
          width: double.maxFinite,
          child: SingleChildScrollView(
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text("المصنع: $factoryName"),
                Text("كود المصنع: $factoryId"),
                const SizedBox(height: 12),
                const Text("البريد الإلكتروني الحالي:"),
                Text(currentEmail, style: const TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 12),
                const Text("البريد الإلكتروني الجديد:"),
                TextField(
                  controller: newEmailController,
                  decoration: const InputDecoration(
                    labelText: 'البريد الإلكتروني الجديد',
                    border: OutlineInputBorder(),
                    isDense: true,
                  ),
                  keyboardType: TextInputType.emailAddress,
                ),
                const SizedBox(height: 8),
                const Text(
                  "ملاحظة: سيتم تحديث البيانات لاستخدام الحساب الجديد. يمكنك إرسال كود الدخول للمدير الجديد لاحقاً.",
                  style: TextStyle(fontSize: 11, color: Colors.orange),
                ),
              ],
            ),
          ),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text("إلغاء"),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text("تأكيد التعديل"),
          ),
        ],
      ),
    );

    if (confirmed != true) return;

    final newEmail = newEmailController.text.trim();

    if (newEmail.isEmpty) {
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("يرجى إدخال البريد الإلكتروني الجديد"),
          backgroundColor: Colors.red,
        ),
      );
      return;
    }

    setState(() => _isLoading = true);

    try {
      debugPrint('🔥 SuperAdmin: بدء تعديل مدير المصنع | factoryId=$factoryId | oldEmail=$currentEmail | newEmail=$newEmail');

      // 1. تحديث جدول factories أولاً (هذا هو الأساس)
      debugPrint('📝 SuperAdmin: تحديث factories.manager_email: $currentEmail → $newEmail');
      final factoryUpdateResult = await Supabase.instance.client
          .from('factories')
          .update({'manager_email': newEmail})
          .eq('factory_id', factoryId)
          .select();
      debugPrint('✅ SuperAdmin: تم تحديث factories.manager_email بنجاح | الصفوف المتأثرة: ${factoryUpdateResult.length}');

      // 2. طرد المدير القديم - تحديث profile لإلغاء الصلاحيات والربط
      debugPrint('📝 SuperAdmin: البحث عن profile المدير القديم | email=$currentEmail | factoryId=$factoryId');
      final oldProfile = await Supabase.instance.client
          .from('profiles')
          .select('id, role, factory_id')
          .eq('email', currentEmail)
          .eq('factory_id', factoryId)
          .maybeSingle();

      if (oldProfile != null) {
        debugPrint('📝 SuperAdmin: العثور على profile المدير القديم | id=${oldProfile['id']} | role=${oldProfile['role']}');
        try {
          // إزالة الدور وإلغاء الربط - سيتم اكتشاف هذا التغيير عبر Realtime وطرد الجهاز
          final profileUpdateResult = await Supabase.instance.client
              .from('profiles')
              .update({
                'role': 'employee',
                'factory_id': null,
                'status': 'inactive',
              })
              .eq('id', oldProfile['id'])
              .select();
          debugPrint('✅ SuperAdmin: تم طرد المدير القديم: $currentEmail | الصفوف المتأثرة: ${profileUpdateResult.length}');
        } on PostgrestException catch (e) {
          debugPrint('❌ SuperAdmin: خطأ PostgrestException عند تحديث profile المدير القديم: $e | code=${e.code} | message=${e.message}');
          rethrow;
        }
      } else {
        debugPrint('⚠️ SuperAdmin: لم يتم العثور على profile للمدير القديم | email=$currentEmail | factoryId=$factoryId');
      }

      // 3. إضافة الدور للحساب الجديد
      debugPrint('📝 SuperAdmin: البحث عن profile المدير الجديد | email=$newEmail');
      final newProfile = await Supabase.instance.client
          .from('profiles')
          .select('id, role, factory_id')
          .eq('email', newEmail)
          .maybeSingle();

      if (newProfile != null) {
        debugPrint('📝 SuperAdmin: العثور على profile المدير الجديد الموجود | id=${newProfile['id']} | role=${newProfile['role']} | factory_id=${newProfile['factory_id']}');
        try {
          final newProfileUpdateResult = await Supabase.instance.client
              .from('profiles')
              .update({'role': 'admin', 'factory_id': factoryId, 'status': 'active'})
              .eq('id', newProfile['id'])
              .select();
          debugPrint('✅ SuperAdmin: تم تحديث profile المدير الجديد الموجود: $newEmail | الصفوف المتأثرة: ${newProfileUpdateResult.length}');
        } on PostgrestException catch (e) {
          debugPrint('❌ SuperAdmin: خطأ PostgrestException عند تحديث profile المدير الجديد: $e | code=${e.code} | message=${e.message}');
          rethrow;
        }
      } else {
        debugPrint('⚠️ SuperAdmin: لم يتم العثور على profile للمدير الجديد | email=$newEmail');
        // محاولة استخدام RPC function لإنشاء profile للمدير الجديد
        try {
          debugPrint('📝 SuperAdmin: محاولة استخدام RPC create_or_update_manager_profile');
          final rpcResult = await Supabase.instance.client.rpc(
            'create_or_update_manager_profile',
            params: {
              'p_email': newEmail,
              'p_factory_id': factoryId,
            },
          );
          debugPrint('✅ SuperAdmin: RPC create_or_update_manager_profile نتج عنه: $rpcResult');
        } catch (rpcErr) {
          debugPrint('⚠️ SuperAdmin: RPC create_or_update_manager_profile غير متاح أو فشل: $rpcErr');
          debugPrint('ℹ️ SuperAdmin: سيتم إنشاء profile للمدير الجديد تلقائياً عند أول تسجيل دخول عبر AuthService');
        }
      }

      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("تم تعديل مدير المصنع بنجاح. سيتم طرد المدير القديم تلقائياً."),
          backgroundColor: Colors.green,
        ),
      );

      setState(() {}); // تحديث الشاشة
    } on PostgrestException catch (e) {
      debugPrint('❌ SuperAdmin: خطأ PostgrestException في تعديل مدير المصنع: $e | code=${e.code} | message=${e.message} | details=${e.details}');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("خطأ في قاعدة البيانات: ${e.message}"),
          backgroundColor: Colors.red,
        ),
      );
    } catch (e) {
      debugPrint('❌ SuperAdmin: خطأ عام في تعديل مدير المصنع: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("حدث خطأ: $e"),
          backgroundColor: Colors.red,
        ),
      );
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _hardDeleteFactory(String factoryId) async {
    final confirm = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text("تأكيد الحذف النهائي"),
        content: const Text(
            "هل أنت متأكد من أنك تريد حذف هذا المصنع نهائياً؟ سيتم حذف جميع البيانات المرتبطة به ولا يمكن التراجع عن هذا الإجراء."),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text("إلغاء"),
          ),
          ElevatedButton(
            style: ElevatedButton.styleFrom(
                backgroundColor: Colors.red, foregroundColor: Colors.white),
            onPressed: () => Navigator.pop(context, true),
            child: const Text("حذف نهائي"),
          ),
        ],
      ),
    );

    if (confirm != true) return;

    try {
      await Supabase.instance.client
          .from('factories')
          .delete()
          .eq('factory_id', factoryId);

      if (!mounted) return;

      setState(() {}); // تحديث الشاشة فوراً

      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(
          content: Text("تم حذف المصنع نهائياً بنجاح"),
          backgroundColor: Colors.green,
        ),
      );
    } catch (e) {
      debugPrint('Error deleting factory: $e');
      if (!mounted) return;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Text("حدث خطأ أثناء الحذف: $e"),
          backgroundColor: Colors.red,
        ),
      );
    }
  }

  Widget _buildAddFactoryTab() {
    return Center(
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16.0),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 500),
          child: Card(
            elevation: 4,
            shape:
                RoundedRectangleBorder(borderRadius: BorderRadius.circular(12)),
            child: Padding(
              padding: const EdgeInsets.all(24.0),
              child: Form(
                key: _formKey,
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    Icon(Icons.admin_panel_settings,
                        size: 64, color: Colors.red[800]),
                    const SizedBox(height: 16),
                    const Text(
                      "إضافة مصنع جديد",
                      style:
                          TextStyle(fontSize: 20, fontWeight: FontWeight.bold),
                    ),
                    const SizedBox(height: 24),
                    TextFormField(
                      controller: _factoryNameController,
                      decoration: const InputDecoration(
                        labelText: "اسم المصنع",
                        prefixIcon: Icon(Icons.factory),
                        border: OutlineInputBorder(),
                      ),
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'الرجاء إدخال اسم المصنع';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 16),
                    TextFormField(
                      controller: _adminEmailController,
                      keyboardType: TextInputType.emailAddress,
                      decoration: const InputDecoration(
                        labelText: "البريد الإلكتروني لمدير المصنع",
                        prefixIcon: Icon(Icons.email),
                        border: OutlineInputBorder(),
                      ),
                      validator: (value) {
                        if (value == null || value.trim().isEmpty) {
                          return 'الرجاء إدخال البريد الإلكتروني';
                        }
                        if (!RegExp(r'^[\w-\.]+@([\w-]+\.)+[\w-]{2,4}$')
                            .hasMatch(value)) {
                          return 'الرجاء إدخال بريد إلكتروني صحيح';
                        }
                        return null;
                      },
                    ),
                    const SizedBox(height: 32),
                    SizedBox(
                      width: double.infinity,
                      height: 50,
                      child: ElevatedButton(
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.red[800],
                          foregroundColor: Colors.white,
                        ),
                        onPressed: _isLoading ? null : _createNewFactory,
                        child: _isLoading
                            ? const SizedBox(
                                height: 24,
                                width: 24,
                                child: CircularProgressIndicator(
                                  color: Colors.white,
                                  strokeWidth: 2,
                                ),
                              )
                            : const Text(
                                "إنشاء المصنع",
                                style: TextStyle(
                                    fontSize: 16, fontWeight: FontWeight.bold),
                              ),
                      ),
                    ),
                  ],
                ),
              ),
            ),
          ),
        ),
      ),
    );
  }

  Widget _buildActiveFactoriesTab() {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: Supabase.instance.client
          .from('factories')
          .stream(primaryKey: ['factory_id']),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          final errorStr = snapshot.error.toString();
          if (errorStr.contains('SocketException') ||
              errorStr.contains('Failed host lookup') ||
              errorStr.contains('RealtimeSubscribeException') ||
              errorStr.contains('ClientException') ||
              errorStr.contains('timeout')) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.wifi_off, size: 64, color: Colors.grey.shade400),
                  const SizedBox(height: 16),
                  const Text(
                    'لا يوجد اتصال بالإنترنت. يرجى التحقق من الشبكة.',
                    style: TextStyle(fontSize: 16, color: Colors.grey),
                  ),
                ],
              ),
            );
          }
          return Center(child: Text('حدث خطأ: ${snapshot.error}'));
        }

        final allFactories = snapshot.data ?? [];
        final factories =
            allFactories.where((f) => f['status'] == 'active').toList();

        if (factories.isEmpty) {
          return const Center(child: Text('لا توجد مصانع نشطة'));
        }

        return ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: factories.length,
          itemBuilder: (context, index) {
            final factory = factories[index];
            final factoryId = factory['factory_id']?.toString() ?? '';
            final factoryName = factory['name']?.toString() ?? 'بدون اسم';
            final managerEmail = factory['manager_email']?.toString() ?? '';

            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Colors.green,
                  child: Icon(Icons.factory, color: Colors.white),
                ),
                title: Text(factoryName),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('كود المصنع: $factoryId'),
                    const SizedBox(height: 2),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        managerEmail.trim().isEmpty
                            ? 'غير مسجل'
                            : managerEmail,
                        style: TextStyle(
                          fontSize: 13,
                          color: managerEmail.trim().isEmpty
                              ? Colors.grey
                              : Colors.blue[800],
                        ),
                      ),
                    ),
                  ],
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'تعديل المدير',
                      icon: const Icon(Icons.edit, color: Colors.blue),
                      onPressed: () => _editFactoryManager(factoryId, factoryName, managerEmail),
                    ),
                    IconButton(
                      tooltip: 'إيقاف/حذف مؤقت',
                      icon: const Icon(Icons.pause_circle_filled,
                          color: Colors.orange),
                      onPressed: () => _updateFactoryStatus(factoryId, 'suspended'),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  Widget _buildSuspendedFactoriesTab() {
    return StreamBuilder<List<Map<String, dynamic>>>(
      stream: Supabase.instance.client
          .from('factories')
          .stream(primaryKey: ['factory_id']),
      builder: (context, snapshot) {
        if (snapshot.connectionState == ConnectionState.waiting) {
          return const Center(child: CircularProgressIndicator());
        }
        if (snapshot.hasError) {
          final errorStr = snapshot.error.toString();
          if (errorStr.contains('SocketException') ||
              errorStr.contains('Failed host lookup') ||
              errorStr.contains('RealtimeSubscribeException') ||
              errorStr.contains('ClientException') ||
              errorStr.contains('timeout')) {
            return Center(
              child: Column(
                mainAxisAlignment: MainAxisAlignment.center,
                children: [
                  Icon(Icons.wifi_off, size: 64, color: Colors.grey.shade400),
                  const SizedBox(height: 16),
                  const Text(
                    'لا يوجد اتصال بالإنترنت. يرجى التحقق من الشبكة.',
                    style: TextStyle(fontSize: 16, color: Colors.grey),
                  ),
                ],
              ),
            );
          }
          return Center(child: Text('حدث خطأ: ${snapshot.error}'));
        }

        final allFactories = snapshot.data ?? [];
        final factories =
            allFactories.where((f) => f['status'] == 'suspended').toList();

        if (factories.isEmpty) {
          return const Center(child: Text('سلة المحذوفات فارغة'));
        }

        return ListView.builder(
          padding: const EdgeInsets.all(16),
          itemCount: factories.length,
          itemBuilder: (context, index) {
            final factory = factories[index];
            final factoryId = factory['factory_id']?.toString() ?? '';
            final factoryName = factory['name']?.toString() ?? 'بدون اسم';
            final managerEmail = factory['manager_email']?.toString() ?? '';

            return Card(
              margin: const EdgeInsets.only(bottom: 8),
              child: ListTile(
                leading: const CircleAvatar(
                  backgroundColor: Colors.grey,
                  child: Icon(Icons.delete_outline, color: Colors.white),
                ),
                title: Text(factoryName),
                subtitle: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text('كود المصنع: $factoryId'),
                    const SizedBox(height: 2),
                    Directionality(
                      textDirection: TextDirection.ltr,
                      child: Text(
                        managerEmail.trim().isEmpty
                            ? 'غير مسجل'
                            : managerEmail,
                        style: TextStyle(
                          fontSize: 13,
                          color: managerEmail.trim().isEmpty
                              ? Colors.grey
                              : Colors.blue[800],
                        ),
                      ),
                    ),
                  ],
                ),
                trailing: Row(
                  mainAxisSize: MainAxisSize.min,
                  children: [
                    IconButton(
                      tooltip: 'استعادة',
                      icon: const Icon(Icons.restore, color: Colors.green),
                      onPressed: () =>
                          _updateFactoryStatus(factoryId, 'active'),
                    ),
                    IconButton(
                      tooltip: 'حذف نهائي',
                      icon: const Icon(Icons.delete_forever, color: Colors.red),
                      onPressed: () => _hardDeleteFactory(factoryId),
                    ),
                  ],
                ),
              ),
            );
          },
        );
      },
    );
  }

  @override
  Widget build(BuildContext context) {
    return DefaultTabController(
      length: 3,
      child: Scaffold(
        appBar: AppBar(
          backgroundColor: Colors.red[800],
          foregroundColor: Colors.white,
          title: const Text("لوحة تحكم النظام (Super Admin)"),
          bottom: const TabBar(
            labelColor: Colors.white,
            unselectedLabelColor: Colors.white70,
            indicatorColor: Colors.white,
            tabs: [
              Tab(icon: Icon(Icons.add_business), text: "إضافة مصنع"),
              Tab(icon: Icon(Icons.factory), text: "المصانع النشطة"),
              Tab(icon: Icon(Icons.delete_outline), text: "سلة المحذوفات"),
            ],
          ),
        ),
        body: TabBarView(
          children: [
            _buildAddFactoryTab(),
            _buildActiveFactoriesTab(),
            _buildSuspendedFactoriesTab(),
          ],
        ),
      ),
    );
  }
}
