"""Verify App-only private submodule checkout without any live credentials."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest

from test_runtime_submodule_initialization import REPO, initializer_command

PRIVATE = ("AetherInternal", "AetherSoftPal", "AetherLeafTtt", "AetherExHIBIT",
           "AetherNeXAS", "AetherELIQ", "AetherUnity")
SELECTOR = REPO / ".github/scripts/select-submodule-app-remotes.py"


class RuntimeAppCheckoutTests(unittest.TestCase):
    @unittest.skipIf(os.name == "nt", "App checkout is used on macOS and Linux runners")
    def test_all_app_checkouts_and_no_silent_fallback(self):
        for fail in (False, True):
            with self.subTest(app_fetch_fails=fail), tempfile.TemporaryDirectory() as directory:
                temp = Path(directory)
                installed = "".join(f"AetherKiri/{name}\n" for name in PRIVATE)
                plan = temp / "plan"
                plan.write_text(subprocess.check_output(
                    [sys.executable, str(SELECTOR), "--owner", "AetherKiri", "--checkout-paths"],
                    input=installed, text=True, cwd=REPO,
                ))
                self.assertEqual(len(plan.read_text().splitlines()), len(PRIVATE))
                provider = temp / "packages/AetherExHIBIT/integrations/aether"
                provider.mkdir(parents=True)
                (provider / "CMakeLists.txt").touch()
                git = temp / "git"
                git.write_text("#!/usr/bin/env python3\n" + textwrap.dedent("""
                    import os, sys
                    args = sys.argv[1:]
                    assert 'SUBMODULE_APP_TOKEN' not in os.environ
                    if 'rev-parse' in args:
                        print('12' * 20)
                    if 'submodule' in args and 'update' in args:
                        package = args[-1].split('/')[-1]
                        config = {os.environ[f'GIT_CONFIG_KEY_{i}']: os.environ[f'GIT_CONFIG_VALUE_{i}']
                                  for i in range(int(os.environ.get('GIT_CONFIG_COUNT', '0')))}
                        if package in os.environ['TEST_PRIVATE'].split(','):
                            url = f'https://github.com/AetherKiri/{package}.git'
                            assert config[f'http.{url}.extraheader'].startswith('Authorization: Basic ')
                            assert config[f'http.{url}.followRedirects'] == 'false'
                            assert config[f'url.{url}.insteadOf'] == f'git@github.com:AetherKiri/{package}.git'
                            assert 'IdentityFile=none' in os.environ['GIT_SSH_COMMAND']
                            assert '--remote' not in args
                            assert '--depth' in args and args[args.index('--depth') + 1] == '1'
                            assert ('--recursive' in args) == (package not in ('AetherNeXAS', 'AetherSoftPal'))
                            if os.environ['TEST_FAIL'] == '1':
                                sys.exit(18)
                        else:
                            assert not any('Authorization:' in value for value in config.values())
                    """))
                git.chmod(0o755)
                env = {key: val for key, val in os.environ.items()
                       if not key.endswith('_DEPLOY_KEY') and not key.startswith('GIT_CONFIG_')}
                env.update(PATH=str(temp) + os.pathsep + os.environ["PATH"], RUNNER_TEMP=str(temp),
                           SUBMODULE_APP_TOKEN="fake-token", SUBMODULE_APP_PLAN=str(plan),
                           TEST_PRIVATE=",".join(PRIVATE), TEST_FAIL=str(int(fail)))
                proc = subprocess.run(initializer_command(temp), env=env, cwd=temp,
                                      capture_output=True, text=True)
                self.assertNotIn("using legacy SSH", proc.stdout)
                self.assertNotIn("fake-token", proc.stdout + proc.stderr)
                if fail:
                    self.assertEqual(proc.returncode, 18, proc.stderr)
                else:
                    self.assertEqual(proc.returncode, 0, proc.stderr)
                    self.assertEqual(proc.stdout.count("Runtime checkout verified (App):"), len(PRIVATE))


if __name__ == "__main__":
    unittest.main()
