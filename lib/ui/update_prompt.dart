import 'dart:async';

import 'package:flutter/material.dart';

import '../local_store.dart';
import 'app_scope.dart';

var _checked = false;

/// 启动时只做内置站源模块的静默更新。
/// 版本检查、使用统计上报、更新弹窗均已移除。
Future<void> runStartupChecks(BuildContext context, LocalStore store) async {
  if (_checked) return;
  _checked = true;
  final repository = AppScope.of(context).repository;
  unawaited(repository.updateBundledModules().catchError((_) => false));
}
