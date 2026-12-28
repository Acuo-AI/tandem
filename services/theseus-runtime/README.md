# Theseus in Tandem

Tandem downloads the compiled [Theseus release](https://github.com/Acuo-AI/theseus/releases) during the build. The manifest pins the versioned archive and the lockfile records its SHA-512 integrity. A clean build needs no registry login, separate Theseus checkout or globally installed harness.

From the root of this repo with Node 24.22.3 or newer, run

~~~sh
mise run theseus-deps
mise run theseus-test
mise run native-theseus-test
~~~

The last command runs the Mac app with disposable stores and scripted model replies. The app bundles the worker and its dependencies when packaged. Startup verifies the sealed file inventory. No packages are installed at launch.

## Who does what

Theseus manages the run, checkpoints, tool proposals and continuation after a result. Tandem chooses the model, keeps credentials, checks permissions, runs authorized actions and verifies receipts. Window guidance and control send an observation reference and receive an opaque answer reference. Images and coordinates stay in Tandem.

The foreground worker reads a command and any saved state from standard input. It uses the Theseus engine and returns events to Tandem. A tool proposal also carries the engine checkpoint. Tandem verifies each event against the request and binds the checkpoint to the same run and revision before saving it. Research and document work use the same interface with no tools.

Each checkpoint includes every offered tool’s schema, even when the model uses just one tool. The Mac tests pair image generation with history and research to catch a seed bound that breaks unrelated calls. They also check that a measurement keeps all 17 significant digits when Swift and Node exchange a receipt. Connected services keep their own number checks.

The delegated worker accepts the current assignment, host tools, model budget and last saved batch. The app keeps the complete event log and sends the active history. Each result must correspond to the saved call in order. Large histories can be summarized without discarding the original receipts. Older saved batches can be restored from their checked proposals without contacting a model or replaying an action.

## Updating Theseus

Choose the compiled archive from a GitHub release. Review the version, license and archive digest, update the direct dependency URL and regenerate the lockfile with lifecycle scripts disabled. Check the installed package and notices. Run the tests above and exercise the packaged app outside the checkout. Revert the manifest and lockfile together to restore a previous pin. Existing installations keep their bundled version until the app is replaced.
