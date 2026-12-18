import json
import os
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts' / 'install.sh'


class SkillCommandTests(unittest.TestCase):
    def run_skill(self, *args, home, extra_env=None):
        env = os.environ.copy()
        env['HOME'] = str(home)
        env['XSHIP_NO_UPDATE_CHECK'] = '1'
        if extra_env:
            env.update(extra_env)
        return subprocess.run(
            ['bash', str(INSTALLER), 'skill', *args],
            cwd=str(REPO),
            env=env,
            capture_output=True,
            text=True,
            check=False,
        )

    def test_auto_install_symlinks_detected_dirs_and_reports_status(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            home = Path(tmpdir)
            (home / '.gemini' / 'config').mkdir(parents=True)
            (home / '.agents').mkdir(parents=True)

            dry = self.run_skill('install', '--dry-run', '--json', home=home)
            self.assertEqual(dry.returncode, 0, dry.stdout + dry.stderr)
            dry_data = json.loads(dry.stdout)
            self.assertTrue(dry_data['dry_run'])
            self.assertEqual({r['target'] for r in dry_data['results']}, {'gemini', 'agents'})
            self.assertFalse((home / '.gemini' / 'config' / 'skills' / 'xship').exists())

            res = self.run_skill('install', '--json', home=home)
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            data = json.loads(res.stdout)
            self.assertEqual(data['mode'], 'symlink')
            self.assertEqual({r['action'] for r in data['results']}, {'installed'})

            gemini_link = home / '.gemini' / 'config' / 'skills' / 'xship'
            agents_link = home / '.agents' / 'skills' / 'xship'
            self.assertTrue(gemini_link.is_symlink())
            self.assertTrue((gemini_link / 'SKILL.md').is_file())
            self.assertTrue(agents_link.is_symlink())

            # Re-running is idempotent
            again = self.run_skill('install', '--json', home=home)
            self.assertEqual(again.returncode, 0, again.stdout + again.stderr)
            self.assertEqual({r['action'] for r in json.loads(again.stdout)['results']}, {'unchanged'})

            status = self.run_skill('status', '--json', home=home)
            self.assertEqual(status.returncode, 0, status.stdout + status.stderr)
            targets = {t['target']: t['status'] for t in json.loads(status.stdout)['targets']}
            self.assertEqual(targets['gemini'], 'linked')
            self.assertEqual(targets['agents'], 'linked')
            self.assertEqual(targets['codex'], 'missing')

            uninst = self.run_skill('uninstall', '--target', 'all', '--json', home=home)
            self.assertEqual(uninst.returncode, 0, uninst.stdout + uninst.stderr)
            self.assertFalse(gemini_link.exists() or gemini_link.is_symlink())
            self.assertFalse(agents_link.exists() or agents_link.is_symlink())

    def test_copy_and_force_overwrite_existing_directory(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            home = Path(tmpdir)
            codex_dest = home / '.codex' / 'skills' / 'xship'
            codex_dest.mkdir(parents=True)
            (codex_dest / 'SKILL.md').write_text('old', encoding='utf-8')

            skipped = self.run_skill('install', '--target', 'codex', '--json', home=home)
            self.assertEqual(skipped.returncode, 0)
            self.assertEqual(json.loads(skipped.stdout)['results'][0]['action'], 'skipped')

            copied = self.run_skill('install', '--target', 'codex', '--copy', '--force', '--json', home=home)
            self.assertEqual(copied.returncode, 0, copied.stdout + copied.stderr)
            self.assertEqual(json.loads(copied.stdout)['results'][0]['action'], 'installed')
            self.assertFalse(codex_dest.is_symlink())
            self.assertIn('name: xship', (codex_dest / 'SKILL.md').read_text(encoding='utf-8'))

    def test_prefers_stable_homebrew_opt_symlink_when_present(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            root = Path(tmpdir)
            home = root / 'home'
            home.mkdir()
            brew_prefix = root / 'homebrew'
            cellar_skill = brew_prefix / 'Cellar' / 'xship' / '2.9.0' / 'libexec' / 'skills' / 'xship'
            opt_xship = brew_prefix / 'opt' / 'xship'
            shutil.copytree(REPO / 'skills' / 'xship', cellar_skill)
            opt_xship.parent.mkdir(parents=True)
            opt_xship.symlink_to(brew_prefix / 'Cellar' / 'xship' / '2.9.0')

            res = self.run_skill(
                'install',
                '--target',
                'agents',
                '--json',
                home=home,
                extra_env={'XSHIP_SKILL_SOURCE': str(cellar_skill)},
            )
            self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
            data = json.loads(res.stdout)
            expected_opt_skill = str(opt_xship / 'libexec' / 'skills' / 'xship')
            self.assertEqual(data['source'], expected_opt_skill)
            self.assertEqual(os.readlink(home / '.agents' / 'skills' / 'xship'), expected_opt_skill)


if __name__ == '__main__':
    unittest.main()
