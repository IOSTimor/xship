"""Tests for xship history, read-only git --desc auto changelog, and inspect --diff last."""
import json
import os
from pathlib import Path
import subprocess
import tempfile
import unittest
import zipfile

REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts/install.sh'
HISTORY_SCRIPT = REPO / 'scripts/history.rb'


class HistoryAndChangelogTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='xship-hist-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.history_file = self.root / 'cache' / 'history.jsonl'
        self.repo_dir = self.root / 'demo_repo'
        self.repo_dir.mkdir()

        self.env = {
            k: v for k, v in os.environ.items()
            if not k.startswith(('PGYER_', 'XSHIP_NOTIFY', 'XSHIP_FEISHU', 'XSHIP_BARK', 'CI'))
        }
        self.env.update({
            'SCRIPT_NAME_OVERRIDE': 'xship',
            'XSHIP_HISTORY_FILE': str(self.history_file),
            'GIT_AUTHOR_NAME': 'Test',
            'GIT_AUTHOR_EMAIL': 'test@example.com',
            'GIT_COMMITTER_NAME': 'Test',
            'GIT_COMMITTER_EMAIL': 'test@example.com',
        })

    def git(self, *args):
        res = subprocess.run(
            ['git', *args],
            cwd=self.repo_dir,
            env=self.env,
            text=True,
            capture_output=True,
            check=True,
        )
        return res.stdout.strip()

    def init_git_repo(self):
        self.git('init', '-b', 'main')
        (self.repo_dir / 'app.txt').write_text('v1\n', encoding='utf-8')
        self.git('add', 'app.txt')
        self.git('commit', '-m', 'chore: initial commit')
        self.git('tag', 'v1.0.0')

        (self.repo_dir / 'app.txt').write_text('v2\n', encoding='utf-8')
        self.git('add', 'app.txt')
        self.git('commit', '-m', 'feat: add login sms verification')
        first_new = self.git('rev-parse', '--short', 'HEAD')

        (self.repo_dir / 'app.txt').write_text('v3\n', encoding='utf-8')
        self.git('add', 'app.txt')
        self.git('commit', '-m', 'wip temporary')

        (self.repo_dir / 'app.txt').write_text('v4\n', encoding='utf-8')
        self.git('add', 'app.txt')
        self.git('commit', '-m', 'fix: handle expired token redirect')
        return first_new

    def test_auto_changelog_is_read_only_filters_noise_and_respects_history_baseline(self):
        first_new_sha = self.init_git_repo()
        ipa = self.repo_dir / 'Demo.ipa'
        ipa.write_bytes(b'PK\x03\x04' + (b'A' * 1024))

        # 1. Uses tag baseline (v1.0.0..HEAD) and filters 'wip temporary'
        res = subprocess.run(
            ['bash', str(INSTALLER), 'pgyer', str(ipa), '--api-key', 'k', '--project-dir', str(self.repo_dir), '--desc', 'auto', '--non-interactive', '--dry-run'],
            cwd=self.repo_dir, env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(res.returncode, 0, res.stdout + res.stderr)
        self.assertIn('[main @', res.stdout)
        self.assertIn('feat: add login sms verification', res.stdout)
        self.assertIn('fix: handle expired token redirect', res.stdout)
        self.assertNotIn('wip temporary', res.stdout)

        # Verify git repo was not modified (only our synthetic Demo.ipa is untracked)
        status = self.git('status', '--porcelain')
        self.assertEqual(status, '?? Demo.ipa')

        # 2. When history has a previous upload at first_new_sha, only commits after it are included
        self.history_file.parent.mkdir(parents=True, exist_ok=True)
        self.history_file.write_text(json.dumps({
            'timestamp': '2026-12-12T10:00:00Z',
            'project': str(self.repo_dir),
            'platform': 'ios',
            'package_path': str(ipa),
            'commit': first_new_sha,
            'download_url': 'https://www.pgyer.com/demo1',
        }) + '\n', encoding='utf-8')

        inc = subprocess.run(
            ['bash', str(INSTALLER), 'pgyer', str(ipa), '--api-key', 'k', '--project-dir', str(self.repo_dir), '--desc', 'auto', '--non-interactive', '--dry-run'],
            cwd=self.repo_dir, env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(inc.returncode, 0, inc.stdout + inc.stderr)
        self.assertIn('fix: handle expired token redirect', inc.stdout)
        self.assertNotIn('feat: add login sms verification', inc.stdout)

        # 3. Interactive preview allows user override
        override = subprocess.run(
            ['bash', str(INSTALLER), 'pgyer', str(ipa), '--api-key', 'k', '--project-dir', str(self.repo_dir), '--desc', 'auto', '--dry-run'],
            cwd=self.repo_dir,
            env=dict(self.env, XSHIP_FORCE_CHANGELOG_PROMPT='1'),
            input='Custom QA release note\n',
            text=True, capture_output=True, check=False,
        )
        self.assertEqual(override.returncode, 0, override.stdout + override.stderr)
        self.assertIn('Generated changelog', override.stdout)
        self.assertIn('Description: Custom QA release note', override.stdout)

    def test_history_cli_and_inspect_diff_last(self):
        old_ipa = self.root / 'App-v1.ipa'
        new_ipa = self.root / 'App-v2.ipa'
        with zipfile.ZipFile(old_ipa, 'w') as zf:
            zf.writestr('Payload/App.app/Info.plist', '<plist/>')
        with zipfile.ZipFile(new_ipa, 'w') as zf:
            zf.writestr('Payload/App.app/Info.plist', '<plist/>')
            zf.writestr('Payload/App.app/big.bin', b'X' * 16384)

        self.history_file.parent.mkdir(parents=True, exist_ok=True)
        self.history_file.write_text(json.dumps({
            'timestamp': '2026-12-12T10:00:00Z',
            'project': str(self.root),
            'platform': 'ios',
            'package_path': str(old_ipa),
            'size_mb': 0.01,
            'app_name': 'DemoApp',
            'version': '1.0.0',
            'build_version': '1',
            'branch': 'main',
            'commit': 'abc1234',
            'download_url': 'https://www.pgyer.com/demoapp',
        }) + '\n', encoding='utf-8')

        # history --help & --json
        hlp = subprocess.run(['bash', str(INSTALLER), 'history', '--help'], env=self.env, text=True, capture_output=True, check=False)
        self.assertEqual(hlp.returncode, 0, hlp.stderr)
        self.assertIn('Usage: xship history', hlp.stdout)

        hist = subprocess.run(['bash', str(INSTALLER), 'history', '--json'], env=self.env, text=True, capture_output=True, check=False)
        self.assertEqual(hist.returncode, 0, hist.stderr)
        data = json.loads(hist.stdout)
        self.assertEqual(data['count'], 1)
        self.assertEqual(data['entries'][0]['download_url'], 'https://www.pgyer.com/demoapp')

        # inspect --diff last <new_ipa> automatically resolves old_ipa from history
        diff = subprocess.run(
            ['bash', str(INSTALLER), 'inspect', '--diff', 'last', str(new_ipa), '--json'],
            cwd=self.root, env=self.env, text=True, capture_output=True, check=False,
        )
        self.assertEqual(diff.returncode, 0, diff.stdout + diff.stderr)
        diff_data = json.loads(diff.stdout)
        self.assertEqual(diff_data['old_package'], str(old_ipa))
        self.assertEqual(diff_data['new_package'], str(new_ipa))
        self.assertTrue(any(item['path'].endswith('big.bin') for item in diff_data['top_growth']))

        # history --clear removes file
        clr = subprocess.run(['bash', str(INSTALLER), 'history', '--clear'], env=self.env, text=True, capture_output=True, check=False)
        self.assertEqual(clr.returncode, 0, clr.stderr)
        self.assertFalse(self.history_file.exists())


if __name__ == '__main__':
    unittest.main()
