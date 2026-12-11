import 'package:flutter_test/flutter_test.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:flutter/foundation.dart';

void main() {
  final supabase = SupabaseClient(
    'https://lbvaezdeaisukxqwwrmk.supabase.co',
    'sb_publishable_Twjk68loXnXuJIJKy1MkNQ_KdP1iKnQ',
  );

  group('Supabase Database Comprehensive Test', () {
    test('Check factories table', () async {
      try {
        debugPrint('=== Checking factories table ===');
        final res = await supabase.from('factories').select();
        debugPrint('Total factories: ${res.length}');
        for (var f in res) {
          debugPrint('Factory: ${f['name']} (ID: ${f['id']}, Code: ${f['factory_code']})');
        }
      } catch (e) {
        debugPrint('Error in factories: $e');
      }
    });

    test('Check profiles table', () async {
      try {
        debugPrint('=== Checking profiles table ===');
        final res = await supabase.from('profiles').select().limit(10);
        debugPrint('Total profiles (sample): ${res.length}');
        for (var p in res) {
          debugPrint('Profile: ${p['email']} (Factory ID: ${p['factory_id']}, Role: ${p['role']})');
        }
      } catch (e) {
        debugPrint('Error in profiles: $e');
      }
    });

    test('Check worker_department_transfers table', () async {
      try {
        debugPrint('=== Checking worker_department_transfers table ===');
        final res = await supabase.from('worker_department_transfers').select();
        debugPrint('Total transfers: ${res.length}');
      } catch (e) {
        debugPrint('Error in worker_department_transfers: $e');
      }
    });

    test('Check color_vault_items table', () async {
      try {
        debugPrint('=== Checking color_vault_items table ===');
        final res = await supabase.from('color_vault_items').select();
        debugPrint('Total color vault items: ${res.length}');
      } catch (e) {
        debugPrint('Error in color_vault_items: $e');
      }
    });

    test('Check color_vault_versions table', () async {
      try {
        debugPrint('=== Checking color_vault_versions table ===');
        final res = await supabase.from('color_vault_versions').select();
        debugPrint('Total color vault versions: ${res.length}');
      } catch (e) {
        debugPrint('Error in color_vault_versions: $e');
      }
    });

    test('Check flexo_production_reports table', () async {
      try {
        debugPrint('=== Checking flexo_production_reports table ===');
        final res = await supabase.from('flexo_production_reports').select();
        debugPrint('Total flexo production reports: ${res.length}');
        if (res.isNotEmpty) {
          debugPrint('Sample: ${res.first}');
        }
      } catch (e) {
        debugPrint('Error in flexo_production_reports: $e');
      }
    });

    test('Check item_edit_history table', () async {
      try {
        debugPrint('=== Checking item_edit_history table ===');
        final res = await supabase.from('item_edit_history').select();
        debugPrint('Total item edit history records: ${res.length}');
      } catch (e) {
        debugPrint('Error in item_edit_history: $e');
      }
    });

    test('Check pairing_codes table', () async {
      try {
        debugPrint('=== Checking pairing_codes table ===');
        final res = await supabase.from('pairing_codes').select();
        debugPrint('Total pairing codes: ${res.length}');
      } catch (e) {
        debugPrint('Error in pairing_codes: $e');
      }
    });
  });
}
