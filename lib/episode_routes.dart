import 'app_language.dart';
import 'models.dart';

/// 从分集标题里拆出线路：`<线路名> · <集名>`。
/// 分隔符是空格 + U+00B7 + 空格，和模块侧约定一致。

typedef RouteEntry = ({Episode episode, int index, String label});
typedef EpisodeRoute = ({String name, List<RouteEntry> entries});
typedef EpisodeScope = ({
  List<EpisodeRoute> routes,
  String routeName,
  List<RouteEntry> entries,
  int groupCount,
  int group,
});

final _numericTitlePattern = RegExp(
  r'^(?:第|ep(?:isode)?\.?|e)?\s*([0-9０-９]+|[零〇一二两兩三四五六七八九十百千]+|[⓪①-⑳㉑-㉟㊱-㊿])\s*[集章话話回期节節]?$',
  caseSensitive: false,
);
const _episodeDigits = r'[0-9０-９]+|[零〇一二两兩三四五六七八九十百千]+';
const _circledEpisodeDigits = r'[⓪①-⑳㉑-㉟㊱-㊿]';
final _episodeTitlePrefix = RegExp(
  '^(?:(?:第\\s*)?($_episodeDigits|$_circledEpisodeDigits)\\s*[集章话話回期节節]|'
  '((?:ep(?:isode)?\\.?|e)\\s*[0-9０-９]+|$_circledEpisodeDigits)|'
  '([0-9０-９]+)(?=\\s*[:：.．·、—–-]))'
  r'(?:\s+|[:：.．·、—–-]\s*)(?=\S)',
  caseSensitive: false,
);
final _chineseUnitPattern = RegExp(
  r'^(?:[一二两兩三四五六七八九]千)?(?:[一二两兩三四五六七八九]百)?(?:(?:[零〇]?[一二两兩三四五六七八九])?十)?(?:[零〇]?[一二两兩三四五六七八九])?$',
);
final _fullWidthDigits = RegExp(r'[０-９]');
final _routeNamePattern = RegExp(
  r'^(?:(?:播放)?(?:线路|線路|路线|路線)|播放源|精品|蓝光|藍光|超清|高清|备用|備用)(?:\s*[0-9０-９a-zA-Z一二两兩三四五六七八九十甲乙丙丁]+)?$',
);
final _sectionTitlePattern = RegExp(
  r'^(?:第\s*)?[0-9０-９零〇一二两兩三四五六七八九十百千]+\s*[季部卷篇]$|^(?:season|part|volume)\s*\d+$',
  caseSensitive: false,
);
const _routeSeparator = ' · ';

const _chineseDigits = {
  '零': 0,
  '〇': 0,
  '一': 1,
  '二': 2,
  '两': 2,
  '兩': 2,
  '三': 3,
  '四': 4,
  '五': 5,
  '六': 6,
  '七': 7,
  '八': 8,
  '九': 9,
};
const _chineseUnits = {'十': 10, '百': 100, '千': 1000};

int? chineseNumberValue(String raw) {
  final text = raw.trim();
  if (text.isEmpty) return null;
  final digits = text.split('');
  if (digits.every(_chineseDigits.containsKey)) {
    return int.tryParse(digits.map((digit) => _chineseDigits[digit]).join());
  }
  if (!_chineseUnitPattern.hasMatch(text)) return null;
  var total = 0;
  int? digit;
  for (final char in digits) {
    final unit = _chineseUnits[char];
    if (unit == null) {
      digit = _chineseDigits[char];
    } else {
      total += (digit ?? 1) * unit;
      digit = null;
    }
  }
  return total + (digit ?? 0);
}

int? _episodeNumber(String title) {
  final text = _numericTitlePattern.firstMatch(title)?.group(1);
  if (text == null) return null;
  if (text == '⓪') return 0;
  if (text.length == 1) {
    final code = text.codeUnitAt(0);
    if (code >= 0x2460 && code <= 0x2473) return code - 0x2460 + 1;
    if (code >= 0x3251 && code <= 0x325f) return code - 0x3251 + 21;
    if (code >= 0x32b1 && code <= 0x32bf) return code - 0x32b1 + 36;
  }
  final decimal = text.replaceAllMapped(
    _fullWidthDigits,
    (match) => String.fromCharCode(match[0]!.codeUnitAt(0) - 0xfee0),
  );
  return int.tryParse(decimal) ?? chineseNumberValue(text);
}

(String, String)? _splitRouteTitle(String title) {
  final sep = title.indexOf(_routeSeparator);
  if (sep <= 0) return null;
  final route = title.substring(0, sep).trim();
  final label = title.substring(sep + _routeSeparator.length).trim();
  if (route.isEmpty ||
      label.isEmpty ||
      _episodeNumber(route) != null ||
      _numberedEpisodePrefix(route) != null ||
      _sectionTitlePattern.hasMatch(route)) {
    return null;
  }
  return (route, label);
}

bool isDescriptiveEpisodeLabel(String rawLabel, int number) {
  final label = rawLabel.trim();
  return label.isNotEmpty && _episodeNumber(label) != number;
}

int? _numberedEpisodePrefix(String label) {
  final match = _episodeTitlePrefix.firstMatch(label);
  if (match == null) return null;
  final remainder = label.substring(match.end).trimLeft();
  if (match[3] != null && RegExp(r'^[-–—.．]?[0-9０-９]').hasMatch(remainder)) {
    return null;
  }
  return _episodeNumber(match[1] ?? match[2] ?? match[3]!);
}

bool episodeNeedsWideCell(String rawLabel, int number) {
  final label = rawLabel.trim();
  return isDescriptiveEpisodeLabel(label, number) &&
      _numberedEpisodePrefix(label) != number;
}

String episodeLabelWithoutRoute(String rawLabel, int number) {
  if (_splitRouteTitle(rawLabel) case (final route, final label)
      when _routeNamePattern.hasMatch(route) &&
          (_episodeNumber(label) == number ||
              _numberedEpisodePrefix(label) == number)) {
    return label;
  }
  return rawLabel;
}

String compactEpisodeLabel(String rawLabel, int number) =>
    episodeNeedsWideCell(rawLabel, number) ? rawLabel.trim() : '$number';

String episodePanelLabel(
  String rawLabel,
  int number, {
  required bool singleColumn,
}) {
  if (!singleColumn) return compactEpisodeLabel(rawLabel, number);
  if (isDescriptiveEpisodeLabel(rawLabel, number)) return rawLabel.trim();
  return tr('第 {0} 集', [number]);
}

List<EpisodeRoute> extractDetailRoutes(List<Episode> episodes) {
  if (episodes.isEmpty) return const [];
  final grouped = <String, List<RouteEntry>>{};
  final routesByNumber = <int, Set<String>>{};
  for (var i = 0; i < episodes.length; i++) {
    final episode = episodes[i];
    final parts = _splitRouteTitle(episode.title);
    if (parts == null) return const [];
    final (route, label) = parts;
    (grouped[route] ??= []).add((episode: episode, index: i, label: label));
    (routesByNumber[episode.number] ??= {}).add(route);
  }
  if (grouped.length < 2 ||
      grouped.entries.any(
        (route) =>
            !_routeNamePattern.hasMatch(route.key) &&
            !route.value.any(
              (entry) => routesByNumber[entry.episode.number]!.length > 1,
            ),
      )) {
    return const [];
  }
  return [
    for (final entry in grouped.entries)
      (name: entry.key, entries: entry.value),
  ];
}

RouteEntry? equivalentRouteEntry(RouteEntry current, EpisodeRoute target) {
  final label = current.label.trim().replaceAll(RegExp(r'\s+'), ' ');
  final numbered = !isDescriptiveEpisodeLabel(label, current.episode.number);
  final matches = target.entries
      .where((entry) {
        final other = entry.label.trim().replaceAll(RegExp(r'\s+'), ' ');
        if (numbered) {
          return entry.episode.number == current.episode.number &&
              !isDescriptiveEpisodeLabel(other, entry.episode.number);
        }
        return other == label;
      })
      .toList(growable: false);
  if (matches.length == 1) return matches.single;
  if (matches.length > 1) {
    final exact = matches.where(
      (entry) => entry.episode.number == current.episode.number,
    );
    if (exact.length == 1) return exact.single;
  }
  return null;
}
