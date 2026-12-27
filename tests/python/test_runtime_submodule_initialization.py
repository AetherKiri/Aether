"""Verify App-only private submodule checkout without any live credentials."""

import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest

REPO = Path(__file__).resolve().parents[2]
SCRIPT = REPO / ".github/scripts/initialize-private-runtime-submodules.sh"
BASH = "C:/Program Files/Git/bin/bash.exe" if os.name == "nt" else "bash"

def initializer_command(test_git_dir=None):
    if os.name == "nt" and test_git_dir is not None:
        return [BASH, "-c", 'export PATH="$(cygpath -u "$1"):$PATH"; exec bash "$2"',
                "bash", str(test_git_dir), SCRIPT.as_posix()]
    return [BASH, SCRIPT.as_posix()]

PRIVATE = ("AetherInternal", "AetherSoftPal", "AetherLeafTtt", "AetherExHIBIT",
           "AetherNeXAS", "AetherLuca", "AetherELIQ", "AetherUnity")
SELECTOR = REPO / ".github/scripts/select-submodule-app-remotes.py"


class RuntimeAppCheckoutTests(unittest.TestCase):
    @unittest.skipIf(os.name == "nt", "App checkout is used on macOS and Linux runners")
    def test_checkouts_and_fail_closed(self):
        for mode in ("ready", "no Luca grant", "fetch failure", "missing grant", "missing token"):
            with self.subTest(mode=mode), tempfile.TemporaryDirectory() as directory:
                temp = Path(directory)
                names = PRIVATE[:-1] if mode == "missing grant" else PRIVATE
                if mode == "no Luca grant":
                    names = tuple(name for name in names if name != "AetherLuca")
                installed = "".join(f"AetherKiri/{name}\n" for name in names)
                plan = temp / "plan"
                plan.write_text(subprocess.check_output(
                    [sys.executable, str(SELECTOR), "--owner", "AetherKiri", "--checkout-paths"],
                    input=installed, text=True, cwd=REPO,
                ))
                self.assertEqual(len(plan.read_text().splitlines()), len(names))
                provider = temp / "packages/AetherExHIBIT/integrations/aether"
                provider.mkdir(parents=True)
                (provider / "CMakeLists.txt").touch()
                git = temp / "git"
                git.write_text("#!/usr/bin/env python3\n" + textwrap.dedent("""
                    import os, sys
                    args = sys.argv[1:]
                    if 'submodule' in args and 'update' in args:
                        from pathlib import Path
                        with Path(os.environ['TEST_CHECKOUTS']).open('a') as log:
                            print(args[-1], file=log)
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
                            assert ('--recursive' in args) == (package not in ('AetherNeXAS', 'AetherSoftPal', 'AetherLuca'))
                            if os.environ['TEST_FAIL'] == '1':
                                sys.exit(18)
                        else:
                            assert not any('Authorization:' in value for value in config.values())
                    """))
                git.chmod(0o755)
                env = {key: val for key, val in os.environ.items()
                       if not key.endswith('_DEPLOY_KEY') and not key.startswith('GIT_CONFIG_')}
                env.update(PATH=str(temp) + os.pathsep + os.environ["PATH"], RUNNER_TEMP=str(temp),
                           SUBMODULE_APP_TOKEN="" if mode == "missing token" else "fake-token",
                           SUBMODULE_APP_PLAN=str(plan), TEST_CHECKOUTS=str(temp / "checkouts"),
                           TEST_PRIVATE=",".join(PRIVATE), TEST_FAIL=str(int(mode == "fetch failure")))
                proc = subprocess.run(initializer_command(temp), env=env, cwd=temp,
                                      capture_output=True, text=True)
                self.assertNotIn("using legacy SSH", proc.stdout)
                self.assertNotIn("fake-token", proc.stdout + proc.stderr)
                if mode == "fetch failure":
                    self.assertEqual(proc.returncode, 18, proc.stderr)
                elif mode in ("missing grant", "missing token"):
                    self.assertNotEqual(proc.returncode, 0)
                    self.assertFalse((temp / "checkouts").exists())
                    self.assertIn("App has no access" if mode == "missing grant" else "Missing runtime reader App Contents token",
                                  proc.stderr)
                else:
                    self.assertEqual(proc.returncode, 0, proc.stderr)
                    self.assertEqual(proc.stdout.count("Runtime checkout verified (App):"), len(names))
                    configured = subprocess.check_output(
                        ["git", "config", "-f", str(REPO / ".gitmodules"), "--get-regexp",
                         r"submodule..*.path"], text=True,
                    )
                    expected = {line.split(None, 1)[1] for line in configured.splitlines()}
                    if mode == "no Luca grant":
                        expected.remove("packages/AetherLuca")
                    self.assertEqual(set((temp / "checkouts").read_text().splitlines()), expected)


if __name__ == "__main__":
    unittest.main()
