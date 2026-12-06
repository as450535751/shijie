import 'package:flutter/foundation.dart';

abstract final class PlatformCapabilities {
  static bool get windows => defaultTargetPlatform == TargetPlatform.windows;

  static bool get android => defaultTargetPlatform == TargetPlatform.android;

  static bool get mayRenderModulePages => android || windows;

  static bool get mediaLibraryExport => android;

  static bool get directoryExport => windows;

  static bool get explorationStandbyPlayer => windows;

  static bool get previousProcessDiagnostics => android || windows;
}
