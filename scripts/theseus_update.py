import argparse
import base64
import hashlib
import io
import json
from pathlib import Path
import re
import subprocess
import tarfile
import tempfile
from urllib.request import urlopen

NAME = "@acuo/theseus"
ENTRY = f"node_modules/{NAME}"
REPO = "Acuo-AI/tandem"
SOURCE = "Acuo-AI/theseus"
GITHUB = f"https://github.com/{SOURCE}"
FILES = ("package.json", "package-lock.json")
RUNTIME = Path("services/theseus-runtime")
VERSION = re.compile(r"(0|[1-9]\d*)\.(0|[1-9]\d*)\.(0|[1-9]\d*)(?:-([0-9A-Za-z-]+(?:\.[0-9A-Za-z-]+)*))?", re.ASCII)


def command(*args):
    return subprocess.check_output(args, text=True).strip()


def url(v):
    return f"{GITHUB}/releases/download/v{v}/acuo-theseus-{v}.tgz"


def branch(v):
    return f"build/theseus-{v}"


def order(v):
    match = VERSION.fullmatch(v)
    if not match:
        raise ValueError(f"Invalid release version {v}")
    major, minor, patch, suffix = match.groups()
    parts = (suffix or "").split(".")
    return (int(major), int(minor), int(patch), suffix is None,
            [(0, int(p)) if p.isdigit() else (1, p) for p in parts])


def releases():
    pages = command("gh", "api", "--paginate", "--slurp", f"repos/{SOURCE}/releases?per_page=100")
    return [item for page in json.loads(pages) for item in page]


def choose(current, items):
    candidates = {}
    for item in items:
        tag = item["tag_name"]
        v = tag.removeprefix("v")
        if item["draft"] or tag == v or not VERSION.fullmatch(v):
            continue
        preview = "-" in v or item["prerelease"]
        if preview and "-" not in current:
            continue
        if order(v) > order(candidates.get(preview, (current,))[0]):
            candidates[preview] = (v, item)
    return [candidates[k] for k in sorted(candidates)]


def archive(v, item):
    assets = [a for a in item["assets"] if a["name"] == url(v).split("/")[-1]]
    if len(assets) != 1 or assets[0]["browser_download_url"] != url(v):
        raise ValueError(f"Expected one official archive for {v}")
    return assets[0]


def integrity(v, asset, raw):
    if asset["digest"] != "sha256:" + hashlib.sha256(raw).hexdigest():
        raise ValueError("Release digest mismatch")
    with tarfile.open(fileobj=io.BytesIO(raw), mode="r:gz") as tar:
        member, = [m for m in tar.getmembers() if m.name == "package/package.json"]
        if not member.isfile():
            raise ValueError("Invalid package manifest")
        package = json.load(tar.extractfile(member))
    if (package["name"], package["version"], package["license"]) != (NAME, v, "Apache-2.0"):
        raise ValueError("Unexpected package, version or license")
    return "sha512-" + base64.b64encode(hashlib.sha512(raw).digest()).decode()


def version(package, lock):
    packages = lock["packages"]
    pin = packages[ENTRY]
    v = pin["version"]
    order(v)
    if (lock["lockfileVersion"] != 3 or packages[""]["dependencies"] != package["dependencies"]
            or package["dependencies"][NAME] != url(v) or pin["resolved"] != url(v)
            or pin["license"] != "Apache-2.0" or not pin["integrity"].startswith("sha512-")
            or len(base64.b64decode(pin["integrity"][7:], validate=True)) != 64):
        raise ValueError("Runtime manifest and lock must pin a verified Theseus archive")
    return v


def previous(v):
    query = f"repos/{REPO}/pulls?state=all&base=main&head=Acuo-AI:{branch(v)}"
    prs = json.loads(command("gh", "api", query))
    return prs[0]["html_url"] if prs else None


def generate(package, lock, v, checksum):
    package["dependencies"][NAME] = url(v)
    with tempfile.TemporaryDirectory() as tmp:
        manifest, locked = (Path(tmp) / name for name in FILES)
        manifest.write_text(json.dumps(package, indent=2) + "\n")
        locked.write_text(json.dumps(lock, indent=2) + "\n")
        subprocess.run(["npm", "install", "--package-lock-only", "--ignore-scripts", "--no-audit", "--no-fund"],
                       cwd=tmp, check=True, timeout=180)
        result = json.loads(locked.read_text())
        if (json.loads(manifest.read_text()) != package or version(package, result) != v
                or result["packages"][ENTRY]["integrity"] != checksum):
            raise ValueError("Generated lock differs from verified release")
        return manifest.read_bytes(), locked.read_bytes()


def publish(old, v, base):
    head = command("git", "rev-parse", "HEAD")
    paths = set(command("git", "diff", "--name-only", "--no-renames", base, head).splitlines())
    if (command("git", "rev-parse", "HEAD^") != base
            or paths != {str(RUNTIME / f) for f in FILES}):
        raise ValueError("Expected one dependency commit on current main")
    ref = f"refs/heads/{branch(v)}"
    remote = command("git", "ls-remote", "origin", ref)
    if remote and remote.split()[0] != head:
        raise ValueError("Update branch already exists at a different commit")
    if not remote:
        subprocess.run(["git", "push", "origin", f"{head}:{ref}"], check=True)
    title = f"build(deps): bump Theseus from {old} to {v}"
    body = (f"Updates the desktop runtime from [{old}]({GITHUB}/releases/tag/v{old}) "
            f"to [{v}]({GITHUB}/releases/tag/v{v}).\n\n"
            f"[Release notes]({GITHUB}/releases/tag/v{v}) · "
            f"[Compare changes]({GITHUB}/compare/v{old}...v{v})\n\n"
            "Verified the release archive, Apache-2.0 license and locked SHA-512.")
    print(command("gh", "pr", "create", "--repo", REPO, "--base", "main", "--head", branch(v),
                  "--title", title, "--body", body))


def run(mode, root):
    folder = root / RUNTIME
    if not folder.exists():
        folder = root / "services/dsh-runtime"
    manifest, locked = (folder / name for name in FILES)
    if not folder.exists() or NAME not in json.loads(manifest.read_text())["dependencies"]:
        print("Waiting for the first Theseus pin")
        return
    if mode != "check":
        if folder != root / RUNTIME or command("git", "status", "--porcelain"):
            raise ValueError("Use a clean worktree with the migrated runtime")
        if command("git", "remote", "get-url", "--push", "origin").removesuffix(".git") not in (
                f"https://github.com/{REPO}", f"git@github.com:{REPO}"):
            raise ValueError("Unexpected origin")
        base = command("git", "ls-remote", "origin", "refs/heads/main").split()[0]
        if mode == "prepare" and command("git", "rev-parse", "HEAD") != base:
            raise ValueError("Start the update on current main")
    if mode == "open":
        package, lock = (json.loads(command("git", "show", f"{base}:{RUNTIME / f}")) for f in FILES)
    else:
        package, lock = (json.loads(f.read_bytes()) for f in (manifest, locked))
    old = version(package, lock)
    candidates = choose(old, releases())
    if not candidates:
        print(f"Theseus {old} is current")
        return
    for v, item in candidates:
        if mode != "check" and command("git", "branch", "--show-current") != branch(v):
            continue
        prior = previous(v)
        if prior:
            print(f"Already proposed {v} in {prior}")
            continue
        asset = archive(v, item)
        with urlopen(url(v), timeout=60) as response:
            checksum = integrity(v, asset, response.read())
        print(f"Theseus {old} to {v} on {branch(v)}")
        if mode != "check":
            break
    else:
        return
    files = generate(package, lock, v, checksum)
    if mode == "prepare":
        for path, data in zip((manifest, locked), files):
            path.write_bytes(data)
    else:
        if files != (manifest.read_bytes(), locked.read_bytes()):
            raise ValueError("Committed files differ from the verified update")
        publish(old, v, base)


if __name__ == "__main__":
    parser = argparse.ArgumentParser()
    parser.add_argument("mode", choices=["check", "prepare", "open"], default="check", nargs="?")
    run(parser.parse_args().mode, Path.cwd())
