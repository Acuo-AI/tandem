from pathlib import Path
import runpy
import shutil
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[3]


def test_app_starts_with_only_packaged_sources(tmp_path):
    package = runpy.run_path(str(ROOT / "apps/tandem-mac/scripts/package_runtime.py"))
    for entry in package["SOURCES"]:
        source = ROOT / entry
        assert source.is_file() and not source.is_symlink()
        if source.suffix != ".py":
            continue
        assert source.parent == ROOT / "prototypes/pi_assistant"
        target = tmp_path / entry
        target.parent.mkdir(parents=True, exist_ok=True)
        shutil.copyfile(source, target)
    probe = """
import asyncio
from pathlib import Path
import runpy
import sys

path = Path("prototypes/pi_assistant/app_bridge.py").resolve()
create_app = runpy.run_path(str(path))["create_app"]

async def verify():
    app = create_app(Path("state"), "node")
    async with app.router.lifespan_context(app):
        runtime = app.state.runtime
        assert {"document", "pi_worker"} <= set(runtime.dispatcher.workers)
        assert runtime.store.list(1) == []
        for name, module in tuple(sys.modules.items()):
            if name.startswith("pi_assistant."):
                assert Path(module.__file__).resolve().parent == path.parent

asyncio.run(verify())
"""
    subprocess.run([sys.executable, "-I", "-B", "-c", probe], cwd=tmp_path, check=True, timeout=20)
