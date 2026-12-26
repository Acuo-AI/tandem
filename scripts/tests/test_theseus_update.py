import base64
import hashlib
import io
import json
from pathlib import Path
import sys
import tarfile
import tempfile
import unittest
from unittest.mock import patch

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
import theseus_update as update


def release(version):
    return {"tag_name": "v" + version, "draft": False, "prerelease": "-" in version,
            "assets": [{"name": update.url(version).split("/")[-1],
                        "browser_download_url": update.url(version), "digest": "sha256:bad"}]}


def pin(version):
    spec = {update.NAME: update.url(version)}
    return {"dependencies": spec}, {"lockfileVersion": 3, "packages": {
        "": {"dependencies": spec.copy()},
        update.ENTRY: {"resolved": update.url(version), "version": version,
                       "license": "Apache-2.0", "integrity": "sha512-" + base64.b64encode(bytes(64)).decode()}
    }}


class UpdateTests(unittest.TestCase):
    def test_release_order(self):
        versions = [release(v) for v in ("1.1.0-preview.1", "1.0.0-preview.10", "1.0.0-preview.9")]
        self.assertFalse(update.choose("0.9.0", versions))
        self.assertFalse(update.choose("1.0.0-preview.9", []))
        self.assertEqual(update.choose("1.0.0-preview.8", versions[1:])[0][0], "1.0.0-preview.10")
        versions.extend([release("1.0.0"), dict(release("2.0.0"), draft=True)])
        self.assertEqual(update.choose("0.9.0", versions)[0][0], "1.0.0")
        self.assertEqual(update.choose("1.0.0-preview.10", versions[1:])[0][0], "1.0.0")
        self.assertFalse(update.choose("1.0.0", versions))

    def test_missing_pin(self):
        with tempfile.TemporaryDirectory() as tmp, patch.object(update, "releases") as releases:
            update.run("check", Path(tmp))
            releases.assert_not_called()

    def test_mismatched_pin(self):
        manifest, lock = pin("1.2.3")
        self.assertEqual(update.version(manifest, lock), "1.2.3")
        lock["packages"][update.ENTRY]["resolved"] = "https://example.org/wrong"
        with self.assertRaises(ValueError):
            update.version(manifest, lock)

    def test_invalid_assets(self):
        item = release("1.2.3")
        for assets in ([], item["assets"] * 2, [dict(item["assets"][0], browser_download_url="https://example.org")]):
            with self.assertRaises(ValueError):
                update.archive("1.2.3", dict(item, assets=assets))

    def test_archive_checks(self):
        asset = release("1.2.3")["assets"][0]
        for name, license in [(update.NAME, "Apache-2.0"), ("other", "Apache-2.0"), (update.NAME, "MIT")]:
            data = json.dumps({"name": name, "version": "1.2.3", "license": license}).encode()
            archive = io.BytesIO()
            with tarfile.open(fileobj=archive, mode="w:gz") as tar:
                entry = tarfile.TarInfo("package/package.json")
                entry.size = len(data)
                tar.addfile(entry, io.BytesIO(data))
            raw = archive.getvalue()
            digest = "sha256:" + hashlib.sha256(raw).hexdigest()
            with self.assertRaises(ValueError):
                update.integrity("1.2.3", asset, raw)
            if name == update.NAME and license == "Apache-2.0":
                expected = "sha512-" + base64.b64encode(hashlib.sha512(raw).digest()).decode()
                self.assertEqual(update.integrity("1.2.3", dict(asset, digest=digest), raw), expected)
            else:
                with self.assertRaises(ValueError):
                    update.integrity("1.2.3", dict(asset, digest=digest), raw)

    def test_closed_and_open_prs(self):
        for state in ("open", "closed"):
            with patch.object(update, "command", return_value=json.dumps([{"state": state, "html_url": "existing"}])):
                self.assertEqual(update.previous("1.2.3"), "existing")

    def test_update_rechecks_the_lock(self):
        old, new = "1.2.3", "1.2.4"
        expected, upgraded = pin(new)
        checksum = upgraded["packages"][update.ENTRY]["integrity"]

        def install(args, cwd, **kwargs):
            self.assertIn("--ignore-scripts", args)
            self.assertIn("--package-lock-only", args)
            (Path(cwd) / "package-lock.json").write_text(json.dumps(upgraded))

        with patch.object(update.subprocess, "run", side_effect=install):
            actual, locked = update.generate(*pin(old), new, checksum)
            self.assertEqual(json.loads(actual), expected)
            self.assertEqual(json.loads(locked), upgraded)
            with self.assertRaises(ValueError):
                update.generate(*pin(old), new, "sha512-invalid")

    def test_pull_request(self):
        files = "\n".join(str(update.RUNTIME / n) for n in update.FILES)
        with patch.object(update, "command", side_effect=["tip", files, "base", "", "created"]) as cli, \
                patch.object(update.subprocess, "run") as push:
            update.publish("1.0.0", "1.0.1", "base")
            push.assert_called_once_with(["git", "push", "origin", "tip:refs/heads/build/theseus-1.0.1"], check=True)
            args = cli.call_args.args
            self.assertEqual(args[:3], ("gh", "pr", "create"))
            self.assertEqual(args[args.index("--base") + 1], "main")
            self.assertEqual(args[args.index("--head") + 1], "build/theseus-1.0.1")
            self.assertIn("1.0.0 to 1.0.1", args[args.index("--title") + 1])
            self.assertIn("/releases/tag/v1.0.1", args[args.index("--body") + 1])

    def test_unrelated_files_never_pushed(self):
        with patch.object(update, "command", side_effect=["tip", "other", "base"]), \
                patch.object(update.subprocess, "run") as push:
            with self.assertRaises(ValueError):
                update.publish("1.0.0", "1.0.1", "base")
            push.assert_not_called()

    def test_closed_preview_does_not_hide_new_stable(self):
        items = [release(v) for v in ("0.2.0-preview.1", "0.1.0", "0.1.0-preview.5")]
        with tempfile.TemporaryDirectory() as tmp:
            folder = Path(tmp) / update.RUNTIME
            folder.mkdir(parents=True)
            for name, data in zip(update.FILES, pin("0.1.0-preview.4")):
                (folder / name).write_text(json.dumps(data))
            with patch.object(update, "releases", return_value=items), \
                    patch.object(update, "previous", side_effect=lambda v: "closed" if "-" in v else None), \
                    patch.object(update.subprocess, "check_output", return_value=b"archive") as fetch, \
                    patch.object(update, "integrity") as verify:
                update.run("check", Path(tmp))
                fetch.assert_called_once_with(["gh", "release", "download", "v0.1.0", "--repo", "Acuo-AI/theseus",
                                               "--pattern", "acuo-theseus-0.1.0.tgz", "--output", "-"], timeout=60)
                verify.assert_called_once_with("0.1.0", items[1]["assets"][0], b"archive")
