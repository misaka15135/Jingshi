"""Read-only checks for a local release. Python 3.11+, no user data or network."""
from __future__ import annotations
import hashlib
from html.parser import HTMLParser
import json
from pathlib import Path
import re
from urllib.parse import unquote, urlparse
from zipfile import ZipFile

ROOT = Path(__file__).resolve().parents[1]
DIST = ROOT / '发布'


def require(good, label):
    if not good:
        raise ValueError(label)


def file_sha(p):
    with p.open('rb') as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def zip_sha(z, key):
    with z.open(key) as f:
        return hashlib.file_digest(f, 'sha256').hexdigest()


def local_link(page, link):
    ref = urlparse(link)
    if ref.scheme in {'http', 'https', 'mailto'} or not ref.path:
        return
    path = (page.parent / unquote(ref.path)).resolve()
    require(path.is_relative_to(ROOT) and path.exists(), f'{page.name} → {ref.path}')


class Guide(HTMLParser):
    def handle_starttag(self, tag, attrs):
        for k, v in attrs:
            if k in ('src', 'href'):
                local_link(DIST / '开始使用.html', v)


def check_files():
    rows = (DIST / 'SHA256SUMS.txt').read_text('utf8').splitlines()
    require(len(rows) == 3, 'Expected three packages')
    assets = {}
    for line in (ROOT / 'clients' / 'ASSETS.sha256').read_text('utf8').splitlines():
        sha, rel = line.split('  ', 1)
        assets[rel] = sha
        require(file_sha(ROOT/'clients'/rel) == sha, rel)
    require('assets/asr/model.int8.onnx' in assets, 'no ASR')
    for line in rows:
        sha, rel = line.split('  ', 1)
        path = (DIST / rel).resolve()
        require(path.is_relative_to(DIST) and path.is_file(), rel)
        require(file_sha(path) == sha, f'Checksum mismatch {rel}')
        with ZipFile(path) as z:
            keys = set(z.namelist())
            require(len(keys) == len(z.infolist()), f'Duplicate names {rel}')
            for name in keys:
                q = Path(name)
                require(not q.is_absolute() and '..' not in q.parts and q.suffix.lower() not in
                        {'.jks','.pass','.p12','.pfx','.keystore','.mobileprovision','.pptx','.trc','.jsonl'},
                        f'Unexpected entry {name}')
            if rel.startswith('Apple/'):
                for key, expected in assets.items():
                    require(zip_sha(z, '精拾-Apple-M4/'+key) == expected, key)
                require(sum(name.endswith('.command') for name in keys) == 4, 'launchers')
                for item in z.infolist():
                    if item.filename.endswith(('.command','.sh','.dylib')):
                        require((item.external_attr >> 16) & 0o111, item.filename)
                    if item.filename.endswith(('.command', '.sh')):
                        script = z.read(item)
                        require(script.startswith(b'#!/bin/bash\n') and b'\r' not in script, item.filename)
            elif rel.startswith('Android/'):
                for key, expected in assets.items():
                    if key.startswith('assets/'):
                        require(zip_sha(z,'assets/flutter_assets/'+key) == expected, key)
                for abi in ('arm64-v8a','x86_64'):
                    for lib in ('libapp.so','libonnxruntime.so','libflutter.so'):
                        require(f'lib/{abi}/{lib}' in keys, abi + lib)
                require('AndroidManifest.xml' in keys, 'manifest')
            elif rel.startswith('Windows/'):
                for key in ('精拾.exe','_internal/asr/model.int8.onnx','_internal/sample/双语课堂.mp4','使用说明.txt'):
                    require(zip_sha(z,'精拾/'+key) == file_sha(DIST/'Windows'/'精拾'/key), key)
                require(zip_sha(z,'精拾/_internal/asr/model.int8.onnx') == assets['assets/asr/model.int8.onnx'],
                        'Windows model')
            else:
                raise ValueError(rel)
        print('OK',rel,path.stat().st_size)


def check_docs():
    Guide().feed((DIST/'开始使用.html').read_text('utf8'))
    for doc in [ROOT/'README.md',DIST/'使用说明.md',ROOT/'docs'/'里程碑验收.md',ROOT/'clients'/'README.md',
                ROOT/'精拾-规格文档.md',ROOT/'精拾-需求文档.md']:
        for link in re.findall(r'\]\(([^)\n]+)\)',doc.read_text('utf8')):
            local_link(doc, link)
    data = json.loads((ROOT/'docs/里程碑测量数据.json').read_text('utf8'))
    for group in ('windows_live','windows_import','android_live','android_import'):
        require(len(data[group]) == 8, group)
        require(sum(v.get('units',0) for v in data[group].values()) == 415, group)
    for case in ('speech','politics','mix1'):
        for group in ('windows_live','windows_import'):
            action = data[group][case]['events'][0]
            cue = action['cue_s']
            require(action['start_s'] <= cue <= action['end_s'], group + case)
            if group == 'windows_live':
                require(0 <= action['delay_s'] <= 2, group + case)
        for group in ('android_live','android_import'):
            clips = data[group][case]['clips']
            require(any(not v['silent'] and v['start_ms'] <= cue*1000 <= v['end_ms'] for v in clips),
                    group + case)
        require(0 <= data['android_live'][case]['actions'][0]['latency_ms'] <= 2000,case)
    report = json.loads((ROOT/'docs/Windows离线自检.json').read_text('utf8'))
    require(report['ok'] and report['exports'] == [0,5,6], 'offline package self-test')
    print('OK local links, metrics and clip boundaries')


if __name__ == '__main__':
    check_docs()
    check_files()
