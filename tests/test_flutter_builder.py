"""Standalone Flutter IPA builder tests. Flutter is replaced with executable fixtures."""
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts/install.sh'
BUILDER = REPO / 'scripts/build_flutter.rb'


class FlutterBuilderTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='xship-flutter-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.app = self.root / 'Flutter App'
        (self.app / 'ios').mkdir(parents=True)
        (self.app / 'android').mkdir(parents=True)
        (self.app / 'pubspec.yaml').write_text('name: flutter_app\n')
        self.bin = self.root / 'bin'
        self.bin.mkdir()
        self.calls = self.root / 'flutter_calls.jsonl'
        self.executable('flutter', '''import json, os, sys
from pathlib import Path
args = sys.argv[1:]
with Path(os.environ['FLUTTER_CALLS']).open('a') as f:
    f.write(json.dumps({'args': args, 'cwd': os.getcwd(), 'developer_dir': os.environ.get('DEVELOPER_DIR')}) + '\\n')
if os.environ.get('FAIL_STEP') and args and args[0] == os.environ['FAIL_STEP']:
    sys.exit(2)
if args[:2] == ['build', 'ipa'] and not os.environ.get('MISSING_IPA'):
    ipa = Path.cwd() / 'build/ios/ipa/Runner.ipa'
    ipa.parent.mkdir(parents=True, exist_ok=True)
    ipa.write_bytes(b'fixture flutter ipa')
if args[:2] == ['build', 'apk'] and not os.environ.get('MISSING_APK'):
    apk_dir = Path.cwd() / 'build/app/outputs/flutter-apk'
    apk_dir.mkdir(parents=True, exist_ok=True)
    if '--split-per-abi' in args:
        (apk_dir / 'app-armeabi-v7a-release.apk').write_bytes(b'fixture apk v7a')
        (apk_dir / 'app-arm64-v8a-release.apk').write_bytes(b'fixture apk v8a')
    else:
        (apk_dir / 'app-release.apk').write_bytes(b'fixture flutter apk')
if args[:2] == ['build', 'appbundle']:
    aab = Path.cwd() / 'build/app/outputs/bundle/release/app-release.aab'
    aab.parent.mkdir(parents=True, exist_ok=True)
    aab.write_bytes(b'fixture flutter aab')
''')
        self.executable('fvm', '''import json, os, sys
from pathlib import Path
args = sys.argv[1:]
with Path(os.environ['FLUTTER_CALLS']).open('a') as f:
    f.write(json.dumps({'tool': 'fvm', 'args': args, 'cwd': os.getcwd()}) + '\\n')
if args[:3] == ['flutter', 'build', 'ipa']:
    ipa = Path.cwd() / 'build/ios/ipa/FvmRunner.ipa'
    ipa.parent.mkdir(parents=True, exist_ok=True)
    ipa.write_bytes(b'fixture fvm ipa')
''')
        self.env = dict(
            os.environ,
            PATH=str(self.bin) + os.pathsep + os.environ['PATH'],
            FLUTTER_CALLS=str(self.calls),
            SCRIPT_NAME_OVERRIDE='xship',
        )

    def executable(self, name, code):
        path = self.bin / name
        path.write_text('#!' + sys.executable + '\n' + code)
        path.chmod(0o755)

    def run_cli(self, *args, env=None, cwd=None):
        return subprocess.run(
            ['bash', str(INSTALLER), 'flutter', *map(str, args)],
            cwd=cwd or self.app,
            env=env or self.env,
            text=True,
            capture_output=True,
            timeout=30,
        )

    def recorded_calls(self):
        if not self.calls.exists():
            return []
        return [json.loads(line) for line in self.calls.read_text().splitlines() if line.strip()]

    def test_help_prints_xship_flutter_usage(self):
        result = self.run_cli('--help', cwd=self.root)
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('Usage: xship flutter', result.stdout)
        self.assertEqual(self.recorded_calls(), [])

    def test_ci_build_forwards_all_flutter_flags_and_exports_ipa(self):
        define_file = self.app / 'env.json'
        define_file.write_text('{"ENV":"prod"}\n')
        out_dir = self.root / 'artifacts'
        result = self.run_cli(
            self.app,
            '--clean',
            '--export-method', 'app-store',
            '--flavor', 'prod',
            '--target', 'lib/main_prod.dart',
            '--build-name', '2.1.0',
            '--build-number', '88',
            '--dart-define', 'API_ENV=prod',
            '--dart-define', 'FEATURE_FLAG=true',
            '--dart-define-from-file', 'env.json',
            '--output-dir', out_dir,
        )
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = self.recorded_calls()
        self.assertEqual([c['args'][:2] for c in calls], [['clean'], ['pub', 'get'], ['build', 'ipa']])
        build_args = calls[2]['args']
        self.assertIn('--release', build_args)
        self.assertIn('--export-method=app-store', build_args)
        self.assertIn('--flavor', build_args)
        self.assertIn('prod', build_args)
        self.assertIn('--target', build_args)
        self.assertIn('lib/main_prod.dart', build_args)
        self.assertIn('--build-name=2.1.0', build_args)
        self.assertIn('--build-number=88', build_args)
        self.assertIn('--dart-define=API_ENV=prod', build_args)
        self.assertIn('--dart-define=FEATURE_FLAG=true', build_args)
        self.assertIn(f'--dart-define-from-file={define_file}', build_args)
        self.assertTrue((out_dir / 'Runner.ipa').is_file())
        self.assertIn('IPA exported:', result.stdout)

    def test_dry_run_never_invokes_flutter(self):
        result = self.run_cli('--export-method', 'ad-hoc', '--dry-run')
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertIn('flutter pub get', result.stdout)
        self.assertIn('ad-hoc', result.stdout)
        self.assertIn('build ipa --release', result.stdout)
        self.assertEqual(self.recorded_calls(), [])

    def test_export_options_plist_and_skip_pub_get_and_fvm(self):
        plist = self.app / 'ios/ExportOptions.plist'
        plist.write_text('<plist/>')
        result = self.run_cli('--fvm', '--skip-pub-get', '--export-options-plist', 'ios/ExportOptions.plist')
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        calls = self.recorded_calls()
        self.assertEqual(len(calls), 1)
        self.assertEqual(calls[0]['tool'], 'fvm')
        self.assertIn(f'--export-options-plist={plist}', calls[0]['args'])
        self.assertNotIn('--export-method=development', calls[0]['args'])
        self.assertTrue((self.app / 'build/ipa/FvmRunner.ipa').is_file())

    def test_rejects_conflicting_flags_and_non_flutter_directory(self):
        plist = self.app / 'ExportOptions.plist'
        plist.write_text('<plist/>')
        for bad_args in [
            ('--export-method', 'app-store', '--export-options-plist', str(plist)),
            ('--fvm', '--flutter-bin', str(self.bin / 'flutter')),
        ]:
            result = self.run_cli(*bad_args)
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(self.recorded_calls(), [])

        not_flutter = self.root / 'PlainDir'
        not_flutter.mkdir()
        result = self.run_cli(not_flutter)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('pubspec.yaml', result.stderr)

    def test_fails_when_flutter_exits_nonzero_or_no_ipa_generated(self):
        result = self.run_cli(env=dict(self.env, FAIL_STEP='build'))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('Command failed', result.stderr)

        result = self.run_cli(env=dict(self.env, MISSING_IPA='1'))
        self.assertNotEqual(result.returncode, 0)
        self.assertIn('no .ipa file was found', result.stderr)

    def test_xcode_selector_sets_developer_dir_without_touching_global_select(self):
        apps_dir = self.root / 'Applications'
        xcode26 = apps_dir / 'Xcode-26.3.app/Contents/Developer'
        xcode27 = apps_dir / 'Xcode-27.2.app/Contents/Developer'
        xcode26.mkdir(parents=True)
        xcode27.mkdir(parents=True)
        env = dict(self.env, XSHIP_XCODE_APPS_DIR=str(apps_dir))

        result = self.run_cli('--xcode', '26', '--skip-pub-get', env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertIn(f'Xcode: {xcode26}', result.stdout)
        self.assertEqual(self.recorded_calls()[-1]['developer_dir'], str(xcode26))

        result = self.run_cli('--xcode', str(apps_dir / 'Xcode-27.2.app'), '--skip-pub-get', env=env)
        self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
        self.assertEqual(self.recorded_calls()[-1]['developer_dir'], str(xcode27))

        result = self.run_cli('--xcode', '99', env=env)
        self.assertNotEqual(result.returncode, 0)
        self.assertIn("No Xcode matching '99'", result.stderr)

    def test_multiple_xcode_prompts_interactively_and_skips_in_non_interactive(self):
        apps_dir = self.root / 'Applications'
        xcode16 = apps_dir / 'Xcode-16.4.app' / 'Contents' / 'Developer'
        xcode26 = apps_dir / 'Xcode-26.app' / 'Contents' / 'Developer'
        xcode16.mkdir(parents=True)
        xcode26.mkdir(parents=True)

        env = dict(self.env, XSHIP_XCODE_APPS_DIR=str(apps_dir), XSHIP_FORCE_XCODE_PROMPT='1')
        env.pop('DEVELOPER_DIR', None)
        env.pop('CI', None)

        # Interactive prompt selects option 2 (Xcode-26.app)
        res = subprocess.run(
            ['bash', str(INSTALLER), 'flutter', str(self.app), '--dry-run'],
            cwd=self.root,
            env=env,
            input='2\n',
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn('Multiple Xcode versions found:', res.stdout)
        self.assertIn('Xcode-16.4.app', res.stdout)
        self.assertIn('Xcode-26.app', res.stdout)
        self.assertIn(f'Xcode: {xcode26}', res.stdout)

        # --non-interactive never prompts
        non_int = subprocess.run(
            ['bash', str(INSTALLER), 'flutter', str(self.app), '--non-interactive', '--dry-run'],
            cwd=self.root,
            env=env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(non_int.returncode, 0, non_int.stdout + non_int.stderr)
        self.assertNotIn('Multiple Xcode versions found:', non_int.stdout)

    def test_android_apk_and_appbundle_builds(self):
        # Android-only project without ios/ succeeds and skips Xcode prompt
        android_only = self.root / 'AndroidOnlyApp'
        (android_only / 'android').mkdir(parents=True)
        (android_only / 'pubspec.yaml').write_text('name: android_only\n')

        res = self.run_cli(
            str(android_only), '--platform', 'android', '--flavor', 'qa',
            '--build-name', '1.5.0', '--build-number', '9', '--skip-pub-get',
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        exported_apk = android_only / 'build/apk/app-release.apk'
        self.assertTrue(exported_apk.is_file())
        calls = self.recorded_calls()
        self.assertEqual(calls[-1]['args'][:3], ['build', 'apk', '--release'])
        self.assertIn('--flavor', calls[-1]['args'])
        self.assertIn('--build-name=1.5.0', calls[-1]['args'])
        self.assertIsNone(calls[-1]['developer_dir'])

        # Split-per-abi exports multiple APKs
        split_out = self.root / 'split-apks'
        split_res = self.run_cli(
            str(android_only), '--platform', 'android', '--split-per-abi',
            '--skip-pub-get', '--output-dir', str(split_out),
        )
        self.assertEqual(split_res.returncode, 0, split_res.stdout + split_res.stderr)
        self.assertTrue((split_out / 'app-armeabi-v7a-release.apk').is_file())
        self.assertTrue((split_out / 'app-arm64-v8a-release.apk').is_file())

        # AppBundle format exports .aab and rejects --pgyer
        aab_bad = self.run_cli(
            str(android_only), '--platform', 'android', '--android-format', 'appbundle',
            '--pgyer', '--dry-run', env=dict(self.env, PGYER_API_KEY='k'),
        )
        self.assertNotEqual(aab_bad.returncode, 0)
        self.assertIn('Cannot upload an Android App Bundle (.aab) to Pgyer', aab_bad.stderr)

        aab_res = self.run_cli(
            str(android_only), '--platform', 'android', '--android-format', 'appbundle', '--skip-pub-get',
        )
        self.assertEqual(aab_res.returncode, 0, aab_res.stdout + aab_res.stderr)
        self.assertTrue((android_only / 'build/appbundle/app-release.aab').is_file())

    def test_dual_platform_all_builds_both_ipa_and_apk(self):
        out_dir = self.root / 'dual-out'
        res = self.run_cli(
            '--platform', 'all', '--export-method', 'ad-hoc',
            '--skip-pub-get', '--output-dir', str(out_dir),
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertTrue((out_dir / 'Runner.ipa').is_file())
        self.assertTrue((out_dir / 'app-release.apk').is_file())
        calls = self.recorded_calls()
        self.assertEqual(len(calls), 2)
        self.assertEqual(calls[0]['args'][:3], ['build', 'ipa', '--release'])
        self.assertEqual(calls[1]['args'][:3], ['build', 'apk', '--release'])


if __name__ == '__main__':
    unittest.main(verbosity=2)
