import 'package:flutter/foundation.dart';

import 'app_device.dart';
import 'app_language.dart';

enum AutoDownloadWindow { anytime, night, charging, nightOrCharging }

bool get supportsAutoDownloadDeviceConditions =>
    defaultTargetPlatform == TargetPlatform.android ||
    defaultTargetPlatform == TargetPlatform.iOS;

class DownloadPreferences {
  const DownloadPreferences({
    this.quality = 0,
    this.includeVip = false,
    this.downloadDanmaku = true,
    this.followUpdates = false,
    this.wifiOnly = false,
    this.window = AutoDownloadWindow.anytime,
  });
  static const qualities = [0, 1080, 720, 480];
  final int quality;
  final bool includeVip;
  final bool downloadDanmaku;
  final bool followUpdates;
  final bool wifiOnly;
  final AutoDownloadWindow window;

  Future<bool> canStartAutomatic(DateTime now) async {
    if (wifiOnly && !await AppDevice.usingWifi()) return false;
    final night = now.hour >= 23 || now.hour < 7;
    return switch (window) {
      AutoDownloadWindow.anytime => true,
      AutoDownloadWindow.night => night,
      AutoDownloadWindow.charging =>
        (await AppDevice.battery())?.charging == true,
      AutoDownloadWindow.nightOrCharging =>
        night || (await AppDevice.battery())?.charging == true,
    };
  }

  String get qualityLabel => quality == 0 ? tr('自动 · 优先高清') : '${quality}P';

  DownloadPreferences copyWith({
    int? quality,
    bool? includeVip,
    bool? downloadDanmaku,
    bool? followUpdates,
    bool? wifiOnly,
    AutoDownloadWindow? window,
  }) => DownloadPreferences(
    quality: quality ?? this.quality,
    includeVip: includeVip ?? this.includeVip,
    downloadDanmaku: downloadDanmaku ?? this.downloadDanmaku,
    followUpdates: followUpdates ?? this.followUpdates,
    wifiOnly: wifiOnly ?? this.wifiOnly,
    window: window ?? this.window,
  );

  factory DownloadPreferences.fromJson(Map<String, dynamic> json) {
    final quality = json['quality'] ?? 0;
    final includeVip = json['includeVip'] ?? false;
    final downloadDanmaku = json['downloadDanmaku'] ?? true;
    if (quality is! int ||
        !qualities.contains(quality) ||
        includeVip is! bool ||
        downloadDanmaku is! bool) {
      throw FormatException(tr('下载偏好无效'));
    }
    return DownloadPreferences(
      quality: quality,
      includeVip: includeVip,
      downloadDanmaku: downloadDanmaku,
      followUpdates: json['followUpdates'] == true,
      wifiOnly: json['wifiOnly'] == true,
      window:
          AutoDownloadWindow.values
              .where((value) => value.name == json['autoWindow'])
              .firstOrNull ??
          AutoDownloadWindow.anytime,
    );
  }

  Map<String, dynamic> toJson() => {
    'quality': quality,
    'includeVip': includeVip,
    'downloadDanmaku': downloadDanmaku,
    'followUpdates': followUpdates,
    'wifiOnly': wifiOnly,
    'autoWindow': window.name,
  };
}
