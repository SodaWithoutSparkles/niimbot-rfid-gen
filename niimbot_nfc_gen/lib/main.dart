import 'package:flutter/material.dart';

import 'core/l10n.dart';
import 'core/log.dart';
import 'ui/app.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await appLanguage.load();
  log.i('NIIMBOT NFC Writer starting');
  runApp(const NfcWriterApp());
}
