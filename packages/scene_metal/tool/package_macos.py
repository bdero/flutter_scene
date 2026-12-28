"""Build and launch a Scene example using Flutter Zero's prebuilt macOS engines."""
import hashlib
import json
import os
from pathlib import Path
import platform
import shutil
import subprocess
import sys
import tempfile
import zlib

# knopp/flutter_zero 2750f4fc9e845f498151c1cb9b2aaab876158361, computed
# using bin/internal/content_aware_hash.sh. Keep all tools on one revision.
ENGINE = 'b62b9c7c4cbc13604b7b1dba48f9cd157e814671'
BASE = 'https://engine.flutter0.dev/flutter_infra_release/flutter/' + ENGINE
METAL = Path(__file__).resolve().parents[1]
CACHE = Path('.dart_tool/flutter_zero') / ENGINE


def fetch(artifact, digest, byte_range=None):
    cmd = ['curl', '-fsSL', '--retry', '2']
    if byte_range:
        cmd.extend(['--range', byte_range])
    data = subprocess.check_output([*cmd, BASE + '/' + artifact])
    if hashlib.sha256(data).hexdigest() != digest:
        raise SystemExit(f'Checksum mismatch for {artifact} {byte_range or ""}')
    return data


def prepare_tools(hot=False):
    cache = CACHE.with_name(ENGINE + '-debug') if hot else CACHE
    if cache.is_dir():
        return cache
    size = 47 if hot else 19
    print(f'Fetching Flutter Zero for Apple Silicon (about {size} MB)…', flush=True)
    CACHE.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=CACHE.parent) as tmp:
        root = Path(tmp) / 'tools'
        root.mkdir()

        def extract(artifact, digest, destination=root, files=()):
            archive = Path(tmp) / 'artifact.zip'
            archive.write_bytes(fetch(artifact, digest))
            subprocess.run(['unzip', '-oq', archive, *files, '-d', destination], check=True)

        # The darwin-x64 framework is universal. The snapshot tool is arm64.
        mode = '' if hot else '-release'
        extract(f'darwin-x64{mode}/FlutterMacOS.framework.zip',
                '9109575227478b6c652163b848f1b42ccded51c13a66a6402de6091ec89991ff' if hot else
                'b7094c2520fa6ccf269f185bea668d778287f27cabbece39c186e64cbfbef9a5',
                Path(tmp), files=['FlutterMacOS.framework.zip'])
        subprocess.run(['unzip', '-oq', Path(tmp) / 'FlutterMacOS.framework.zip',
                        '-d', root / 'FlutterMacOS.framework'], check=True)
        if hot:
            extract('darwin-arm64/artifacts.zip',
                    '4e997148e91f7a472bf48cfc4f7f1c7850d3eec92655fdb4a644f01f0ac0e5cf',
                    files=['frontend_server_aot.dart.snapshot', '*snapshot.bin'])
            extract('flutter_patched_sdk.zip',
                    '7c6f5d3ad37e6fcf92a78a12db8ea1bb7c3b419b1cc7bcaec2dd2551c7776d8e')
        else:
            extract('darwin-arm64-release/artifacts.zip',
                    '8a5235cc90818a264035fc6d89b1ca7738660a1b79410b7c0b8c474a8c7158b8')
            extract('flutter_patched_sdk_product.zip',
                    'f1aaff372192a0f0e60d92582b374dcc26b54b86cab6951a253f79f50d76ac69')
        extract('sky_engine.zip',
                '7af6f31a1ba399293786d11284dcaf0d2e400463fbe7e8e048dcb3c8c51bbd03',
                files=['sky_engine/LICENSE'])

        # The installed Dart front end may not understand Zero's SDK pragmas.
        # Fetch only the required deflate members of its pinned SDK zip. Ranges
        # start after each local file header and must be updated with ENGINE.
        tools = [
            ('dartaotruntime', '2970-2109199',
             '3ec55b9e66bd79e299eb13942fec626143f5b84a1974eba4015ecf41f5618bd8'),
        ]
        if not hot:
            tools.append(('gen_kernel_aot.dart.snapshot', '85151471-90498049',
                          '523e410665fbac7689bad09175677a1b99f273dfda708e4b6e9a5230fc0cbe6b'))
        for name, span, digest in tools:
            compressed = fetch('dart-sdk-darwin-arm64.zip', digest, span)
            (root / name).write_bytes(zlib.decompress(compressed, -15))
        (root / 'dartaotruntime').chmod(0o755)
        root.rename(cache)
    return cache


def bundle_native_assets(frameworks, output, asset_dir):
    # dart run has already executed the packages' native build hooks. Its
    # manifest is JSON with a YAML comment header and temporary absolute paths.
    folder = Path(asset_dir).resolve()
    # execv bypasses the standalone VM's temporary file cleanup. Only
    # consume the per-run directory identified by its explicit VM flag.
    temporary = (folder.parent == Path(tempfile.gettempdir()).resolve()
                 and folder.name.startswith('dart_native_assets_')
                 and (folder / 'native_assets.yaml').is_file())
    manifest_path = (folder if temporary else Path('.dart_tool')) / 'native_assets.yaml'
    manifest = manifest_path.read_text()
    data = json.loads('\n'.join(line for line in manifest.splitlines()
                                if not line.startswith('#')))
    assets = data['native-assets']['macos_arm64']
    for asset, location in assets.items():
        if location[0] != 'absolute':
            raise SystemExit(f'Unsupported native asset location for {asset}')
        source = Path(location[1])
        if (frameworks / source.name).exists():
            raise SystemExit(f'Duplicate native library {source.name}')
        if temporary and source.parent == folder / 'lib':
            shutil.move(source, frameworks / source.name)
        else:
            shutil.copy2(source, frameworks / source.name)
        location[1] = '@executable_path/../Frameworks/' + source.name
    output.write_text(json.dumps(data))
    if temporary:
        manifest_path.unlink()
        for directory in [folder / 'lib', folder]:
            if directory.is_dir() and not any(directory.iterdir()):
                directory.rmdir()


def stage(app, cache, native, asset_dir):
    contents = app / 'Contents'
    frameworks = contents / 'Frameworks'
    resources = contents / 'Resources'
    binary = contents / 'MacOS' / app.stem
    binary.parent.mkdir(parents=True)
    (resources / 'flutter_assets').mkdir(parents=True)
    shutil.copy2('tool/Info.plist', contents / 'Info.plist')
    framework = 'FlutterMacOS.framework'
    shutil.copytree(cache / framework, frameworks / framework, symlinks=True)
    for package in [METAL.parent / 'scene3d', METAL]:
        shutil.copytree(package / 'assets', resources / package.name / 'assets')
    if Path('assets').is_dir():
        shutil.copytree('assets', resources / 'assets')
    licenses = resources / 'Licenses'
    licenses.mkdir()
    shutil.copyfile(cache / 'sky_engine/LICENSE', licenses / 'Engine.txt')
    shutil.copyfile(METAL.parents[1] / 'LICENSE', licenses / 'Scene.txt')
    bundle_native_assets(frameworks, native, asset_dir)
    return binary


def link(binary, assembly=None):
    frameworks = binary.parents[1] / 'Frameworks'
    # The release engine resolves AOT symbols directly in the executable.
    snapshot = [assembly, '-Wl,-exported_symbol,_kDart*'] if assembly else []
    subprocess.run([
        'xcrun', 'clang++', '-std=c++20', '-fobjc-arc', '-mmacosx-version-min=14.0',
        '-O2', f'-F{frameworks}', METAL / 'native/launcher.mm', *snapshot,
        '-Wl,-exported_symbol,_SceneMetal*', '-Wl,-rpath,@executable_path/../Frameworks',
        '-framework', 'AppKit', '-framework', 'QuartzCore', '-framework', 'Metal',
        '-framework', 'FlutterMacOS', '-o', binary,
    ], check=True)


def build(target, asset_dir):
    target.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        work = Path(tmp)
        app = work / target.name
        native = work / 'native.json'
        binary = stage(app, CACHE, native, asset_dir)
        kernel = work / 'main.dill'
        assembly = work / 'app.S'
        print('Compiling the Scene app for Flutter Zero…', flush=True)
        subprocess.run([
            CACHE / 'dartaotruntime', CACHE / 'gen_kernel_aot.dart.snapshot',
            f'--platform={CACHE}/flutter_patched_sdk_product/platform_strong.dill',
            '--target=flutter', '--target-os=macos', '--aot', '-Ddart.vm.product=true',
            '--packages=.dart_tool/package_config.json', f'--native-assets={native}',
            '-o', kernel, 'bin/main.dart',
        ], check=True)
        subprocess.run([CACHE / 'gen_snapshot', '--snapshot_kind=app-aot-assembly',
                        f'--assembly={assembly}', kernel], check=True)
        link(binary, assembly)
        if target.exists():
            target.rename(work / 'previous.app')
        app.rename(target)


if __name__ == '__main__':
    if platform.system() != 'Darwin' or platform.machine() != 'arm64':
        raise SystemExit('The Scene host currently targets Apple Silicon macOS.')
    os.chdir(sys.argv[1])
    target = Path('build') / (sys.argv[2] + '.app')
    args = sys.argv[4:]
    try:
        if '--hot' in args:
            sys.dont_write_bytecode = True
            from hot_reload import run
            args.remove('--hot')
            cache = prepare_tools(hot=True).resolve()
            with tempfile.TemporaryDirectory(dir=CACHE.parent) as tmp:
                work = Path(tmp).resolve()
                native = work / 'native.json'
                binary = stage(work / target.name, cache, native, sys.argv[3])
                link(binary)
                sys.exit(run(cache, native, binary, args))
        prepare_tools()
        build(target, sys.argv[3])
    except KeyboardInterrupt:
        sys.exit(130)
    except (RuntimeError, OSError) as error:
        sys.exit(str(error))
    except subprocess.CalledProcessError as error:
        sys.exit(error.returncode)
    executable = str(target.absolute() / 'Contents/MacOS' / target.stem)
    os.execv(executable, [executable, *args])
