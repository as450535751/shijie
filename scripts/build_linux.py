import argparse
import os
import platform
import shutil
import subprocess
import sys
from pathlib import Path

from app_build import app

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description='构建 Linux 应用与 AppImage')
parser.add_argument('--no-bundle', action='store_true', help='忽略本地模块配置，不内置站源')
options = parser.parse_args()
if platform.system() != 'Linux':
    raise SystemExit('Linux 构建需要在 Linux 环境下执行。')
env = os.environ.copy()
env.setdefault('GOPROXY', 'https://goproxy.cn,direct')
env.setdefault('GOSUMDB', 'off')
flutter = shutil.which('flutter')
if not flutter:
    raise SystemExit('请先将 Flutter SDK 的 bin 目录加入 PATH。')
native_args = ['--no-bundle'] if options.no_bundle else []
subprocess.run([sys.executable, str(root / 'scripts' / 'build_native.py'), '--platform', 'linux', *native_args],
               cwd=root, env=env, check=True)
subprocess.run([flutter, 'pub', 'get', '--enforce-lockfile'], cwd=root, env=env, check=True)
subprocess.run([flutter, 'build', 'linux', '--release', '--no-pub', *app.flutter_arguments],
               cwd=root, env=env, check=True)
subprocess.run([sys.executable, str(root / 'scripts' / 'package_release.py'), '--platform', 'linux'],
               cwd=root, env=env, check=True)
