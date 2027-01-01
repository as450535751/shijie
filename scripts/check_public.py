import argparse
import json
import os
import re
import shlex
import subprocess
import sys
import tempfile
from pathlib import Path, PurePosixPath

ROOT = Path(__file__).resolve().parents[1]
PUBLIC_CERTS = {'native/core/certs/isrg-root-x2.pem', 'native/core/certs/isrg-root-ye.pem'}
BLOCKED_DIRS = {
    '.git', '.dart_tool', '.gradle', '.ssh', 'build', 'dist', 'userdata', 'backups',
    'diagnostics', 'handoff', 'bundled', 'bundled-modules', 'module_example', '我的源',
}
BLOCKED_NAMES = re.compile(
    r'^(?:main\.js|manifest\.json|(?:key|keystore|signing|local)\.properties|'
    r'(?:.*-cookies|tvbox-config|provider-states|resource-settings|sources|users|settings|sync-.*)\.json|'
    r'google-services\.json|googleservice-info\.plist|exportoptions\.plist|'
    r'id_(?:rsa|ed25519|ecdsa)|\.netrc|\.npmrc|handoff\.md|ses_.*\.md|'
    r'(?:cookies?|secrets?|credentials|service-account|firebase-adminsdk)(?:[._-].*)?)$|'
    r'\.env(?:\.|$)|\.(?:log|key|pem|jks|keystore|p12|pfx)\.|'
    r'\.(?:pem|key|p8|p12|pfx|jks|keystore|mobileprovision|provisionprofile|'
    r'har|dmp|dump|db|sqlite\d*|bak|log|zip|7z|rar|tar|tgz|gz|apk|aab|ipa|dmg|appimage|'
    r'exe|dll|dylib|so|a|pdb|o|obj|jar|m3u8?)$'
)
RULES = {
    '私钥': re.compile(r'-----BEGIN (?:[A-Z0-9 ]+ )?PRIVATE KEY(?: BLOCK)?-----'),
    '访问令牌': re.compile(
        r'gh[pousr]_[\w]{30,}|github_pat_[\w]{30,}|glpat-[\w-]{16,}|'
        r'(?:AKIA|ASIA)[A-Z0-9]{16}|AIza[\w-]{35}|sk-[\w-]{24,}|xox[baprs]-[\w-]{16,}|'
        r'eyJ[\w-]{10,}\.[\w-]{10,}\.[\w-]{10,}|\b\d{8,12}:[\w-]{35}\b'
    ),
    '认证头': re.compile(r'(?i)\b(?:Bearer|Basic)\s+[A-Za-z\d._~+/=-]{16,}'),
    '本机用户目录': re.compile(r'(?i)(?:[a-z]:[\\/]+Users[\\/]+|/(?:Users|home)/)[\w.-]+[\\/]'),
    '站源仓库标识': re.compile(
        r'(?i)(?<![\w.-])(?:[\w.-]+[-_]modules/[\w.-]+|[\w.-]+/[\w.-]+[-_]modules)'
        r'(?:\.git)?(?![\w.-])'
    ),
    '站源索引或订阅地址': re.compile(
        r'(?i)https?://(?:raw\.githubusercontent\.com/|github\.com/|(?:[\w-]+\.)?jsdelivr\.net/gh/)'
        r'(?!(?:owner/repo|a/b)[/@])[\w.-]+/[\w.-]+[/@]'
        r'[\w./-]+/(?:index|tvbox)\.json\b'
    ),
    '带凭据的地址': re.compile(r'(?i)\b(?:https?|socks5?|rtsp|ftp)://[^/\s:@]+:[^/\s"@]+@'),
    '带密钥的链接': re.compile(
        r'(?i)[?&](?:access_token|auth_token|token|api_?key|secret|sign(?:ature)?|'
        r'authkey|password|sessionid|x-amz-signature)=[a-z\d_+%./=-]{6,}'
    ),
    '疑似硬编码凭据': re.compile(
        r'''(?ix)\b(?:[\w-]*?(?:password|passwd|passphrase|secret|api[_-]?key|access[_-]?key|'''
        r'''token)|authorization|cookie|sessionid)'''
        r'''["']?\s*(?::=|=|:)\s*["'`]([^\s"'`$\\][^"'`$\\]{4,})["'`]'''
    ),
    '明文配置': re.compile(
        r'(?i)^\s*(?:export\s+)?[\w.-]*(?:password|passwd|secret|token|api[_-]?key|access[_-]?key)'
        r'\s*[:=]\s*[a-z0-9_!@%+./=-]{4,}\s*$'
    ),
}
TEST_VALUES = {
    'fixture=ok', 'fixture-token', 'session=fixture', 'session=fresh', 'session=stale',
    'session=current', 'sid=1', 'secret', 'wrong', 'not-ours', 'stays-local',
    'private-value', 'existing-secret-password', 'fixture-private', 'hidden', 'omitted',
    'private-address', 'session=x%2Fy; other=value', 'Bearer secret',
}


def git(*args):
    return subprocess.run(['git', '--no-replace-objects', *args], cwd=ROOT,
                          stdout=subprocess.PIPE, stderr=subprocess.PIPE, check=True).stdout


def path_issue(path):
    parts = PurePosixPath(path.lower()).parts
    if not parts or path.startswith('/') or '..' in parts or '\\' in path or ':' in path:
        return '无效路径'
    ui = parts[:3] == ('lib', 'ui', 'modules') and path.endswith('.dart')
    if 'modules' in parts[:-1] and not ui:
        return '站源目录'
    if BLOCKED_DIRS.intersection(parts[:-1]) or BLOCKED_NAMES.search(parts[-1]):
        if path not in PUBLIC_CERTS:
            return '本地配置、模块或构建产物'


def contains_private_data(obj):
    if isinstance(obj, list):
        return any(map(contains_private_data, obj))
    if not isinstance(obj, dict):
        return False
    private_fields = {'modulePackages', 'sites', 'api_site', 'api_sites', 'lives', 'subscriptions',
                      'cookies', 'moduleMirrors', 'webdavPassword'}
    return (obj.get('runtime') == 'js' or bool(private_fields.intersection(obj)) or
            {'profiles', 'libraries'} <= obj.keys() or {'manifest', 'code'} <= obj.keys() or
            {'format', 'modules'} <= obj.keys() or any(map(contains_private_data, obj.values())))


def content_issue(path, data):
    if data.startswith((b'PK\x03\x04', b'\x1f\x8b', b'7z\xbc\xaf', b'Rar!', b'SQLite format 3')):
        return '压缩包或数据库'
    if b'\0' in data:
        if not (path.lower().endswith(('.png', '.ico', '.jpg', '.jpeg', '.gif')) and
                data.startswith((b'\x89PNG\r\n\x1a\n', b'\0\0\1\0', b'\xff\xd8\xff', b'GIF8'))):
            return '未审核的二进制文件'
        return None
    text = data.decode('utf-8-sig')
    if text.lstrip().startswith(('{', '[')):
        try:
            obj = json.loads(text)
        except ValueError:
            obj = None
        if contains_private_data(obj):
            return '模块清单、订阅、会话或用户备份'
    if text.lstrip().startswith('#EXTM3U') or (
        not path.endswith('_test.go') and
        re.search(r'\b(?:module\s*\.\s*exports(?:\s*\.\s*[\w$]+)?|exports\s*\.\s*[\w$]+)\s*=(?!=)', text)
    ):
        return '播放列表或模块代码'
    fixture = path.endswith(('_test.go', '_test.dart', '_test.cjs'))
    for number, line in enumerate(text.splitlines(), 1):
        for reason, rule in RULES.items():
            if reason == '明文配置' and path.endswith(('.go', '.dart', '.kt', '.swift', '.cpp', '.java')):
                continue
            for match in rule.finditer(line):
                if reason == '疑似硬编码凭据':
                    if path == 'native/core/app_link_foreign.go' and match[1] == 'CONSENT=YES+cb':
                        continue
                    if fixture and match[1] in TEST_VALUES:
                        continue
                if fixture and reason == '带密钥的链接' and match[0].split('=', 1)[1] in TEST_VALUES:
                    continue
                if fixture and reason == '带凭据的地址' and match[0].endswith('//user:pass@') and '@cdn.example/' in line:
                    continue
                return f'{number}: {reason}'


def tree_entries(tree):
    for row in git('ls-tree', '-rz', tree).split(b'\0')[:-1]:
        fields, name = row.split(b'\t', 1)
        mode, _, oid = fields.split()
        yield name.decode(), mode, oid


def push_entries(lines):
    for line in lines:
        _, new, _, old = line.split()
        if not all(re.fullmatch(r'[0-9a-f]{40}(?:[0-9a-f]{24})?', oid) for oid in (new, old)):
            raise ValueError('无效的 Git 对象编号')
        if not new.strip('0'):
            continue
        tip = git('rev-parse', '--verify', new + '^{commit}').decode().strip()
        yield from tree_entries(tip)
        scope = f'{old}..{tip}' if old.strip('0') else tip
        rows = git('log', '-m', '--root', '--raw', '--format=', '--no-abbrev', '--no-renames',
                   '--diff-filter=ACMRT', '-z', scope, '--').split(b'\0')[:-1]
        for meta, name in zip(rows[::2], rows[1::2], strict=True):
            _, mode, _, oid, _ = meta.split()
            yield name.decode(), mode, oid


def worktree_entries():
    for raw in git('ls-files', '-co', '--exclude-standard', '-z').split(b'\0')[:-1]:
        path = raw.decode()
        file = ROOT / path
        if file.is_symlink() or file.resolve() != file:
            raise ValueError(f'{path!r}: 符号链接或目录联接')
        if file.exists():
            yield path, b'100644' if file.is_file() else b'', None


def check(entries):
    entries = list(dict.fromkeys(entries))
    for path, mode, _ in entries:
        issue = path_issue(path)
        if issue or mode not in (b'100644', b'100755'):
            raise ValueError(f'{path!r}: {issue or "链接或子模块"}')
    if not entries:
        return
    names = b''.join(path.encode() + b'\0' for path in dict.fromkeys(row[0] for row in entries))
    ignored = subprocess.run(['git', 'check-ignore', '--no-index', '-z', '--stdin'], cwd=ROOT,
                             input=names, stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    if ignored.returncode not in (0, 1):
        raise ValueError('无法核对 Git 忽略规则')
    if ignored.stdout:
        path = ignored.stdout.split(b'\0', 1)[0].decode()
        raise ValueError(f'{path!r}: 被忽略的文件已加入 Git')
    with subprocess.Popen(['git', '--no-replace-objects', 'cat-file', '--batch'], cwd=ROOT,
                          stdin=subprocess.PIPE, stdout=subprocess.PIPE) as reader:
        for path, _, oid in entries:
            if oid is None:
                data = (ROOT / path).read_bytes()
            else:
                reader.stdin.write(oid + b'\n')
                reader.stdin.flush()
                actual, kind, size = reader.stdout.readline().split()
                if actual != oid or kind != b'blob':
                    raise ValueError('Git 文件对象读取失败')
                data = reader.stdout.read(int(size))
                if len(data) != int(size) or reader.stdout.read(1) != b'\n':
                    raise ValueError('Git 文件对象不完整')
            try:
                issue = content_issue(path, data)
            except UnicodeDecodeError:
                issue = '无法按 UTF-8 检查'
            if issue:
                raise ValueError(f'{path!r}: {issue}')
    if reader.returncode:
        raise ValueError('Git 文件检查失败')
    print(f'发布检查通过：{len(entries)} 个文件版本。')


def export(tree):
    directory = ROOT / 'dist' / 'source'
    directory.mkdir(parents=True, exist_ok=True)
    target = directory / 'shijie-source.zip'
    with tempfile.TemporaryDirectory(dir=directory) as tmp:
        archive = Path(tmp) / target.name
        git('archive', '--format=zip', '-o', str(archive), tree)
        os.replace(archive, target)
    print(f'已从暂存区导出无 Git 历史的源码：{target.relative_to(ROOT)}')


def install_hooks():
    git_dir = Path(git('rev-parse', '--absolute-git-dir').decode().strip())
    hooks = Path(git('rev-parse', '--path-format=absolute', '--git-path', 'hooks').decode().strip())
    if hooks.resolve() != git_dir / 'hooks':
        raise ValueError('检测到自定义钩子目录，请手动集成检查命令')
    hooks.mkdir(exist_ok=True)
    scripts = {}
    for name, flag in [('pre-commit', '--staged'), ('pre-push', '--pre-push')]:
        path = hooks / name
        python = shlex.quote(Path(sys.executable).as_posix())
        script = f'#!/bin/sh\nexec {python} -I -X utf8 scripts/check_public.py {flag}\n'.encode()
        if path.is_symlink() or (path.exists() and path.read_bytes() != script):
            raise ValueError(f'已有 {name}，未覆盖，请手动集成检查命令')
        scripts[path] = script
    for path, script in scripts.items():
        if not path.exists():
            with path.open('xb') as file:
                file.write(script)
        path.chmod(0o755)
    print('已为当前仓库启用提交和推送前检查。')


def main():
    parser = argparse.ArgumentParser(description='离线检查 Git 文件，默认检查工作区（含未忽略的新文件）')
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument('--staged', action='store_true', help='检查完整暂存区')
    mode.add_argument('--export', action='store_true', help='检查暂存区并导出无历史的源码 ZIP')
    mode.add_argument('--pre-push', action='store_true', help='从 Git pre-push 读取待推送的引用')
    mode.add_argument('--install-hooks', action='store_true', help='为当前仓库安装检查钩子，保留已有钩子')
    args = parser.parse_args()
    if args.install_hooks:
        install_hooks()
    elif args.pre_push:
        check(push_entries(sys.stdin))
    elif args.staged or args.export:
        tree = git('write-tree').decode().strip()
        check(tree_entries(tree))
        if args.export:
            export(tree)
    else:
        check(worktree_entries())


if __name__ == '__main__':
    try:
        main()
    except (ValueError, OSError, subprocess.CalledProcessError) as error:
        detail = str(error) if type(error) is ValueError else '无法完整读取项目或 Git 对象'
        sys.exit(f'发布检查未通过：{detail}。请先在本地复核。')
