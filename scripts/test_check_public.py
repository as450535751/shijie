import os
import shutil
import subprocess
import sys
import tempfile
import unittest
import zipfile
from pathlib import Path
from unittest.mock import patch

import app_build
import check_public


class PublicFilesTest(unittest.TestCase):
    def test_private_paths_and_shared_code(self):
        for path in (
            'modules/demo/other.txt', 'native/core/bundled/demo/data', 'native/module_example/a/b',
            'copy/main.js', 'archive/Manifest.json', 'android/key.properties', 'release.JKS',
            '.env.production', 'userdata/history.json', 'debug.log.2', 'sub/app.apk',
            'ios/distribution.p12', 'ios/profile.mobileprovision', 'lib/ui/modules/sample.zip',
            'config/netdisk-cookies.json', 'copy/tvbox-config.json',
        ):
            with self.subTest(path=path):
                self.assertTrue(check_public.path_issue(path))
        for path in (
            'lib/ui/modules/modules_page.dart', 'native/core/module_bundled.go',
            'windows/runner/runner.exe.manifest', *check_public.PUBLIC_CERTS,
        ):
            self.assertIsNone(check_public.path_issue(path))

    def test_renamed_data_and_credentials(self):
        for data in (
            b'{"runtime":"js","id":"demo"}', b'{"modulePackages":[]}', b'{"sites":[]}',
            b'[{"manifest":"{}", "code":"data"}]', b'{"account":{"cookies":[]}}',
            b'{"api_site":{}}', b'{"subscriptions":[]}',
            b'module.' + b'exports = {}', b'#EXTM3U', b'PK\x03\x04', b'SQLite format 3\0',
            b'-----BEGIN ' + b'PRIVATE KEY-----', b'ghp_' + b'a' * 36,
            b'{"accessToken": "' + b'synthetic-value"}', b'API_KEY=' + b'test-value',
            b'https://demo:' + b'fake@site.invalid/', b'Authorization: Bearer ' + b'X' * 27,
            b'https://cdn.invalid/v?token=' + b'fictional', b'C:\\Users\\' + b'example\\notes',
            b'https://raw.githubusercontent.com/' + b'example/repo/main/index.json',
            b'{"cookie":"' + b'synthetic=1; more=2"}',
        ):
            self.assertTrue(check_public.content_issue('copy.txt', data))

    def test_module_repositories_and_renamed_scripts(self):
        for data in (
            b'input: "demo/' + b'local-modules"',
            b'Repo: "local-modules' + b'/demo"',
            b'https://github.com/demo/' + b'local-modules.git',
            b'https://github.com/demo/repo/' + b'blob/main/tvbox.json',
            b'https://cdn.jsdelivr.net/gh/' + b'demo/repo@main/index.json',
            b'/* copied */ module.exports.' + b'list = function() {}',
            b'exports.' + b'list = () => []',
        ):
            with self.subTest(data=data):
                self.assertTrue(check_public.content_issue('copy.txt', data))
        for data in (
            b'https://raw.githubusercontent.com/owner/repo/main/index.json',
            b'https://cdn.jsdelivr.net/gh/%s@%s/index.json',
            b'return module.exports;', b'lib/ui/modules/modules_page.dart',
        ):
            self.assertIsNone(check_public.content_issue('copy.txt', data))

    def test_only_explicit_private_builds_enable_embedding(self):
        with tempfile.TemporaryDirectory() as tmp:
            root = Path(tmp)
            source = root / 'modules' / 'demo'
            source.mkdir(parents=True)
            (source / 'manifest.json').write_text('{"id":"demo"}')
            (source / 'main.js').write_text('void 0')
            (source / 'extra.txt').write_text('local')
            dest = root / 'bundled'
            with patch.multiple(app_build, ROOT=root, BUNDLED_DIRECTORY=dest), \
                    patch.dict(os.environ, {'BUNDLED_MODULES': ''}):
                self.assertEqual(app_build.prepare_bundled_modules(), ['-tags='])
                self.assertFalse(dest.exists())
                self.assertEqual(app_build.prepare_bundled_modules(['modules/demo']), ['-tags=shijie_bundle'])
                self.assertEqual({p.name for p in (dest / 'demo').iterdir()}, set(app_build.MODULE_FILES))
                os.environ['BUNDLED_MODULES'] = 'missing'
                self.assertEqual(app_build.prepare_bundled_modules(['missing'], bundled=False), ['-tags='])
                self.assertTrue((source / 'extra.txt').is_file())


class GitCheckTest(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
        self.env.update(GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL=os.devnull)
        self.git('init', '-q')
        self.git('config', 'user.name', 'Test')
        self.git('config', 'user.email', 'test@example.invalid')
        self.script = self.root / 'scripts/check_public.py'
        self.script.parent.mkdir()
        shutil.copyfile(check_public.__file__, self.script)
        (self.root / '.gitignore').write_text('modules/\nlocal-only.txt\ndist/\n')
        (self.root / 'readme.txt').write_text('public')
        self.git('add', '.')
        self.git('commit', '-qm', 'initial')

    def git(self, *args):
        return subprocess.check_output(['git', *args], cwd=self.root, env=self.env).decode().strip()

    def run_check(self, *args, stdin='', success=True):
        result = subprocess.run([sys.executable, '-I', '-X', 'utf8', self.script, *args],
                                cwd=self.root, env=self.env, input=stdin.encode(), capture_output=True)
        self.assertEqual(result.returncode == 0, success, result.stderr)
        return result.stdout + result.stderr

    def test_staged_bytes_and_redaction(self):
        path = self.root / 'readme.txt'
        marker = 'only-for-synthetic-testing'
        path.write_text('token=' + marker)
        self.git('add', path.name)
        path.write_text('replaced')
        self.run_check()
        out = self.run_check('--staged', success=False)
        self.assertNotIn(marker.encode(), out)
        self.assertIn(path.name.encode(), out)
        self.run_check('--export', success=False)
        self.assertFalse((self.root / 'dist/source/shijie-source.zip').exists())

    def test_ignored_and_forced_files(self):
        path = self.root / 'local-only.txt'
        path.write_text('ignored')
        self.run_check()
        self.git('add', '-f', path.name)
        self.run_check('--staged', success=False)

    def test_export_uses_index_without_history(self):
        (self.root / 'readme.txt').write_text('unstaged')
        (self.root / 'other.txt').write_text('untracked')
        self.run_check('--export')
        with zipfile.ZipFile(self.root / 'dist/source/shijie-source.zip') as archive:
            self.assertEqual(set(archive.namelist()), {'.gitignore', 'readme.txt', 'scripts/check_public.py', 'scripts/'})
            self.assertEqual(archive.read('readme.txt'), b'public')
            self.assertEqual(archive.comment, b'')

    def test_push_detects_removed_module_in_intermediate_commit(self):
        first = self.git('rev-parse', 'HEAD')
        zero = '0' * len(first)
        self.run_check('--pre-push', stdin=f'local {first} remote {zero}\n')
        path = self.root / 'modules/demo/data.txt'
        path.parent.mkdir(parents=True)
        path.write_text('private')
        self.git('add', '-f', '.')
        self.git('commit', '-qm', 'local-only')
        self.git('rm', '-q', 'modules/demo/data.txt')
        self.git('commit', '-qm', 'removed')
        tip = self.git('rev-parse', 'HEAD')
        self.run_check('--pre-push', stdin=f'local {tip} remote {first}\n', success=False)
        self.run_check('--pre-push', stdin=f'local {tip} remote {zero}\n', success=False)
        self.run_check('--pre-push', stdin=f'(delete) {zero} remote {tip}\n')

    def test_hooks_are_local_and_never_overwrite_custom_scripts(self):
        self.run_check('--install-hooks')
        self.run_check('--install-hooks')
        self.git('hook', 'run', 'pre-commit')
        path = self.root / '.git/hooks/pre-push'
        path.write_text('custom')
        self.run_check('--install-hooks', success=False)
        self.assertEqual(path.read_text(), 'custom')


if __name__ == '__main__':
    unittest.main()
