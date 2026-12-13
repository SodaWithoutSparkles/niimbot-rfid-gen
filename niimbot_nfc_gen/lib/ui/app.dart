import 'package:flutter/material.dart';
import 'package:flutter_localizations/flutter_localizations.dart';

import '../core/l10n.dart';
import 'write/write_controller.dart';
import 'write/write_page.dart';

class NfcWriterApp extends StatelessWidget {
  const NfcWriterApp({super.key, this.controller});

  /// Injectable so tests can drive the same controller the screen uses.
  final WriteController? controller;

  @override
  Widget build(BuildContext context) {
    return ListenableBuilder(
      listenable: appLanguage,
      builder: (context, _) => MaterialApp(
        title: 'NIIMBOT NFC Writer',
        locale: appLanguage.isChinese ? const Locale('zh') : const Locale('en'),
        localizationsDelegates: const [
          GlobalMaterialLocalizations.delegate,
          GlobalWidgetsLocalizations.delegate,
          GlobalCupertinoLocalizations.delegate,
        ],
        supportedLocales: const [Locale('en'), Locale('zh')],
        debugShowCheckedModeBanner: false,
        theme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF1E88E5),
            brightness: Brightness.light,
          ),
          useMaterial3: true,
        ),
        darkTheme: ThemeData(
          colorScheme: ColorScheme.fromSeed(
            seedColor: const Color(0xFF1E88E5),
            brightness: Brightness.dark,
          ),
          useMaterial3: true,
        ),
        home: WritePage(controller: controller),
      ),
    );
  }
}
