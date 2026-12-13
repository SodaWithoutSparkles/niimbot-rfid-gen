import 'package:flutter/foundation.dart';
import 'package:shared_preferences/shared_preferences.dart';

enum AppLocale { english, chinese }

class AppLanguage extends ChangeNotifier {
  static const _preferenceKey = 'app_locale';

  AppLocale locale = AppLocale.english;

  bool get isChinese => locale == AppLocale.chinese;

  /// Restores the last explicit choice. Missing or unknown values keep the
  /// original English default.
  Future<void> load() async {
    final preferences = await SharedPreferences.getInstance();
    locale = preferences.getString(_preferenceKey) == 'zh'
        ? AppLocale.chinese
        : AppLocale.english;
  }

  Future<void> toggle() async {
    locale = isChinese ? AppLocale.english : AppLocale.chinese;
    notifyListeners();
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(_preferenceKey, isChinese ? 'zh' : 'en');
  }
}

final AppLanguage appLanguage = AppLanguage();

String tr(String english, String chinese) =>
    appLanguage.isChinese ? chinese : english;

String trTagType(String label) => switch (label) {
  'NTAG215 · experimental' => tr(label, 'NTAG215 · 实验性支持'),
  _ => label,
};
