# Tandem vision

Tandem can send attached images to this OpenAI-compatible endpoint when the selected chat model cannot accept them. Install `mlx-vlm` in a Python 3.12 environment at `~/venvs/tandem` on an Apple Silicon host.

## Run

```sh
~/venvs/tandem/bin/python -m mlx_vlm.server --host 0.0.0.0 --port 8082 \
  --model mlx-community/Qwen3-VL-8B-Instruct-4bit
```

## Run with launchd

From the repository root on the vision host, install the template into the user's GUI session.

```sh
sh scripts/install-launchd.sh services/tandem-vision/tandem-vision.plist.template
launchctl kickstart -k gui/$(id -u)/com.tandem.vision
```

The installer uses `bootstrap` so the service belongs to the GUI session even when you connect over SSH. Stop any earlier job serving the same port before starting this one.

## Verify

```sh
curl -fsS http://localhost:8082/v1/models
```

Check that Qwen3-VL is listed. Send an image with an `image_url` part to `/v1/chat/completions` to test the response. Configure Tandem with the host's URL ending in `:8082/v1`.
