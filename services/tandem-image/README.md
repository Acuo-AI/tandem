# Tandem image generation

This Apple Silicon service runs Qwen-Image through the mflux command line. It accepts OpenAI image requests at `/v1/images/generations` and native requests at `/generate`.

## Run

Use a Python environment at `~/venvs/tandem` with FastAPI, uvicorn, Pillow and mflux installed. Put the 8-bit model at `~/models/qwen-image-8bit`. Run the server from this directory.

```sh
~/venvs/tandem/bin/uvicorn app:app --host 0.0.0.0 --port 8083
```

For launchd, put `app.py` in `~/tandem-image` and run `sh scripts/install-launchd.sh services/tandem-image/tandem-image.plist.template` from the repository root on the image host. Stop any earlier job on the same port first.

Set `TANDEM_IMAGE_MODEL_PATH` and `TANDEM_MFLUX_BIN` to keep an existing model or executable in its current location. Use `TANDEM_VISION_LABEL` and `TANDEM_CODER_SCRIPT` if the other services have different launch settings. Pass these values to the process that starts the service.

The native endpoint accepts a prompt and optional style, width, height, steps and seed. It returns a base64 image, its dominant color and its dimensions.

## Share memory with the other models

The image model can use about 34 GB of memory. If there isn't room for both models, pause vision before generating images and restore it afterward.

```sh
launchctl bootout gui/$(id -u)/com.tandem.vision
```

```sh
launchctl bootstrap gui/$(id -u) ~/Library/LaunchAgents/com.tandem.vision.plist
launchctl kickstart -k gui/$(id -u)/com.tandem.vision
```

The `/vision/pause` endpoint also stops the on-demand coder when its script is installed. `/vision/resume` restores vision. The next coding session starts the coder again.
