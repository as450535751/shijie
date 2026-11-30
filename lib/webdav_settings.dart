import 'package:shared_preferences/shared_preferences.dart';

class WebDavConfig {
  const WebDavConfig({
    this.server = 'https://dav.jianguoyun.com/dav/',
    this.user = '',
    this.password = '',
    this.path = '',
  });

  final String server;
  final String user;
  final String password;
  final String path;
}

class WebDavSettings {
  static const serverKey = 'webdavUrl';
  static const userKey = 'webdavUser';
  static const passwordKey = 'webdavPassword';
  static const pathKey = 'webdavPath';

  static Future<WebDavConfig> load() async {
    final preferences = await SharedPreferences.getInstance();
    return WebDavConfig(
      server:
          preferences.getString(serverKey) ?? 'https://dav.jianguoyun.com/dav/',
      user: preferences.getString(userKey) ?? '',
      password: preferences.getString(passwordKey) ?? '',
      path: preferences.getString(pathKey) ?? '',
    );
  }

  static Future<void> save(WebDavConfig config) async {
    final preferences = await SharedPreferences.getInstance();
    await preferences.setString(serverKey, config.server);
    await preferences.setString(userKey, config.user);
    await preferences.setString(passwordKey, config.password);
    await preferences.setString(pathKey, config.path);
  }
}
