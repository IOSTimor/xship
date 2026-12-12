"""Native Android Gradle builder (xship android) tests."""
import json
import os
from pathlib import Path
import sys
import subprocess
import tempfile
import unittest

REPO = Path(__file__).resolve().parents[1]
INSTALLER = REPO / 'scripts/install.sh'


class AndroidBuilderTests(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory(prefix='xship-android-')
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name).resolve()
        self.app = self.root / 'AndroidApp'
        self.app.mkdir()
        self.calls = self.root / 'gradle_calls.jsonl'

        gradlew = self.app / 'gradlew'
        gradlew.write_text('#!' + sys.executable + '''
import json, os, sys
from pathlib import Path
args = sys.argv[1:]
with Path(os.environ['GRADLE_CALLS']).open('a') as f:
    f.write(json.dumps({'args': args, 'cwd': os.getcwd()}) + '\\n')
task = next((a for a in args if a.startswith(':')), '')
mod = task.split(':')[1] if ':' in task else 'app'
if 'bundle' in task:
    out = Path.cwd() / mod / 'build/outputs/bundle/release/app-release.aab'
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(b'fixture aab')
elif 'assemble' in task:
    out = Path.cwd() / mod / 'build/outputs/apk/release/app-release.apk'
    out.parent.mkdir(parents=True, exist_ok=True)
    out.write_bytes(b'fixture apk')
    mapping = Path.cwd() / mod / 'build/outputs/mapping/release/mapping.txt'
    mapping.parent.mkdir(parents=True, exist_ok=True)
    mapping.write_text('com.example.App -> a.a:\\n')
''')
        gradlew.chmod(0o755)
        self.env = {k: v for k, v in os.environ.items() if not k.startswith('PGYER_')}
        self.env.update({
            'SCRIPT_NAME_OVERRIDE': 'xship',
            'GRADLE_CALLS': str(self.calls),
        })

    def run_cli(self, *args, env=None):
        run_env = dict(self.env)
        if env:
            run_env.update(env)
        return subprocess.run(
            ['bash', str(INSTALLER), 'android', *map(str, args)],
            cwd=self.app,
            env=run_env,
            text=True,
            capture_output=True,
            check=False,
        )

    def test_help_and_apk_aab_builds(self):
        hlp = self.run_cli('--help')
        self.assertEqual(hlp.returncode, 0, hlp.stderr)
        self.assertIn('Usage: xship android [PROJECT_DIRECTORY] [options]', hlp.stdout)

        apk_res = self.run_cli('--variant', 'ProdRelease', '--module', 'mobile', '--clean', '--no-inspect')
        self.assertEqual(apk_res.returncode, 0, apk_res.stdout + apk_res.stderr)
        self.assertTrue((self.app / 'build/apk/app-release.apk').is_file())
        self.assertTrue((self.app / 'build/apk/symbols/mapping.txt').is_file())
        calls = [json.loads(l) for l in self.calls.read_text().splitlines() if l.strip()]
        self.assertEqual(calls[0]['args'], ['clean', ':mobile:assembleProdRelease'])

        aab_res = self.run_cli('--format', 'appbundle', '--output-dir', str(self.root / 'dist'))
        self.assertEqual(aab_res.returncode, 0, aab_res.stdout + aab_res.stderr)
        self.assertTrue((self.root / 'dist/app-release.aab').is_file())

    def test_pgyer_precheck_guards(self):
        bad_aab = self.run_cli('--format', 'appbundle', '--pgyer', '--dry-run', env={'PGYER_API_KEY': 'k'})
        self.assertNotEqual(bad_aab.returncode, 0)
        self.assertIn('Cannot upload an Android App Bundle (.aab) to Pgyer', bad_aab.stderr)

        no_key = self.run_cli('--pgyer', '--dry-run')
        self.assertNotEqual(no_key.returncode, 0)
        self.assertIn('Pgyer API key not found', no_key.stderr)


if __name__ == '__main__':
    unittest.main()
