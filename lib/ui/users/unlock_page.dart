import 'package:flutter/material.dart';

import '../../app_language.dart';
import '../../local_store.dart';
import '../app_scope.dart';
import '../settings/backup_actions.dart';
import '../settings/settings_rows.dart';
import '../theme/isle_theme.dart';
import '../theme/operation_skin.dart';
import '../theme/pictorial_theme.dart';
import '../widgets/app_logo.dart';
import '../widgets/focus_ring.dart';
import '../widgets/motion/motion_widgets.dart';
import 'users_view.dart';

class UnlockPage extends StatefulWidget {
  const UnlockPage({super.key, required this.store});
  final LocalStore store;

  @override
  State<UnlockPage> createState() => _UnlockPageState();
}

class _UnlockPageState extends State<UnlockPage> {
  final _entered = <Object>{};
  var _busy = false;

  Future<void> _run(Future<String?> Function() task) async {
    setState(() => _busy = true);
    String? message;
    try {
      message = await task();
    } catch (failure) {
      message = failure is StateError ? failure.message : '$failure';
    } finally {
      if (mounted) setState(() => _busy = false);
    }
    if (message != null && mounted) {
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text(message)));
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final pictorial = OperationSkin.isPictorial(theme);
    final adaptive = OperationSkin.isIsle(theme) || pictorial;
    final actionRadius = pictorial ? PictorialTheme.controlRadius : 24.0;
    final store = widget.store;
    final error = store.configurationError;
    return Scaffold(
      backgroundColor: adaptive
          ? theme.colorScheme.surfaceContainerLowest
          : null,
      body: SafeArea(
        child: Center(
          child: SingleChildScrollView(
            padding: AppScope.of(context).television
                ? const EdgeInsets.symmetric(
                    horizontal: televisionInset,
                    vertical: 27,
                  )
                : EdgeInsets.symmetric(
                    horizontal: adaptive ? IsleTheme.pageInset : 16,
                    vertical: 48,
                  ),
            child: ConstrainedBox(
              constraints: const BoxConstraints(maxWidth: 440),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                spacing: 24,
                children: [
                  EnterOnce(
                    id: 'logo',
                    played: _entered,
                    child: const Center(child: AppLogo(size: 72)),
                  ),
                  EnterOnce(
                    id: 'heading',
                    played: _entered,
                    index: 1,
                    child: _Heading(
                      title: error == null ? tr('选择用户') : tr('本地记录已锁定'),
                      message: error,
                    ),
                  ),
                  if (error == null)
                    EnterOnce(
                      id: 'profiles',
                      played: _entered,
                      index: 2,
                      child: SettingsCard(
                        children: [
                          for (final (index, profile) in store.profiles.indexed)
                            ProfileTile(
                              key: ValueKey('profile-${profile.id}'),
                              profile: profile,
                              subtitle: profile.admin ? tr('管理员') : tr('普通用户'),
                              autofocus: index == 0,
                              onTap: () =>
                                  switchToProfile(context, store, profile),
                            ),
                        ],
                      ),
                    )
                  else ...[
                    FocusRing(
                      radius: actionRadius,
                      child: FilledButton(
                        autofocus: true,
                        style: _buttonStyle,
                        onPressed: _busy
                            ? null
                            : () =>
                                  _run(() => recoverBackupFile(context, store)),
                        child: Text(tr('从备份恢复')),
                      ),
                    ),
                    FocusRing(
                      radius: actionRadius,
                      child: OutlinedButton(
                        style: _buttonStyle,
                        onPressed: _busy
                            ? null
                            : () => _run(() => exportRecoveryFile(store)),
                        child: Text(tr('导出原始配置')),
                      ),
                    ),
                    FocusRing(
                      radius: actionRadius,
                      child: TextButton(
                        style: _buttonStyle,
                        onPressed: _busy
                            ? null
                            : () => _run(() async {
                                await store.reload();
                                return null;
                              }),
                        child: Text(tr('重新读取')),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}

final _buttonStyle = ButtonStyle(
  minimumSize: const WidgetStatePropertyAll(Size.fromHeight(48)),
  textStyle: const WidgetStatePropertyAll(
    TextStyle(fontSize: 15, fontWeight: FontWeight.w500),
  ),
);

class _Heading extends StatelessWidget {
  const _Heading({required this.title, this.message});
  final String title;
  final String? message;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final adaptive =
        OperationSkin.isIsle(theme) || OperationSkin.isPictorial(theme);
    return Column(
      spacing: 6,
      children: [
        Semantics(
          header: true,
          child: Text(
            title,
            textAlign: TextAlign.center,
            style: adaptive
                ? theme.textTheme.headlineLarge
                : theme.textTheme.titleLarge?.copyWith(
                    fontSize: 22,
                    fontWeight: FontWeight.w700,
                  ),
          ),
        ),
        if (message case final message?)
          Text(
            message,
            textAlign: TextAlign.center,
            style: theme.textTheme.bodyMedium?.copyWith(
              color: adaptive
                  ? theme.colorScheme.error
                  : theme.colorScheme.onSurfaceVariant,
              height: 1.6,
            ),
          ),
      ],
    );
  }
}
