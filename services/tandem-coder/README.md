# Tandem local coder

The `tandem` command starts opencode with an MLX coding model. It checks the model endpoint first and wakes the server over SSH when needed. The chat service can keep running on its own host.

## Prepare the host

Install `mlx-lm` in `~/venvs/tandem` on an Apple Silicon host. The server runs `mlx-community/Qwen3-Coder-30B-A3B-Instruct-4bit-dwq-v2` on port 8084. It uses about 17 GB of memory while running.

Run these commands from the repository root on the client, using your SSH destination.

```sh
export TANDEM_CODER_SSH_HOST="your-coder-host"
ssh -- "$TANDEM_CODER_SSH_HOST" 'mkdir -p ~/.local/bin'
scp services/tandem-coder/tandem-coder.sh "$TANDEM_CODER_SSH_HOST:~/.local/bin/tandem-coder.sh"
ssh -- "$TANDEM_CODER_SSH_HOST" 'chmod +x ~/.local/bin/tandem-coder.sh'
```

The host script accepts `ensure`, `start`, `status` and `stop`. The image service uses the same script to release memory before an image batch.

## Set up the client

Install opencode. Put the two client commands on your path.

```sh
mkdir -p ~/.local/bin ~/.config/opencode
install -m 755 services/tandem-coder/tandem ~/.local/bin/tandem
install -m 755 services/tandem-coder/tandem-stop ~/.local/bin/tandem-stop
```

Merge the `tandem` provider from [opencode.json](opencode.json) into `~/.config/opencode/opencode.json`. For a first installation you can copy the file. Use the same model URL for the provider's `baseURL` and `TANDEM_CODER_ENDPOINT`. Both default to `http://localhost:8084/v1`. Set them to your host's URL when the model runs elsewhere. Set `TANDEM_CODER_MODEL` to select another registered provider and model.

For an existing setup, keep your endpoint and SSH destination when updating the variable names. Update the client commands, host script and provider together.

## Run

```sh
tandem
tandem ~/some/project
tandem run "Summarize the changes in this branch"
tandem -c
tandem-stop
```

Use `-c` to continue the last session. An already running endpoint works without SSH. To stop the model, `tandem-stop` needs `TANDEM_CODER_SSH_HOST` and returns the SSH command's exit status.
