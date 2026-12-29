"""Assemble portable Windows and Apple source kits without any personal files."""
from __future__ import annotations

import argparse
from hashlib import file_digest
from pathlib import Path, PurePosixPath
from zipfile import ZipFile, ZipInfo, ZIP_DEFLATED
from shutil import copyfileobj
import os
import re

ROOT = Path(__file__).resolve().parents[1]
RELEASE = ROOT / '发布'
CLIENT = ROOT / 'clients'
V = re.search(r"^version:\s*([\d.]+)\+", (CLIENT / "pubspec.yaml").read_text("utf8"), re.M)[1]
UNSAFE = {'.jks', '.pem', '.keystore', '.p12', '.pem', '.pfx', '.pass', '.ipa', '.apk', '.aab',
          '.mobileprovision', '.trc', '.jsonl', '.log', '.pyc', '.bak'}
PERSONAL = {'run.json', 'local.properties', 'key.properties', '.env', '.DS_Store', '设置.json',
            'session.json', '整场录音.wav', '历史', '.gradle', '.dart_tool', '.git',
            'DerivedData', 'Pods', 'ephemeral', 'xcuserdata', 'build', '.venv', '.idea'}


def digest(file):
    with file.open('rb') as f:
        return file_digest(f, 'sha256').hexdigest()


def include_apple(rel):
    return (rel.parts[0] in {'macos', 'ios', 'assets', 'lib', 'third_party', 'test'}
            or rel.as_posix() in {'tool/apple.sh', 'integration_test/device_test.dart',
                                  'pubspec.yaml', 'pubspec.lock', 'analysis_options.yaml',
                                  '先读我.txt', 'ASSETS.sha256'}
            or (len(rel.parts) == 1 and rel.suffix == '.command'))


def checkrel(rel, apple):
    if not apple and rel.as_posix() == '_internal/certifi/cacert.pem':
        # Public root trust store bundled with requests. Never include credentials.
        import certifi
        if digest(RELEASE/'Windows'/'精拾'/rel) != digest(Path(certifi.where())):
            raise ValueError("Trust store differs from certifi")
        return
    if (rel.is_absolute() or '..' in rel.parts or set(rel.parts) & PERSONAL
            or rel.suffix.lower() in UNSAFE or (apple and not include_apple(rel))):
        raise ValueError(f'Unapproved path {rel}')
    if rel.suffix.lower() in {'.mp4', '.wav', '.mp3', '.mov', '.m4a', '.pptx', '.srt'}:
        if rel.as_posix() not in {'assets/sample/demo.wav', '_internal/sample/demo.wav',
                                   '双语课堂.mp4', '_internal/sample/双语课堂.mp4'}:
            raise ValueError(f'Unexpected media {rel}')


def make(apple):
    platform, folder, name = (('Apple', CLIENT, 'Apple-M4') if apple
                              else ('Windows', RELEASE / 'Windows' / '精拾', 'Windows-x64'))
    dest = RELEASE / platform / f'精拾-{name}-{V}.zip'
    prefix = '精拾-Apple-M4' if apple else '精拾'
    dest.parent.mkdir(exist_ok=True, parents=True)
    temp = dest.with_name(dest.name + '.partial')
    expected = {}
    with ZipFile(temp, 'w', ZIP_DEFLATED, compresslevel=4) as z:
        for file in sorted(folder.rglob('*')):
            if file.is_symlink() or (hasattr(file, 'is_junction') and file.is_junction()):
                raise ValueError(f'Linked item {file}')
            if not file.is_file():
                continue
            rel = file.relative_to(folder)
            if apple and not include_apple(rel):
                continue
            if not apple and rel.parts[0] not in {'_internal', '许可与来源', '精拾.exe', '双语课堂.mp4', '使用说明.txt'}:
                raise ValueError(f'Unrecognized file {rel}')
            if '__pycache__' in rel.parts:
                continue
            checkrel(rel, apple)
            arc = f'{prefix}/{rel.as_posix()}'
            info = ZipInfo.from_file(file, arc)
            info.compress_type = ZIP_DEFLATED
            info.create_system = 3
            execute = file.suffix in {'.command', '.sh', '.dylib', '.exe'} or file.name == 'onnxruntime'
            info.external_attr = (0o100755 if execute else 0o100644) << 16
            with file.open('rb') as src, z.open(info, 'w') as dst:
                copyfileobj(src, dst, length=1024*1024)
            expected[arc] = digest(file)
    with ZipFile(temp) as z:
        if len(z.infolist()) != len(expected):
            raise ValueError('archive count mismatch')
        for f in z.infolist():
            rel = PurePosixPath(*PurePosixPath(f.filename).parts[1:])
            checkrel(rel, apple)
            if rel.suffix in {'.sh', '.command', '.dylib'} and not (f.external_attr >> 16) & 0o111:
                raise ValueError(f'Missing execute bit {rel}')
            if rel.suffix in {'.command', '.sh'} and b'\r' in z.read(f):
                raise ValueError(f'Expected LF line endings {rel}')
            with z.open(f) as src:
                if file_digest(src, 'sha256').hexdigest() != expected[f.filename]:
                    raise ValueError(f'Mismatched bytes {rel}')
        if apple:
            for line in z.read(prefix+'/ASSETS.sha256').decode('utf8').splitlines():
                sha, key = line.split('  ', 1)
                if expected[prefix+'/'+key] != sha:
                    raise ValueError(f'Missing model or framework {key}')
            for name in ('启动Mac.command', '准备iPhone.command', '检查环境.command', '测试Mac.command',
                         'tool/apple.sh', 'lib/main.dart', '先读我.txt', 'ios/Runner.xcodeproj/project.pbxproj',
                         'macos/Runner.xcodeproj/project.pbxproj'):
                z.getinfo(f'{prefix}/{name}')
        else:
            for name in ('精拾.exe', '使用说明.txt', '双语课堂.mp4', '_internal/sample/双语课堂.json'):
                z.getinfo(f'{prefix}/{name}')
            if expected[prefix+'/_internal/asr/model.int8.onnx'] != digest(CLIENT/'assets/asr/model.int8.onnx'):
                raise ValueError('wrong model')
    os.replace(temp, dest)
    print(dest.name, len(expected), 'files', dest.stat().st_size, digest(dest))


def manifest():
    files = [RELEASE / 'Windows' / f'精拾-Windows-x64-{V}.zip',
             RELEASE / 'Apple' / f'精拾-Apple-M4-{V}.zip',
             RELEASE / 'Android' / f'精拾-Android-{V}.apk']
    with ZipFile(files[2]) as z:
        for line in (CLIENT/'ASSETS.sha256').read_text('utf8').splitlines():
            sha, key = line.split('  ', 1)
            if key.startswith('assets/'):
                with z.open('assets/flutter_assets/'+key) as stream:
                    if file_digest(stream, 'sha256').hexdigest() != sha:
                        raise ValueError(key)
        if z.testzip() is not None:
            raise ValueError('APK CRC failed')
    result = ''.join(digest(f)+'  '+f.relative_to(RELEASE).as_posix()+'\n' for f in files)
    (RELEASE/'SHA256SUMS.txt').write_text(result, 'utf8', newline='\n')
    print(result)


if __name__ == '__main__':
    p = argparse.ArgumentParser()
    p.add_argument('target', choices=['windows', 'apple', 'manifest'])
    target = p.parse_args().target
    if target == 'manifest':
        manifest()
    else:
        make(target == 'apple')
