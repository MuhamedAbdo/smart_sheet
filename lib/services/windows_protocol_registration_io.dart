import 'package:win32_registry/win32_registry.dart';

/// Registers the `smartsheet://` URL protocol in HKCU\Software\Classes.
Future<void> registerSmartSheetUrlProtocol(String command) async {
  final software = Registry.currentUser.createKey('Software');
  final classes = software.createKey('Classes');
  final protocol = classes.createKey('smartsheet');
  final shell = protocol.createKey('shell');
  final open = shell.createKey('open');
  final commandKey = open.createKey('command');

  try {
    protocol.createValue(
        const RegistryValue.string('', 'URL:SmartSheet Protocol'));
    protocol.createValue(const RegistryValue.string('URL Protocol', ''));
    commandKey.createValue(RegistryValue.string('', command));
  } finally {
    commandKey.close();
    open.close();
    shell.close();
    protocol.close();
    classes.close();
    software.close();
  }
}
