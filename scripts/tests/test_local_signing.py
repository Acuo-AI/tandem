import datetime
import hashlib
import importlib.util
import plistlib
import json
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch


SCRIPT = Path(__file__).resolve().parents[2] / "apps/tandem-mac/scripts/sign.py"
SPEC = importlib.util.spec_from_file_location("tandem_sign", SCRIPT)
signing = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(signing)


class SigningTests(unittest.TestCase):
    def setUp(self):
        self.directory = tempfile.TemporaryDirectory()
        self.addCleanup(self.directory.cleanup)
        self.root = Path(self.directory.name)
        self.app = self.root / "Tandem.app"
        self.app.mkdir()
        self.config = self.root / "tandem/signing.json"
        self.config.parent.mkdir()
        self.environment = {"XDG_CONFIG_HOME": str(self.root)}
        self.identity = "a1" * 20

    def save(self, value):
        self.config.write_text(json.dumps(value))

    def test_default_remains_ad_hoc_and_verifies(self):
        with patch.object(signing.subprocess, "run") as run:
            signing.sign(self.app, self.environment)
        self.assertEqual(run.call_args_list[0].args[0][1:5], ["--force", "--deep", "--sign", "-"])
        self.assertIn("--strict", run.call_args_list[1].args[0])

    def test_persistent_fingerprint_and_keychain_are_passed_as_arguments(self):
        keychain = self.root / "login keychain-db"
        keychain.touch()
        self.save({"identity": self.identity, "keychain": str(keychain)})
        with patch.object(signing.subprocess, "run") as run:
            signing.sign(self.app, self.environment)
        command = run.call_args_list[0].args[0]
        self.assertIn(self.identity.upper(), command)
        self.assertEqual(command[command.index("--keychain") + 1], str(keychain))
        self.assertIn("--timestamp=none", command)

    def test_explicit_override_selects_ad_hoc(self):
        self.save({"identity": self.identity})
        environment = {**self.environment, "TANDEM_SIGNING_IDENTITY": "-"}
        self.assertEqual(signing.settings(environment), ("-", None))

    def test_invalid_configuration_never_signs(self):
        for value in ({}, {"identity": "friendly name"}, {"identity": ""}, {"identity": self.identity, "extra": True}, {"identity": self.identity, "keychain": 4}, {"identity": self.identity, "keychain": "relative"}, []):
            with self.subTest(value=value):
                self.save(value)
                with patch.object(signing.subprocess, "run") as run:
                    with self.assertRaises(ValueError):
                        signing.sign(self.app, self.environment)
                    run.assert_not_called()

    def test_configuration_is_never_executed(self):
        marker = self.root / "executed"
        self.config.write_text(f"$(touch {marker})")
        with self.assertRaises(ValueError):
            signing.settings(self.environment)
        self.assertFalse(marker.exists())

    def test_missing_explicit_configuration_fails(self):
        with self.assertRaises(ValueError):
            signing.settings({**self.environment, "TANDEM_SIGNING_CONFIG": str(self.root / "missing.json")})

    def test_failed_identity_does_not_fall_back_or_verify(self):
        self.save({"identity": self.identity})
        with patch.object(signing.subprocess, "run", side_effect=subprocess.CalledProcessError(1, "codesign")) as run:
            with self.assertRaises(subprocess.CalledProcessError):
                signing.sign(self.app, self.environment)
        self.assertEqual(run.call_count, 1)

    def test_environment_can_override_exact_identity(self):
        self.save({"identity": self.identity})
        other = "b2" * 20
        self.assertEqual(signing.settings({**self.environment, "TANDEM_SIGNING_IDENTITY": other})[0], other.upper())


class EnvironmentTests(unittest.TestCase):
    def test_signing_overrides_and_blank_values(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            profile = root / "weather profile"
            keychain = root / "signing keychain"
            profile.touch()
            keychain.touch()
            config = root / "settings.json"
            config.write_text(json.dumps({"identity": "b" * 40, "weather_profile": str(profile)}))
            env = {"XDG_CONFIG_HOME": temporary, "TANDEM_SIGNING_CONFIG": str(config)}
            self.assertEqual(signing.settings(env), ("B" * 40, None))
            self.assertEqual(signing.weather_profile(env), profile)
            blank = {"TANDEM_SIGNING_IDENTITY": " ", "TANDEM_SIGNING_KEYCHAIN": " ", "TANDEM_WEATHER_PROFILE": " "}
            self.assertEqual(signing.settings({**env, **blank}), ("B" * 40, None))
            self.assertEqual(signing.weather_profile({**env, **blank}), profile)
            explicit = {**env, "TANDEM_SIGNING_IDENTITY": "c" * 40, "TANDEM_SIGNING_KEYCHAIN": str(keychain)}
            self.assertEqual(signing.settings(explicit), ("C" * 40, str(keychain)))
            with self.assertRaises(ValueError):
                signing.settings({**env, "TANDEM_SIGNING_IDENTITY": "invalid"})

    def test_only_the_configured_owner_is_forwarded_to_the_leak_gate(self) -> None:
        current = "TANDEM_OWNER_NAME"
        gate_input = "LEGACY_OWNER_NAME"
        settings = SCRIPT.parents[3] / "scripts/settings-environment.sh"
        for name in ("ci.yml", "release.yml"):
            workflow = (SCRIPT.parents[3] / ".github/workflows" / name).read_text()
            self.assertIn(current + ": ${{ secrets." + current + " }}", workflow)
            self.assertNotIn("secrets." + gate_input, workflow)
            self.assertIn("tandem_leak_gate", workflow)
        with tempfile.TemporaryDirectory() as temporary:
            scripts = Path(temporary) / "scripts"
            scripts.mkdir()
            (scripts / "leak_patterns.txt").write_text("fixture\n")
            (scripts / "leak-gate.sh").write_text(f'printf "owner=%s\\\\n" "${gate_input}"\nenv\n')
            for env, expected in [({gate_input: "ignored"}, ""), ({current: " "}, ""),
                                  ({current: "selected", gate_input: "ignored"}, "selected")]:
                result = subprocess.run(["bash", "-ec", 'set -u; source "$1"; tandem_leak_gate', "gate", str(settings)],
                                        cwd=temporary, env=env, capture_output=True, text=True, check=True)
                self.assertIn(f"{current}={expected}", result.stdout.splitlines())
                self.assertIn(f"owner={expected}", result.stdout.splitlines())

    def test_gate_reads_the_repository_patterns_without_the_service(self) -> None:
        settings = SCRIPT.parents[3] / "scripts/settings-environment.sh"
        with tempfile.TemporaryDirectory() as temporary:
            scripts = Path(temporary) / "scripts"
            scripts.mkdir()
            gate = scripts / "leak-gate.sh"
            gate.write_text('cat services/previous/routers/leak_patterns.txt\n')
            command = ["bash", "-ec", 'source "$1"; tandem_leak_gate', "gate", str(settings)]
            missing = subprocess.run(command, cwd=temporary, capture_output=True)
            self.assertNotEqual(missing.returncode, 0)
            (scripts / "leak_patterns.txt").write_text("fixture\n")
            result = subprocess.run(command, cwd=temporary, capture_output=True, text=True, check=True)
            self.assertEqual(result.stdout, "fixture\n")
            gate.write_text("exit 7\n")
            self.assertEqual(subprocess.run(command, cwd=temporary).returncode, 7)

    def test_shell_settings_skip_blanks(self) -> None:
        scripts = SCRIPT.parents[3] / "scripts"
        for script, current in [("package.sh", "TANDEM_PACKAGE_PYTHON"), ("package.sh", "TANDEM_RUNTIME_CACHE"),
                                ("package.sh", "TANDEM_RUNTIME_OFFLINE"), ("deploy.sh", "TANDEM_STUDIO_HOST")]:
            source = SCRIPT.with_name(script).read_text()
            self.assertIn("scripts/settings-environment.sh", source)
            self.assertIn(f"$(tandem_setting {current})", source)
            for env, expected in [({}, ""), ({current: "  "}, ""), ({current: "current value"}, "current value")]:
                with self.subTest(current=current, environment=env):
                    result = subprocess.run(["bash", "-ec", 'set -u; source "$1"; tandem_setting "$2"',
                                             script, str(scripts / "settings-environment.sh"), current],
                                            env=env, capture_output=True, text=True, check=True)
                    self.assertEqual(result.stdout, expected)


class WeatherSigningTests(SigningTests):
    def profile(self):
        certificate = b"fixture certificate"
        self.identity = hashlib.sha1(certificate).hexdigest().upper()
        return {
            "DeveloperCertificates": [certificate], "ProvisionsAllDevices": True,
            "ExpirationDate": datetime.datetime.now(datetime.timezone.utc) + datetime.timedelta(days=1),
            "TeamIdentifier": ["EXAMPLETEAM"],
            "Entitlements": {"com.apple.developer.weatherkit": True,
                "com.apple.application-identifier": "EXAMPLETEAM.app.example.weather",
                "com.apple.developer.team-identifier": "EXAMPLETEAM"},
        }

    def test_profile_checks_expiry_capability_app_and_certificate(self):
        profile = self.profile()
        result = signing.weather_entitlements(profile, "app.example.weather", self.identity)
        self.assertTrue(result["com.apple.developer.weatherkit"])
        for field, value in [("ProvisionsAllDevices", False), ("ExpirationDate", datetime.datetime(2000, 1, 1)), ("DeveloperCertificates", [])]:
            with self.subTest(field=field), self.assertRaises(ValueError):
                signing.weather_entitlements({**profile, field: value}, "app.example.weather", self.identity)
        with self.assertRaises(ValueError):
            signing.weather_entitlements(profile, "app.other.weather", self.identity)
        with self.assertRaises(ValueError):
            signing.weather_entitlements(profile, "app.example.weather", "-")
        profile["Entitlements"]["com.apple.developer.weatherkit"] = False
        with self.assertRaises(ValueError):
            signing.weather_entitlements(profile, "app.example.weather", self.identity)

    def test_profile_is_optional_but_invalid_explicit_path_fails(self):
        self.assertIsNone(signing.weather_profile(self.environment))
        with self.assertRaises(ValueError):
            signing.weather_profile({**self.environment, "TANDEM_WEATHER_PROFILE": "relative"})

    def test_entitlements_apply_only_to_outer_bundle(self):
        profile = self.profile()
        profile["ExpirationDate"] = profile["ExpirationDate"].replace(tzinfo=None)
        path = self.root / "weather.provisionprofile"
        path.write_bytes(b"profile")
        (self.app / "Contents").mkdir()
        (self.app / "Contents/Info.plist").write_bytes(plistlib.dumps({"CFBundleIdentifier": "app.example.weather"}))
        self.save({"identity": self.identity, "weather_profile": str(path)})
        decoded = subprocess.CompletedProcess([], 0, stdout=plistlib.dumps(profile))
        with patch.object(signing.subprocess, "run", return_value=decoded) as run:
            signing.sign(self.app, self.environment)
        commands = [call.args[0] for call in run.call_args_list]
        nested = commands[1]
        outer = commands[2]
        self.assertIn("--deep", nested)
        self.assertNotIn("--entitlements", nested)
        self.assertIn("--entitlements", outer)
        self.assertNotIn("--deep", outer)
        self.assertEqual((self.app / "Contents/embedded.provisionprofile").read_bytes(), b"profile")


if __name__ == "__main__":
    unittest.main()
