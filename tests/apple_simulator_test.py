import os
import shutil
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path


ROOT = Path(__file__).resolve().parents[1]
FIXTURE = r'''
python3() { "$FIXTURE_PYTHON" "$@"; }
xcrun() {
  case "$2" in
    list)
      printf '%s' '{"devices":{"com.apple.CoreSimulator.SimRuntime.iOS-26-2":[{"name":"iPhone 17","udid":"11111111-AAAA-BBBB-CCCC-222222222222","deviceTypeIdentifier":"com.apple.CoreSimulator.SimDeviceType.iPhone-17"}]}}'
      ;;
    create)
      [[ "$FIXTURE_MODE" == fresh ]] || return 1
      touch "$RUNNER_TEMP/created"
      printf '%s\n' 33333333-AAAA-BBBB-CCCC-444444444444
      ;;
    bootstatus) echo "Booted fixture" ;;
  esac
}
xcodebuild() {
  echo 'Available destinations for the "DiehaoManager" scheme:'
  if [[ "$FIXTURE_MODE" == existing ]]; then
    echo '{ platform:iOS Simulator, id:11111111-AAAA-BBBB-CCCC-222222222222, OS:26.2, name:iPhone 17 }'
  elif [[ -f "$RUNNER_TEMP/created" ]]; then
    echo '{ platform:iOS Simulator, id:33333333-AAAA-BBBB-CCCC-444444444444, OS:26.2, name:iPhone 17 }'
  fi
  echo 'Ineligible destinations for the "DiehaoManager" scheme:'
  echo '{ platform:iOS Simulator, id:11111111-AAAA-BBBB-CCCC-222222222222, OS:26.2, name:iPhone 17 }'
}
export -f xcrun xcodebuild python3
bash scripts/find-xcode-iphone-simulator.sh Fixture.xcodeproj DiehaoManager x86_64
'''


@unittest.skipUnless(shutil.which("bash"), "Requires Bash")
class AppleSimulatorTest(unittest.TestCase):
    def select(self, mode):
        with tempfile.TemporaryDirectory(prefix="diehao-simulator-") as directory:
            env = dict(os.environ, FIXTURE_MODE=mode, RUNNER_TEMP=Path(directory).as_posix(),
                       FIXTURE_PYTHON=Path(sys.executable).as_posix())
            return subprocess.run(["bash", "-c", FIXTURE], cwd=ROOT, env=env, text=True, capture_output=True)

    def test_uses_an_existing_eligible_destination(self):
        result = self.select("existing")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "11111111-AAAA-BBBB-CCCC-222222222222")

    def test_replaces_a_listed_but_ineligible_device(self):
        result = self.select("fresh")
        self.assertEqual(result.returncode, 0, result.stderr)
        self.assertEqual(result.stdout.strip(), "33333333-AAAA-BBBB-CCCC-444444444444")

    def test_reports_an_unavailable_runner_without_selecting_an_ineligible_device(self):
        result = self.select("missing")
        self.assertEqual(result.returncode, 1)
        self.assertEqual(result.stdout, "")
        self.assertIn("no eligible iOS", result.stderr)


if __name__ == "__main__":
    unittest.main()
