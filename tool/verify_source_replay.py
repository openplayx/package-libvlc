#!/usr/bin/env python3
"""Replay native source preparation from pinned clean local clones.

Never applies the archived patches and never creates Git worktrees. Requires
local pinned upstream objects and checksum-verified AOSP cpu-features inputs.
This verifies source preparation, not all platform binaries or native SDKs.
"""
import argparse
import hashlib
import importlib.util
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


def digest(data):
    return hashlib.sha256(data).hexdigest()


def run(args, cwd=None):
    result = subprocess.run(args, cwd=cwd, capture_output=True, text=True)
    if result.returncode:
        raise RuntimeError(f'{args[0]} failed: {(result.stdout + result.stderr)[-1600:]}')
    return result.stdout


def source_state(root, snapshots, additional=()):
    state = {}
    for snapshot in snapshots:
        items = snapshot['files'] + [dict(path=f['path'], sha256=f['expected_sha256'])
                                     for f in additional if f['snapshot'] == snapshot['name']]
        for item in items:
            path = root / snapshot['source_directory'] / item['path']
            key = snapshot['name'], item['path']
            if path.is_symlink():
                state[key] = ('symlink', os.readlink(path))
            elif path.is_file():
                state[key] = ('file', digest(path.read_bytes()), bool(path.stat().st_mode & 0o111))
            else:
                state[key] = ('absent',)
    return state


def verify(repo, archive, report_path):
    manifest = json.loads((archive / 'manifest.json').read_text())
    snapshots = manifest['snapshots']
    corrections_path = archive / 'replay-expectations.json'
    expectations = json.loads(corrections_path.read_text()) if corrections_path.exists() else {}
    corrections = expectations.get('corrections', [])
    additional = expectations.get('additional_files', [])
    overrides = {(c['snapshot'], c['path']): c for c in corrections}
    files = {(s['name'], f['path']): f for s in snapshots for f in s['files']}
    for key, correction in overrides.items():
        if key not in files or files[key].get('sha256') != correction['archived_sha256']:
            raise RuntimeError(f'Correction does not match archived source: {key}')
    pins = dict(re.findall(r'^(\w+)=([^\s#]+)', (repo / 'tool/vlc-sources.env').read_text(), re.M))
    pin_keys = {'libvlcjni-build': 'LIBVLCJNI_REVISION', 'libvlcjni-vlc': 'ANDROID_VLC_REVISION',
                'vlc-linux-arm64': 'VLC_REVISION', 'vlckit-build': 'VLCKIT_REVISION',
                'vlckit-vlc': 'VLC_REVISION'}
    for snapshot in snapshots:
        if snapshot['base_revision'] != pins[pin_keys[snapshot['name']]]:
            raise RuntimeError('Snapshot base no longer matches current build pins')
        if digest((archive / snapshot['patch']).read_bytes()) != snapshot['patch_sha256']:
            raise RuntimeError('Archived patch checksum mismatch')
    desktop_entry = (repo / 'tool/build_libvlc.sh').read_text()
    apple_entry = (repo / 'tool/ensure_vlckit_apple.sh').read_text()
    desktop_commands = ['python3 "$root/tool/patch_vlc_contrib.py" "$src"',
                        'python3 "$root/tool/patch_vlc_vmem.py" "$src"',
                        '(cd "$src/extras/tools"']
    apple_commands = ['for patch in "$src"/libvlc/patches/*.patch "$root"/tool/patches/*.patch',
                      'git -C "$src/libvlc/vlc" apply "$patch"',
                      'python3 "$root/tool/patch_vlckit.py" "$src"',
                      'bash buildMobileVLCKit.sh']
    for entry, commands in [(desktop_entry, desktop_commands), (apple_entry, apple_commands)]:
        positions = [entry.index(command) for command in commands]
        if positions != sorted(positions):
            raise RuntimeError('Build entry preparation order changed')
    for item in additional:
        snapshot = next(s for s in snapshots if s['name'] == item['snapshot'])
        base = run(['git', 'show', snapshot['base_revision'] + ':' + item['path']],
                   cwd=repo / snapshot['source_directory']).encode()
        if digest(base) != item['base_sha256'] or (item['snapshot'], item['path']) in files:
            raise RuntimeError('Additional recipe expectation does not match pinned base')
    original = source_state(repo, snapshots, additional)
    results = []
    with tempfile.TemporaryDirectory(prefix='opx-source-replay-') as directory:
        package = Path(directory) / 'package-libvlc'
        (package / 'third_party').mkdir(parents=True)
        shutil.copytree(repo / 'tool', package / 'tool',
                        ignore=shutil.ignore_patterns('__pycache__', 'source-snapshots'))
        by_name = {s['name']: s for s in snapshots}
        for snapshot in snapshots:
            source, target = repo / snapshot['source_directory'], package / snapshot['source_directory']
            target.parent.mkdir(parents=True, exist_ok=True)
            run(['git', 'cat-file', '-e', snapshot['base_revision'] + '^{commit}'], cwd=source)
            run(['git', 'clone', '--shared', '--quiet', '--no-checkout', str(source), str(target)])
            run(['git', '-c', 'core.hooksPath=/dev/null', 'checkout', '--quiet', '--detach',
                 snapshot['base_revision']], cwd=target)
            if run(['git', 'status', '--porcelain', '--untracked-files=normal'], cwd=target).strip():
                raise RuntimeError('Clone is not pristine: ' + snapshot['name'])
        print('Checked out all five pristine pinned sources', flush=True)
        spec = importlib.util.spec_from_file_location('android_patch', package / 'tool/patch_libvlc_android.py')
        android = importlib.util.module_from_spec(spec)
        spec.loader.exec_module(android)
        features = package / 'third_party/android-cpufeatures'
        features.mkdir()
        for name, expected in android.CPU_FEATURES_SHA256.items():
            source = repo / 'third_party/android-cpufeatures' / name
            if digest(source.read_bytes()) != expected:
                raise RuntimeError('Missing or unverified local AOSP input: ' + name)
            shutil.copy2(source, features / name)
        kit = package / by_name['vlckit-build']['source_directory']
        apple_vlc = package / by_name['vlckit-vlc']['source_directory']
        desktop = package / by_name['vlc-linux-arm64']['source_directory']
        # The Apple entry point guards this upstream series with a patch stamp.
        patches = [*sorted((kit / 'libvlc/patches').glob('*.patch')),
                   *sorted((package / 'tool/patches').glob('*.patch'))]
        for patch in patches:
            run(['git', 'apply', str(patch)], cwd=apple_vlc)

        def prepare():
            # Use the actual Android entry point, including its upstream series.
            run(['bash', str(package / 'tool/prepare_libvlc_android.sh')])
            # Remaining source-preparation commands follow the Apple/desktop
            # entry points; SDK selection and C/C++ compilation are not run.
            run(['python3', str(package / 'tool/patch_vlckit.py'), str(kit)])
            for script in ['patch_vlc_contrib.py', 'patch_vlc_vmem.py']:
                run(['python3', str(package / 'tool' / script), str(desktop)])

        prepare()
        first = source_state(package, snapshots, additional)
        prepare()
        if source_state(package, snapshots, additional) != first:
            raise RuntimeError('Repeated source preparation is not idempotent')
        print('Repeated preparation is idempotent', flush=True)
        for snapshot in snapshots:
            matched, relocated, corrected, failures = 0, [], [], []
            items = snapshot['files'] + [dict(path=f['path'], sha256=f['expected_sha256'])
                                         for f in additional if f['snapshot'] == snapshot['name']]
            for item in items:
                key = snapshot['name'], item['path']
                correction = overrides.get(key)
                path = package / snapshot['source_directory'] / item['path']
                if item.get('deleted'):
                    good = not path.exists() and not path.is_symlink()
                elif 'symlink' in item:
                    good = path.is_symlink() and os.readlink(path) == item['symlink']
                else:
                    data = path.read_bytes() if path.is_file() else None
                    expected = correction['expected_sha256'] if correction else item['sha256']
                    good = data is not None and digest(data) == expected
                    if data is not None and not good and key == ('libvlcjni-vlc', 'contrib/src/vpx/rules.mak'):
                        patch = (archive / snapshot['patch']).read_text()
                        old = re.search(r'^\+OPX_CPUFEATURES_DIR := (.+)$', patch, re.M)
                        generated = f'OPX_CPUFEATURES_DIR := {features.as_posix()}'.encode()
                        if old and data.count(generated) == 1:
                            normalized = data.replace(generated, f'OPX_CPUFEATURES_DIR := {old.group(1)}'.encode())
                            good = digest(normalized) == expected
                            if good:
                                relocated.append(item['path'])
                if good:
                    matched += 1
                    if correction:
                        corrected.append(item['path'])
                else:
                    failures.append(item['path'])
            cache = package / snapshot['source_directory']
            changed = set(run(['git', 'diff', '--name-only', '-z', 'HEAD'], cwd=cache).split('\0'))
            untracked = run(['git', 'ls-files', '--others', '--exclude-standard', '-z'], cwd=cache).split('\0')
            changed.update(p for p in untracked if p and not p.startswith('.opx'))
            changed.discard('')
            extra = sorted(changed - {f['path'] for f in items})
            if extra:
                raise RuntimeError(f"Unverified source changes in {snapshot['name']}: {extra}")
            result = {'name': snapshot['name'], 'matched': matched, 'expected': len(items),
                      'relocated_paths': relocated, 'corrected_paths': corrected, 'mismatches': failures}
            results.append(result)
            print(f"{snapshot['name']}: {matched}/{len(items)}", flush=True)
    if source_state(repo, snapshots, additional) != original:
        raise RuntimeError('Existing source caches changed during validation')
    report = {'scope': 'Clean pinned source preparation; no native compilation',
              'matched': sum(r['matched'] for r in results),
              'expected': sum(r['expected'] for r in results), 'results': results,
              'repeated_preparation_idempotent': True, 'existing_build_caches_unchanged': True,
              'git_worktree_used': False, 'native_compilation_run': False,
              'normalization': 'One verified AOSP cpu-features directory assignment is relocated.',
              'corrections': corrections, 'additional_files': additional,
              'archived_expected': sum(len(s['files']) for s in snapshots),
              'additional_expected': len(additional),
              'preparation_inputs_sha256': {
                  name: digest((repo / 'tool' / name).read_bytes()) for name in [
                      'vlc-sources.env', 'native_common.sh', 'prepare_libvlc_android.sh',
                      'patch_libvlc_android.py', 'patch_vlc_contrib.py', 'patch_vlc_vmem.py',
                      'patch_vlckit.py', 'build_libvlc.sh', 'ensure_vlckit_apple.sh']}}
    report_path.parent.mkdir(parents=True, exist_ok=True)
    report_path.write_text(json.dumps(report, indent=2) + '\n')
    print(f"Result: {report['matched']}/{report['expected']}; {report_path}", flush=True)
    return report['matched'] == report['expected']


def main():
    repo = Path(__file__).resolve().parent.parent
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument('--archive', type=Path, default=repo / 'tool/source-snapshots/2026-12-07')
    parser.add_argument('--report', type=Path, default=repo / 'build/source-replay-report.json')
    args = parser.parse_args()
    return 0 if verify(repo, args.archive.resolve(), args.report.resolve()) else 1


if __name__ == '__main__':
    raise SystemExit(main())
