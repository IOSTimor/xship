"""Tests for xship bump, xship ship (.xship.yml presets), and xship init-ci."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts/install.sh'


class ShipBumpCiTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='xship-v25-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.env = {
            k: v for k, v in os.environ.items()
            if not k.startswith(('PGYER_', 'XSHIP_NOTIFY', 'XSHIP_FEISHU', 'XSHIP_BARK', 'CI'))
        }
        self.env['SCRIPT_NAME_OVERRIDE'] = 'xship'

    def run_xship(self, *args, cwd=None, env=None):
        run_env = dict(self.env)
        if env:
            run_env.update(env)
        return subprocess.run(
            ['bash', str(INSTALLER), *map(str, args)],
            cwd=cwd or self.root,
            env=run_env,
            text=True,
            capture_output=True,
            check=False,
        )

    def test_bump_flutter_android_and_ios(self):
        # 1. Flutter pubspec.yaml
        flutter_dir = self.root / 'flutter_app'
        flutter_dir.mkdir()
        pubspec = flutter_dir / 'pubspec.yaml'
        pubspec.write_text('name: demo\nversion: 1.2.3+45\n', encoding='utf-8')

        dry = self.run_xship('bump', 'patch', str(flutter_dir), '--dry-run', '--json')
        self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
        dry_data = json.loads(dry.stdout)
        self.assertEqual(dry_data['after_version'], '1.2.4')
        self.assertEqual(dry_data['after_build'], 46)
        self.assertIn('version: 1.2.3+45', pubspec.read_text(encoding='utf-8'))

        real = self.run_xship('bump', 'build', str(flutter_dir))
        self.assertEqual(real.returncode, 0, real.stdout + real.stderr)
        self.assertIn('version: 1.2.3+46', pubspec.read_text(encoding='utf-8'))

        # 2. Android build.gradle.kts
        android_dir = self.root / 'android_app'
        (android_dir / 'app').mkdir(parents=True)
        (android_dir / 'gradlew').write_text('#!/bin/sh\n', encoding='utf-8')
        gradle = android_dir / 'app' / 'build.gradle.kts'
        gradle.write_text('android {\n  defaultConfig {\n    versionCode = 10\n    versionName = "2.0.1"\n  }\n}\n', encoding='utf-8')

        res_and = self.run_xship('bump', 'minor', str(android_dir))
        self.assertEqual(res_and.returncode, 0, res_and.stdout + res_and.stderr)
        updated_gradle = gradle.read_text(encoding='utf-8')
        self.assertIn('versionCode = 11', updated_gradle)
        self.assertIn('versionName = "2.1.0"', updated_gradle)

        # 3. iOS project.pbxproj
        ios_dir = self.root / 'ios_app'
        (ios_dir / 'Demo.xcodeproj').mkdir(parents=True)
        pbx = ios_dir / 'Demo.xcodeproj' / 'project.pbxproj'
        pbx.write_text('MARKETING_VERSION = 3.1.0;\nCURRENT_PROJECT_VERSION = 7;\n', encoding='utf-8')

        res_ios = self.run_xship('bump', 'major', str(ios_dir))
        self.assertEqual(res_ios.returncode, 0, res_ios.stdout + res_ios.stderr)
        updated_pbx = pbx.read_text(encoding='utf-8')
        self.assertIn('MARKETING_VERSION = 4.0.0;', updated_pbx)
        self.assertIn('CURRENT_PROJECT_VERSION = 8;', updated_pbx)

    def test_ship_init_list_and_dry_run_preset(self):
        flutter_dir = self.root / 'ship_flutter'
        (flutter_dir / 'ios').mkdir(parents=True)
        (flutter_dir / 'android').mkdir(parents=True)
        (flutter_dir / 'pubspec.yaml').write_text('name: ship_demo\nversion: 1.0.0+1\n', encoding='utf-8')

        init_res = self.run_xship('ship', '--init', str(flutter_dir))
        self.assertEqual(init_res.returncode, 0, init_res.stdout + init_res.stderr)
        cfg = flutter_dir / '.xship.yml'
        self.assertTrue(cfg.is_file())

        # Second init without --force fails
        dup = self.run_xship('ship', '--init', str(flutter_dir))
        self.assertNotEqual(dup.returncode, 0)
        self.assertIn('already exists', dup.stderr)

        # --list shows uat and prod
        lst = self.run_xship('ship', '--list', str(flutter_dir))
        self.assertEqual(lst.returncode, 0, lst.stdout + lst.stderr)
        self.assertIn('uat', lst.stdout)
        self.assertIn('prod', lst.stdout)

        # ship uat --bump build --dry-run executes full plan without modifying files
        run_res = self.run_xship('ship', 'uat', str(flutter_dir), '--bump', 'build', '--non-interactive', '--dry-run')
        self.assertEqual(run_res.returncode, 0, run_res.stdout + run_res.stderr)
        self.assertIn('xship ship: uat (flutter)', run_res.stdout)
        self.assertIn('Would bump flutter version', run_res.stdout)
        self.assertIn('Host guards: forbid=dev.example.com', run_res.stdout)
        self.assertIn('Dry run: would upload to Pgyer only after host guards pass', run_res.stdout)

    def test_init_ci_generates_github_gitlab_and_azure_templates(self):
        proj = self.root / 'ci_project'
        proj.mkdir()
        (proj / '.xship.yml').write_text('presets:\n  uat:\n    type: ios\n', encoding='utf-8')

        gh = self.run_xship('init-ci', 'github', str(proj))
        self.assertEqual(gh.returncode, 0, gh.stdout + gh.stderr)
        gh_file = proj / '.github/workflows/xship-release.yml'
        self.assertTrue(gh_file.is_file())
        self.assertIn('xship ship uat . --non-interactive', gh_file.read_text(encoding='utf-8'))

        gl = self.run_xship('init-ci', 'gitlab', str(proj), '--preset', 'prod')
        self.assertEqual(gl.returncode, 0, gl.stdout + gl.stderr)
        gl_file = proj / '.gitlab-ci.xship.yml'
        self.assertIn('xship ship prod . --non-interactive', gl_file.read_text(encoding='utf-8'))

        az = self.run_xship('init-ci', 'azure', str(proj), '--dry-run')
        self.assertEqual(az.returncode, 0, az.stdout + az.stderr)
        self.assertIn('PGYER_API_KEY', az.stdout)
        self.assertFalse((proj / 'azure-pipelines.xship.yml').exists())


if __name__ == '__main__':
    unittest.main()
