import 'models.dart';
import 'resource_settings.dart';

typedef SourceProxyMatch = ({SourceGroup group, SourceSite site});

class SourceProxyFilter {
  const SourceProxyFilter({this.mode, this.enabled, this.group});

  final String? mode;
  final bool? enabled;
  final String? group;

  List<SourceProxyMatch> apply(
    Iterable<SourceGroup> groups, {
    required ResourceSettings settings,
    required String query,
    required bool Function(String) sourceEnabled,
    required String Function(String) sourceGroupOf,
  }) {
    final keyword = query.trim().toLowerCase();
    bool matches(String value) => value.toLowerCase().contains(keyword);
    final results = <SourceProxyMatch>[];
    for (final proxyGroup in groups) {
      final currentMode =
          settings.sourceProxies[proxyGroup.id]?.mode ?? 'follow';
      if (mode != null && currentMode != mode) continue;
      final matchesGroup = keyword.isEmpty || matches(proxyGroup.id);
      for (final site in proxyGroup.sources) {
        if (group != null && sourceGroupOf(site.id) != group) continue;
        if (enabled != null && sourceEnabled(site.id) != enabled) continue;
        if (matchesGroup ||
            matches(site.name) ||
            matches(site.id) ||
            matches(site.groupLabel) ||
            matches(site.entryLabel) ||
            matches(sourceGroupOf(site.id)) ||
            matches(site.description) ||
            site.hosts.any(matches) ||
            (site.baseUrl.isNotEmpty &&
                matches(Uri.tryParse(site.baseUrl)?.host ?? ''))) {
          results.add((group: proxyGroup, site: site));
          break;
        }
      }
    }
    return results;
  }
}
