import base64
import os
import subprocess
import tempfile
import time

from fastapi import FastAPI, HTTPException
from pydantic import BaseModel
from PIL import Image

app = FastAPI(title="tandem-image")

MODEL = os.path.expanduser(os.environ.get("TANDEM_IMAGE_MODEL_PATH", "~/models/qwen-image-8bit"))
GEN = os.path.expanduser(os.environ.get("TANDEM_MFLUX_BIN", "~/venvs/tandem/bin/mflux-generate-qwen"))

VISION_LABEL = os.environ.get("TANDEM_VISION_LABEL", "com.tandem.vision")
VISION_PLIST = os.path.expanduser(f"~/Library/LaunchAgents/{VISION_LABEL}.plist")
CODER_SCRIPT = os.path.expanduser(os.environ.get("TANDEM_CODER_SCRIPT", "~/.local/bin/tandem-coder.sh"))


def _vision_ctl(action: str) -> bool:
    domain = f"gui/{os.getuid()}"
    try:
        if action == "pause":
            subprocess.run(["/bin/launchctl", "bootout", f"{domain}/{VISION_LABEL}"],
                           capture_output=True, timeout=30)
            if os.path.exists(CODER_SCRIPT):
                subprocess.run(["/bin/sh", CODER_SCRIPT, "stop"], capture_output=True, timeout=30)
        else:
            subprocess.run(["/bin/launchctl", "bootstrap", domain, VISION_PLIST],
                           capture_output=True, timeout=30)
        return True
    except Exception:
        return False


class GenRequest(BaseModel):
    prompt: str
    style: str = ""
    width: int = 1024
    height: int = 1024
    steps: int = 20
    seed: int | None = None


def _dominant(img: Image.Image) -> str:

    small = img.convert("RGB").resize((64, 64))
    q = small.quantize(colors=5, method=Image.Quantize.FASTOCTREE).convert("RGB")
    colors = q.getcolors(64 * 64) or []
    if not colors:
        r, g, b = small.resize((1, 1)).getpixel((0, 0))
    else:
        colors.sort(reverse=True)
        r, g, b = colors[0][1]
        for _, (cr, cg, cb) in colors:
            mx, mn = max(cr, cg, cb), min(cr, cg, cb)
            if (mx - mn) > 30 and 25 < (cr + cg + cb) / 3 < 230:
                r, g, b = cr, cg, cb
                break
    return f"#{r:02x}{g:02x}{b:02x}"


@app.get("/health")
def health():
    return {"ok": True, "model": MODEL, "exists": os.path.isdir(MODEL)}


@app.post("/vision/pause")
def vision_pause():

    return {"ok": _vision_ctl("pause")}


@app.post("/vision/resume")
def vision_resume():

    return {"ok": _vision_ctl("resume")}


@app.post("/admin/coder/ensure")
def coder_ensure():

    if not os.path.exists(CODER_SCRIPT):
        raise HTTPException(503, "coder script not present on this host")
    try:
        p = subprocess.run(["/bin/sh", CODER_SCRIPT, "ensure"], capture_output=True, timeout=180)
    except subprocess.TimeoutExpired:
        raise HTTPException(504, "coder did not come up in time")
    out = (p.stdout or b"").decode() + (p.stderr or b"").decode()
    if p.returncode != 0:
        raise HTTPException(500, f"coder ensure failed: {out[:300]}")
    return {"ok": True, "already_up": "already up" in out}


@app.post("/admin/coder/stop")
def coder_stop():

    if not os.path.exists(CODER_SCRIPT):
        raise HTTPException(503, "coder script not present on this host")
    try:
        p = subprocess.run(["/bin/sh", CODER_SCRIPT, "stop"], capture_output=True, timeout=30)
    except subprocess.TimeoutExpired:
        raise HTTPException(504, "coder stop timed out")
    return {"ok": p.returncode == 0}


class OpenAIImageRequest(BaseModel):
    prompt: str
    n: int = 1
    size: str = "1024x1024"
    response_format: str = "b64_json"
    model: str | None = None


@app.post("/v1/images/generations")
def openai_generate(req: OpenAIImageRequest):

    if req.response_format != "b64_json":
        raise HTTPException(400, "only response_format=b64_json is supported")
    try:
        w, h = (int(x) for x in req.size.lower().split("x", 1))
    except ValueError:
        raise HTTPException(400, f"unparseable size '{req.size}'. Use WIDTHxHEIGHT")
    out = generate(GenRequest(prompt=req.prompt, width=w, height=h))
    return {"created": int(time.time()), "data": [{"b64_json": out["image_base64"]}]}


@app.post("/generate")
def generate(req: GenRequest):
    full = req.prompt + (f". Art style: {req.style}." if req.style else "")
    out = tempfile.mktemp(suffix=".png")
    cmd = [GEN, "--model", MODEL, "--prompt", full, "--low-ram",
           "--steps", str(req.steps), "--width", str(req.width), "--height", str(req.height),
           "--output", out]
    if req.seed is not None:
        cmd += ["--seed", str(req.seed)]
    try:
        subprocess.run(cmd, check=True, timeout=1200, capture_output=True)
        img = Image.open(out).convert("RGB")
        data = base64.b64encode(open(out, "rb").read()).decode()
        return {"image_base64": data, "dominant": _dominant(img), "width": img.width, "height": img.height}
    except subprocess.CalledProcessError as e:
        raise HTTPException(500, f"mflux failed: {e.stderr.decode()[:300]}")
    finally:
        if os.path.exists(out):
            os.remove(out)
