import json
import os
import re
import shutil
import subprocess
import tempfile
import unittest
from pathlib import Path


REPO = Path(__file__).resolve().parents[1]


class SkillAndPluginTests(unittest.TestCase):
    def test_plugin_manifest_matches_formula_version_and_constraints(self):
        manifest_path = REPO / '.codex-plugin' / 'plugin.json'
        self.assertTrue(manifest_path.is_file(), 'Missing .codex-plugin/plugin.json')

        manifest = json.loads(manifest_path.read_text(encoding='utf-8'))
        self.assertEqual(manifest.get('name'), 'xship')

        interface = manifest.get('interface', {})
        short_desc = interface.get('shortDescription', '')
        self.assertTrue(short_desc, 'interface.shortDescription must not be empty')
        self.assertLessEqual(
            len(short_desc),
            30,
            f'interface.shortDescription exceeds 30 chars: {len(short_desc)}',
        )

        formula_text = (REPO / 'Formula' / 'xship.rb').read_text(encoding='utf-8')
        match = re.search(r'^\s*version\s+"([^"]+)"', formula_text, re.MULTILINE)
        self.assertIsNotNone(match, 'Could not find version in Formula/xship.rb')
        self.assertEqual(
            manifest.get('version'),
            match.group(1),
            'plugin.json version must stay in sync with Formula/xship.rb',
        )

        skills_rel = manifest.get('skills', '')
        skills_dir = (REPO / skills_rel).resolve()
        self.assertTrue(
            (skills_dir / 'xship' / 'SKILL.md').is_file(),
            'plugin.json skills path must contain xship/SKILL.md',
        )

    def test_skill_frontmatter_and_openai_yaml(self):
        skill_md = (REPO / 'skills' / 'xship' / 'SKILL.md').read_text(encoding='utf-8')
        match = re.match(r'^---\n(.*?)\n---\n', skill_md, re.DOTALL)
        self.assertIsNotNone(match, 'skills/xship/SKILL.md missing YAML frontmatter')
        frontmatter = match.group(1)
        self.assertRegex(frontmatter, re.compile(r'^name:\s*xship\s*$', re.MULTILINE))
        self.assertRegex(frontmatter, re.compile(r'^description:\s*\S+', re.MULTILINE))

        openai_yaml = (REPO / 'skills' / 'xship' / 'agents' / 'openai.yaml').read_text(
            encoding='utf-8'
        )
        self.assertIn('$xship', openai_yaml)
        sd_match = re.search(r'short_description:\s*"([^"]+)"', openai_yaml)
        self.assertIsNotNone(sd_match, 'openai.yaml missing short_description')
        self.assertLessEqual(
            len(sd_match.group(1)),
            64,
            f'openai.yaml short_description exceeds 64 chars: {len(sd_match.group(1))}',
        )

    def test_commands_reference_covers_all_install_subcommands(self):
        install_sh = (REPO / 'scripts' / 'install.sh').read_text(encoding='utf-8')
        case_match = re.search(
            r'MODE=install.*?case "\$\{1:-\}" in(.*?)esac', install_sh, re.DOTALL
        )
        self.assertIsNotNone(case_match, 'Could not find subcommand case block in install.sh')

        routed_commands = set()
        if re.search(r'\[\[ "\$\{1:-\}" == "docs" \]\]', install_sh):
            routed_commands.add('docs')
        for line in case_match.group(1).splitlines():
            m = re.match(r'^\s*([a-z0-9|-]+)\)', line)
            if m:
                for cmd in m.group(1).split('|'):
                    routed_commands.add(cmd)

        self.assertTrue(routed_commands, 'No subcommands parsed from scripts/install.sh')

        commands_md = (
            REPO / 'skills' / 'xship' / 'references' / 'commands.md'
        ).read_text(encoding='utf-8')

        missing = [
            cmd
            for cmd in sorted(routed_commands)
            if f'xship {cmd}' not in commands_md and f'| {cmd}' not in commands_md
        ]
        self.assertEqual(
            missing,
            [],
            f'Subcommands in scripts/install.sh missing from skills/xship/references/commands.md: {missing}',
        )

    def test_release_subcommands_key_flags_documented(self):
        commands_md = (
            REPO / 'skills' / 'xship' / 'references' / 'commands.md'
        ).read_text(encoding='utf-8')

        for subcommand, expected_flags in (
            ('metadata', ['--app-identifier', '--[no-]metadata', '--[no-]screenshots']),
            ('submit', ['--version', '--build-number', '--automatic-release']),
        ):
            result = subprocess.run(
                ['ruby', str(REPO / 'scripts' / 'release.rb'), subcommand, '--help'],
                cwd=str(REPO),
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)
            for flag in expected_flags:
                self.assertIn(flag, result.stdout, f'{flag} missing from {subcommand} --help')
                self.assertIn(flag, commands_md, f'{flag} missing from commands.md')

    def test_update_homebrew_formula_syncs_plugin_manifest(self):
        with tempfile.TemporaryDirectory() as tmpdir:
            tmp = Path(tmpdir)
            formula_copy = tmp / 'xship.rb'
            manifest_copy = tmp / 'plugin.json'
            shutil.copy2(REPO / 'Formula' / 'xship.rb', formula_copy)
            shutil.copy2(REPO / '.codex-plugin' / 'plugin.json', manifest_copy)

            env = os.environ.copy()
            env['FORMULA_PATH'] = str(formula_copy)
            env['PLUGIN_MANIFEST_PATH'] = str(manifest_copy)

            result = subprocess.run(
                ['bash', str(REPO / 'scripts' / 'update_homebrew_formula.sh'), '9.8.7'],
                cwd=str(REPO),
                env=env,
                capture_output=True,
                text=True,
                check=False,
            )
            self.assertEqual(result.returncode, 0, result.stdout + result.stderr)

            updated_formula = formula_copy.read_text(encoding='utf-8')
            self.assertIn('version "9.8.7"', updated_formula)

            updated_manifest = json.loads(manifest_copy.read_text(encoding='utf-8'))
            self.assertEqual(updated_manifest['version'], '9.8.7')


if __name__ == '__main__':
    unittest.main()
