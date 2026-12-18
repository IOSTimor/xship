"""Update check and interactive Homebrew upgrade prompt tests."""
import os
from pathlib import Path
import stat
import subprocess
import tempfile
import textwrap
import time
import unittest

REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts/install.sh'


class UpdateCheckTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='xship-update-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.cache = self.root / 'cache' / 'latest_version'
        self.cache.parent.mkdir(parents=True)

        self.flutter_dir = self.root / 'flutter_app'
        (self.flutter_dir / 'ios').mkdir(parents=True)
        (self.flutter_dir / 'pubspec.yaml').write_text('name: demo\n', encoding='utf-8')

        self.mock_bin = self.root / 'mock-bin'
        self.mock_bin.mkdir()
        self.brew_log = self.root / 'brew.log'
        brew = self.mock_bin / 'brew'
        brew.write_text(textwrap.dedent(f'''\
            #!/bin/bash
            echo "$*" >> {str(self.brew_log)!r}
            exit 0
        '''), encoding='utf-8')
        brew.chmod(brew.stat().st_mode | stat.S_IEXEC)

        self.env = {k: v for k, v in os.environ.items() if k not in ('CI', 'XSHIP_NO_UPDATE_CHECK')}
        self.env.update({
            'PATH': f'{self.mock_bin}:{self.env.get("PATH", "")}',
            'SCRIPT_NAME_OVERRIDE': 'xship',
            'REPO_REF': 'v2.3.0',
            'XSHIP_UPDATE_CACHE_FILE': str(self.cache),
            'XSHIP_FORCE_UPDATE_CHECK': '1',
            'XSHIP_UPDATE_NO_REEXEC': '1',
        })

    def write_cache(self, version, ts=None):
        timestamp = int(time.time()) if ts is None else ts
        self.cache.write_text(f'{timestamp}\n{version}\n', encoding='utf-8')

    def test_prompts_when_newer_version_available_and_continues_on_no(self):
        self.write_cache('v2.3.1')
        res = subprocess.run(
            ['bash', str(INSTALLER), 'flutter', str(self.flutter_dir), '--dry-run'],
            cwd=self.root,
            env=self.env,
            input='n\n',
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn('New version of xship available: v2.3.0 -> v2.3.1', res.stderr)
        self.assertIn('Update now via Homebrew', res.stderr)
        self.assertFalse(self.brew_log.exists())
        self.assertIn('Dry run complete.', res.stdout)

    def test_runs_brew_upgrade_when_user_confirms_yes(self):
        self.write_cache('v2.4.0')
        res = subprocess.run(
            ['bash', str(INSTALLER), 'flutter', str(self.flutter_dir), '--dry-run'],
            cwd=self.root,
            env=self.env,
            input='y\n',
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn('Updated xship to v2.4.0.', res.stderr)
        lines = self.brew_log.read_text(encoding='utf-8').splitlines()
        self.assertEqual(lines, ['update', 'upgrade xship'])

    def test_skips_prompt_when_up_to_date_or_disabled(self):
        self.write_cache('v2.3.0')
        same = subprocess.run(
            ['bash', str(INSTALLER), 'flutter', str(self.flutter_dir), '--dry-run'],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(same.returncode, 0, same.stdout + same.stderr)
        self.assertNotIn('New version of xship available', same.stderr)

        self.write_cache('v2.9.0')
        disabled = subprocess.run(
            ['bash', str(INSTALLER), 'flutter', str(self.flutter_dir), '--dry-run'],
            cwd=self.root,
            env=dict(self.env, XSHIP_NO_UPDATE_CHECK='1'),
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(disabled.returncode, 0, disabled.stdout + disabled.stderr)
        self.assertNotIn('New version of xship available', disabled.stderr)

        non_int = subprocess.run(
            ['bash', str(INSTALLER), 'flutter', str(self.flutter_dir), '--non-interactive', '--dry-run'],
            cwd=self.root,
            env=self.env,
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(non_int.returncode, 0, non_int.stdout + non_int.stderr)
        self.assertNotIn('New version of xship available', non_int.stderr)

    def test_version_and_help_also_prompt_for_updates(self):
        self.write_cache('v2.3.3')

        ver = subprocess.run(
            ['bash', str(INSTALLER), '--version'],
            cwd=self.root,
            env=self.env,
            input='n\n',
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(ver.returncode, 0, ver.stdout + ver.stderr)
        self.assertIn('New version of xship available: v2.3.0 -> v2.3.3', ver.stderr)
        self.assertEqual(ver.stdout.strip(), 'xship v2.3.0')

        hlp = subprocess.run(
            ['bash', str(INSTALLER), '--help'],
            cwd=self.root,
            env=self.env,
            input='n\n',
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(hlp.returncode, 0, hlp.stdout + hlp.stderr)
        self.assertIn('New version of xship available: v2.3.0 -> v2.3.3', hlp.stderr)
        self.assertIn('Usage: xship <COMMAND>', hlp.stdout)

    def test_stale_lower_cache_and_version_flag_refresh_from_remote(self):
        tags_file = self.root / 'tags.json'
        tags_file.write_text('[{"name":"v2.4.2"},{"name":"v2.4.1"}]', encoding='utf-8')
        mock_env = dict(self.env, REPO_REF='v2.3.3', XSHIP_UPDATE_CHECK_URL=tags_file.as_uri())

        # Cache contains a version lower than current (v2.3.2 < v2.3.3) -> must refresh
        self.write_cache('v2.3.2')
        res = subprocess.run(
            ['bash', str(INSTALLER), 'flutter', str(self.flutter_dir), '--dry-run'],
            cwd=self.root,
            env=mock_env,
            input='n\n',
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn('New version of xship available: v2.3.3 -> v2.4.2', res.stderr)

        # --version refreshes even when fresh cache equals current version
        self.write_cache('v2.3.3')
        ver = subprocess.run(
            ['bash', str(INSTALLER), '--version'],
            cwd=self.root,
            env=mock_env,
            input='n\n',
            text=True,
            capture_output=True,
            check=False,
        )
        self.assertEqual(ver.returncode, 0, ver.stdout + ver.stderr)
        self.assertIn('New version of xship available: v2.3.3 -> v2.4.2', ver.stderr)

    def test_does_not_loop_when_homebrew_tap_lags_behind_latest_tag(self):
        # Mock an installed xship wrapper that remains on v2.7.0 after `brew upgrade`
        fake_xship = self.mock_bin / 'xship'
        fake_xship.write_text(textwrap.dedent(f'''\
            #!/bin/bash
            export REPO_REF="v2.7.0"
            export SCRIPT_NAME_OVERRIDE="xship"
            exec bash {str(INSTALLER)!r} "$@"
        '''), encoding='utf-8')
        fake_xship.chmod(fake_xship.stat().st_mode | stat.S_IEXEC)

        self.write_cache('v2.7.1')
        loop_env = dict(self.env, REPO_REF='v2.7.0')
        loop_env.pop('XSHIP_UPDATE_NO_REEXEC', None)

        res = subprocess.run(
            [str(fake_xship), 'flutter', str(self.flutter_dir), '--dry-run'],
            cwd=self.root,
            env=loop_env,
            input='y\ny\ny\n',
            text=True,
            capture_output=True,
            timeout=15,
            check=False,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn(
            'Homebrew tap still serves v2.7.0 (latest tag is v2.7.1); continuing with v2.7.0.',
            res.stderr,
        )
        self.assertNotIn('Updated xship to v2.7.1.', res.stderr)
        self.assertEqual(
            self.brew_log.read_text(encoding='utf-8').splitlines(),
            ['update', 'upgrade xship'],
        )
        self.assertIn('Dry run complete.', res.stdout)


if __name__ == '__main__':
    unittest.main()
