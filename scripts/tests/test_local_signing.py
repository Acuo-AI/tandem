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
        self.config = self.root / "vera/signing.json"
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
    def test_older_and_current_signing_names(self) -> None:
        with tempfile.TemporaryDirectory() as temporary:
            root = Path(temporary)
            configs = [root / name for name in ("first.json", "second.json")]
            profiles = [root / name for name in ("first profile", "second profile")]
            keychains = [root / name for name in ("first keychain", "second keychain")]
            for index in range(2):
                profiles[index].touch()
                keychains[index].touch()
                configs[index].write_text(json.dumps({"identity": ("a" if index else "b") * 40,
                                                     "weather_profile": str(profiles[index])}))
            current = {"TANDEM_SIGNING_CONFIG": str(configs[1]), "TANDEM_SIGNING_IDENTITY": "c" * 40,
                       "TANDEM_SIGNING_KEYCHAIN": str(keychains[1]), "TANDEM_WEATHER_PROFILE": str(profiles[0])}
            previous = {"TANDEM_SIGNING_CONFIG": str(configs[0]), "TANDEM_SIGNING_IDENTITY": "d" * 40,
                        "TANDEM_SIGNING_KEYCHAIN": str(keychains[0]), "TANDEM_WEATHER_PROFILE": str(profiles[1])}
            older = {name.replace("TANDEM", "VERA", 1): value for name, value in previous.items()}
            for env, expected, profile in [
                (older, ("D" * 40, str(keychains[0])), profiles[1]),
                ({**older, **current}, ("C" * 40, str(keychains[1])), profiles[0]),
                ({**older, **dict.fromkeys(current, "  ")}, ("D" * 40, str(keychains[0])), profiles[1]),
            ]:
                with self.subTest(expected=expected):
                    self.assertEqual(signing.settings(env), expected)
                    self.assertEqual(signing.weather_profile(env), profile)
            config = "TANDEM_SIGNING_CONFIG"
            previous_config = {config.replace("TANDEM", "VERA", 1): str(configs[0])}
            self.assertEqual(signing.settings(previous_config), ("B" * 40, None))
            self.assertEqual(signing.weather_profile(previous_config), profiles[0])
            both = {**previous_config, config: str(configs[1])}
            self.assertEqual(signing.settings(both), ("A" * 40, None))
            self.assertEqual(signing.weather_profile(both), profiles[1])
            with self.assertRaises(ValueError):
                signing.settings({**older, "TANDEM_SIGNING_IDENTITY": "invalid"})

    def test_owner_is_forwarded_under_both_names_to_the_leak_gate(self) -> None:
        current = "TANDEM_OWNER_NAME"
        older = current.replace("TANDEM", "VERA", 1)
        settings = SCRIPT.parents[3] / "scripts/settings-environment.sh"
        for name in ("ci.yml", "release.yml"):
            workflow = (SCRIPT.parents[3] / ".github/workflows" / name).read_text()
            for key in (current, older):
                self.assertIn(key + ": ${{ secrets." + key + " }}", workflow)
            self.assertIn("tandem_leak_gate", workflow)
        with tempfile.TemporaryDirectory() as temporary:
            scripts = Path(temporary) / "scripts"
            scripts.mkdir()
            (scripts / "leak-gate.sh").write_text("env\n")
            for env, expected in [({older: "first"}, "first"), ({current: " ", older: "first"}, "first"),
                                  ({current: "second", older: "first"}, "second")]:
                result = subprocess.run(["bash", "-ec", 'set -u; source "$1"; tandem_leak_gate', "gate", str(settings)],
                                        cwd=temporary, env=env, capture_output=True, text=True, check=True)
                self.assertIn(f"{current}={expected}", result.stdout.splitlines())
                self.assertIn(f"{older}={expected}", result.stdout.splitlines())

    def test_older_and_current_shell_names(self) -> None:
        scripts = SCRIPT.parents[3] / "scripts"
        for script, current in [("package.sh", "TANDEM_PACKAGE_PYTHON"), ("package.sh", "TANDEM_RUNTIME_CACHE"),
                                ("package.sh", "TANDEM_RUNTIME_OFFLINE"), ("deploy.sh", "TANDEM_STUDIO_HOST")]:
            older = current.replace("TANDEM", "VERA", 1)
            source = SCRIPT.with_name(script).read_text()
            self.assertIn("scripts/settings-environment.sh", source)
            self.assertIn(f"$(tandem_setting {current})", source)
            for env, expected in [({}, ""), ({older: "previous value"}, "previous value"),
                                  ({older: "previous value", current: "  "}, "previous value"),
                                  ({older: "previous value", current: "current value"}, "current value")]:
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
