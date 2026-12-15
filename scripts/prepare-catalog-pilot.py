"""Generate an isolated simulator or internal staging customer target with embedded shopping."""
import argparse
import json
from pathlib import Path
import plistlib
import shutil
import subprocess

root = Path(__file__).resolve().parents[1]
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument('directory', type=Path)
mode = parser.add_mutually_exclusive_group()
mode.add_argument('--internal', action='store_true', help='Enable an iPhoneOS archive for staging only.')
mode.add_argument('--winter-preview', action='store_true', help='Use the simulator-only seasonal Categories demo.')
parser.add_argument('--winter-catalog', action='store_true', help='Add a separate winter review to signed-in Categories.')
parser.add_argument('--home', action='store_true', help='Render the published hub layout with shopping products on Home.')
args = parser.parse_args()
work = args.directory.resolve()
if work == root or root in work.parents or not (work / 'main.jsbundle').is_file():
    raise SystemExit('Pass an isolated build directory with a local catalog bundle.')
bundle = (work / 'main.jsbundle').read_bytes()
if (sum((args.winter_preview, args.winter_catalog, args.home)) > 1 or
        args.home != (b'ZooGetHomeCatalog' in bundle) or
        args.winter_catalog != (b'ZooGetInternalCatalog' in bundle) or
        (args.winter_preview or args.winter_catalog) != (b'ZooGetWinterPreview' in bundle)):
    raise SystemExit('Select the mode that matches the bundled catalog entry point.')
ios = root / 'apps/ios'
pods = root / 'apps/mobile/ios/Pods'
frameworks = [
    pods / 'React-Core-prebuilt/React.xcframework',
    pods / 'ReactNativeDependencies/framework/packages/react-native/ReactNativeDependencies.xcframework',
    pods / 'hermes-engine/destroot/Library/Frameworks/universal/hermesvm.xcframework'
]
for index, path in enumerate(frameworks):
    if not path.is_dir():
        raise SystemExit(f'Missing local React Native runtime dependency {path.name}')
    if args.internal:
        marker = pods / path.relative_to(pods).parts[0] / '.last_build_configuration'
        if not marker.is_file() or marker.read_text().strip() != 'Release':
            raise SystemExit(f'Select the Release prebuilt runtime for {path.name} before archiving.')
        libraries = plistlib.loads((path / 'Info.plist').read_bytes())['AvailableLibraries']
        if not any(lib['SupportedPlatform'] == 'ios' and not lib.get('SupportedPlatformVariant') and
                   'arm64' in lib['SupportedArchitectures'] for lib in libraries):
            raise SystemExit(f'Missing iOS device runtime in {path.name}')
        # The prebuilt React archives can extract with non-executable dylibs.
        # Normalize only the disposable copy, before Xcode embeds and signs it.
        copy = work / 'Runtime' / path.name
        shutil.copytree(path, copy, symlinks=True, dirs_exist_ok=True)
        for lib in libraries:
            binary = copy / lib['LibraryIdentifier'] / lib['BinaryPath']
            binary.chmod(0o755)
        frameworks[index] = copy
spec = json.loads(subprocess.check_output([
    'ruby', '-ryaml', '-rjson', '-e', 'puts JSON.generate(YAML.load_file(ARGV[0]))', str(ios / 'project.yml')
]))
for name in ('ZooGet', 'CatalogPilot', 'CatalogPilotUITests', 'scripts'):
    shutil.copytree(ios / name, work / name, dirs_exist_ok=True)
app = spec['targets']['ZooGet']
tests = spec['targets']['ZooGetUITests']
spec['targets'] = {'ZooGet': app, 'ZooGetUITests': tests}
spec['schemes'] = {'ZooGet': {'build': {'targets': {'ZooGet': 'all'}}, 'test': {'targets': ['ZooGetUITests']}}}
if args.internal:
    app['preBuildScripts'].append({
        'name': 'Require customer staging for internal catalog builds',
        'basedOnDependencyAnalysis': False,
        'showEnvVars': False,
        'script': """set -eu
if [ "$PLATFORM_NAME" = iphoneos ]; then
  if [ "$CONFIGURATION" != Release ] ||
     [ "${ZOOGET_SUPABASE_URL:-}" != https://ylmsejecbgavymaqscjt.supabase.co ] ||
     [ -z "${ZOOGET_SUPABASE_PUBLISHABLE_KEY:-}" ] ||
     [ "${ZOOGET_ENABLE_STAGING_EMAIL_SIGN_IN:-}" != 1 ] ||
     [ "${ZOOGET_ENABLE_STAGING_RAZORPAY_CHECKOUT:-}" != 1 ] ||
     [ "${ZOOGET_ENABLE_DELIVERY_ADDRESS:-}" != 1 ] ||
     [ -n "${ZOOGET_PILOT_QUOTE_SUPABASE_URL:-}" ] ||
     [ "${ZOOGET_ENABLE_RAZORPAY_PILOT_CHECKOUT:-0}" != 0 ] ||
     [ "${ZOOGET_ENABLE_PILOT_ORDER_AFTERCARE:-0}" != 0 ] ||
     [ "${ZOOGET_ENABLE_PILOT_ORDER_CANCELLATIONS:-0}" != 0 ]; then
    echo 'error: Embedded Categories is limited to ZooGet internal staging.' >&2
    exit 1
  fi
fi
"""
    })
else:
    spec['settings']['base']['SUPPORTED_PLATFORMS'] = 'iphonesimulator'
app['sources'] += [
    {'path': 'CatalogPilot', 'excludes': ['ZGCatalogView.m']}, {'path': 'CatalogPilot/ZGCatalogView.m', 'compilerFlags': '-fno-modules'},
    {'path': 'main.jsbundle', 'buildPhase': 'resources'},
    {'path': 'assets', 'type': 'folder', 'buildPhase': 'resources'}
]
tests['sources'] = ['CatalogPilotUITests']
conditions = '$(inherited) ZOOGET_CATALOG_PILOT'
if args.winter_preview or args.winter_catalog:
    for name in ('WinterPreview', 'WinterPreviewUITests'):
        shutil.copytree(ios / name, work / name, dirs_exist_ok=True)
    app['sources'].append({'path': 'WinterPreview'})
    tests['sources'] = ['WinterPreviewUITests']
if args.home:
    if b'home-design-v2' not in bundle:
        raise SystemExit('This target requires the Home design v2 renderer.')
    default = subprocess.check_output([
        'node', '--input-type=module', '-e',
        'import { defaultDesign } from "./packages/core/src/store-design.ts"; console.log(JSON.stringify(defaultDesign()))'
    ], cwd=root)
    (work / 'home-default.json').write_bytes(default)
    app['sources'].append({'path': 'home-default.json', 'buildPhase': 'resources'})
    shutil.copytree(ios / 'HomeUITests', work / 'HomeUITests', dirs_exist_ok=True)
    tests['sources'] = ['HomeUITests', {'path': 'home-default.json', 'buildPhase': 'resources'}]
    conditions += ' ZOOGET_HOME_LAYOUT'
if args.winter_catalog:
    conditions += ' ZOOGET_WINTER_CATALOG'
if args.winter_preview:
    app['settings']['base']['PRODUCT_BUNDLE_IDENTIFIER'] = 'app.zooget.customer.winterpreview'
    app['info']['properties']['CFBundleDisplayName'] = 'ZooGet Preview'
    conditions += ' ZOOGET_WINTER_PREVIEW'
app['dependencies'] += [{'framework': str(f), 'embed': True} for f in frameworks]
app['settings']['base'].update({
    'GCC_PREPROCESSOR_DEFINITIONS': ['$(inherited)', 'ZOOGET_CATALOG_PILOT=1'],
    'SWIFT_ACTIVE_COMPILATION_CONDITIONS': conditions,
    'SWIFT_OBJC_BRIDGING_HEADER': 'CatalogPilot/CatalogPilot-Bridging-Header.h',
    'HEADER_SEARCH_PATHS': ['$(inherited)', str(pods / 'React-Core-prebuilt/Headers')],
    'OTHER_LDFLAGS': ['$(inherited)', '-ObjC']
})
(work / 'pilot.json').write_text(json.dumps(spec))
subprocess.run(['xcodegen', 'generate', '--spec', 'pilot.json'], cwd=work, check=True)
lock = Path('ZooGet.xcodeproj/project.xcworkspace/xcshareddata/swiftpm/Package.resolved')
(work / lock).parent.mkdir(parents=True, exist_ok=True)
shutil.copy2(ios / lock, work / lock)
