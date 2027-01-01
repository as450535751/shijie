import 'dart:ui';

import 'app_language_en.dart';

const appLanguages = {'system': '跟随系统', 'zh': '简体中文', 'en': 'English'};

final _placeholder = RegExp(r'\{(\d+)\}');

var _setting = 'zh';
var _english = false;

String get languageSetting => _setting;
bool get englishActive => _english;

Locale get appLocale =>
    _english ? const Locale('en', 'US') : const Locale('zh', 'CN');

bool applyLanguage(String setting) {
  _setting = appLanguages.containsKey(setting) ? setting : 'zh';
  final english = switch (_setting) {
    'en' => true,
    'zh' => false,
    _ => PlatformDispatcher.instance.locale.languageCode != 'zh',
  };
  if (english == _english) return false;
  _english = english;
  return true;
}

String tr(String text, [List<Object?> args = const []]) {
  final template = _english ? englishTexts[text] ?? text : text;
  if (args.isEmpty) return template;
  return template.replaceAllMapped(_placeholder, (match) {
    final index = int.parse(match.group(1)!);
    return index < args.length ? '${args[index]}' : match.group(0)!;
  });
}

String trNativeError(String message) {
  if (!_english || !message.contains('HLS')) return message;
  const separator = '播放列表失败：';
  final split = message.indexOf(separator);
  if (split > 2 && message.startsWith('获取')) {
    final reason = englishTexts[message.substring(split + separator.length)];
    if (reason != null) {
      return tr('获取{0}播放列表失败：{1}', [message.substring(2, split), reason]);
    }
  }
  return tr(message);
}
