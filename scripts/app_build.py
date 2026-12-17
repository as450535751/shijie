import json
import os
import re
import shutil
import tempfile
import zipfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
BUNDLED_DIRECTORY = ROOT / 'native' / 'core' / 'bundled'
MODULE_FILES = ('manifest.json', 'main.js')
ENVIRONMENT_DEFINES = ['PROJECT_URL', 'TELEGRAM_GROUP_URL', 'TELEGRAM_CHANNEL_URL']


class AppBuild:
    slug = 'shijie'
    display_name = '视界'

    @property
    def bundle_identifier(self):
        return os.environ.get('PACKAGE_NAME', '').strip() or 'com.shijie.player'

    @property
    def flutter_arguments(self):
        arguments = []
        for name in ENVIRONMENT_DEFINES:
            value = os.environ.get(name, '').strip()
            if value:
                arguments.append(f'--dart-define={name}={value}')
        return arguments

    @property
    def go_arguments(self):
        return ['-ldflags=' + self.linker_flags]

    @property
    def linker_flags(self):
        flags = '-s -w'
        update_server = os.environ.get('UPDATE_SERVER_URL', '').strip()
        if update_server:
            flags += ' -X duanjuapp/native/core.nativeUpdateServer=' + update_server
        module_update_server = os.environ.get('MODULE_UPDATE_URL', '').strip()
        if module_update_server:
            flags += ' -X duanjuapp/native/core.nativeModuleUpdateServer=' + module_update_server
        module_public_key = os.environ.get('MODULE_UPDATE_PUBLIC_KEY', '').strip()
        if module_public_key:
            flags += ' -X duanjuapp/native/core.nativeModuleUpdatePublicKey=' + module_public_key
        project = os.environ.get('PROJECT_URL', '').strip()
        if project:
            flags += ' -X duanjuapp/native/core.nativeProjectURL=' + project
        return flags


app = AppBuild()


def _default_module_packages():
    directory = ROOT.parent.parent / '影视模块' / '我的源' / '短剧'
    for module_id in (
        'aitingduanju', 'guangsuzy', 'hemaduanju', 'hongguo',
        'huahuaduanju', 'qimaoduanju', 'xiguaduanju', 'xingyaduanju',
    ):
        matches = sorted(directory.glob(f'{module_id}-*.zip'))
        if len(matches) != 1:
            raise SystemExit(f'{directory} 必须有且只有一个 {module_id} 模块 ZIP')
        yield matches[0], module_id


def _stage_module(source, staging, expected_id=None):
    try:
        if source.is_file():
            with zipfile.ZipFile(source) as archive:
                files = {name: archive.read(name) for name in MODULE_FILES}
        else:
            files = {name: (source / name).read_bytes() for name in MODULE_FILES}
        manifest = json.loads(files['manifest.json'])
        module_id = manifest['id']
        if not isinstance(module_id, str) or not re.fullmatch(r'[a-z0-9][a-z0-9_-]{0,31}', module_id):
            raise ValueError('清单标识无效')
        if expected_id is not None and module_id != expected_id:
            raise ValueError(f'清单标识应为 {expected_id}')
        target = staging / module_id
        target.mkdir()
        for name, data in files.items():
            (target / name).write_bytes(data)
    except (OSError, KeyError, TypeError, ValueError, zipfile.BadZipFile) as error:
        raise SystemExit(f'内置模块 {source} 校验失败：{error}') from error
    return manifest


def prepare_bundled_modules(extra=(), bundled=True):
    BUNDLED_DIRECTORY.mkdir(parents=True, exist_ok=True)
    for child in BUNDLED_DIRECTORY.iterdir():
        if child.name == '.gitkeep':
            continue
        if child.is_dir():
            shutil.rmtree(child)
        else:
            child.unlink()
    if not bundled:
        (BUNDLED_DIRECTORY / '.gitkeep').write_text('', encoding='utf-8')
        print('不内置模块：跳过模块打包', flush=True)
        return
    configured = [x.strip() for x in os.environ.get('BUNDLED_MODULES', '').split(',') if x.strip()]
    items = [*configured, *[x.strip() for x in extra if x.strip()]]
    packages = [(ROOT / item, None) for item in items] if items else _default_module_packages()
    with tempfile.TemporaryDirectory(prefix='shijie-bundled-') as directory:
        staging = Path(directory)
        manifests = [_stage_module(source, staging, expected_id) for source, expected_id in packages]
        for manifest in manifests:
            module_id = manifest['id']
            shutil.copytree(staging / module_id, BUNDLED_DIRECTORY / module_id)
            print(f'内置模块：{module_id} {manifest.get("version", "")}', flush=True)
