# Tandem (macOS app)

Native SwiftUI client for Tandem. Text chat streams directly from a configured OpenAI-compatible
`/v1` endpoint and stores conversations in `~/.tandem/tandem.sqlite`. Chat, the companion,
Library, Scheduled, Plugins (in the rail), memory, projects and work in folders you add all run
in the app with no other service. vera-api is optional and only adds its own server features.

## Develop
```bash
swift run                       # dev build + launch
swift build                     # compile check
.build/debug/Tandem --selftest    # headless: native transport, persistence, importers, stores
.build/debug/Tandem --shot out.png --view chats   # render a screenshot; other views include scheduled, artifacts, integrations, memory, settings and onboarding
.build/debug/Tandem --dump-context   # print the assembled per-request system context, section by section
```
Config lives in `~/.tandem/config.json`, editable in-app via Settings (⌘,): `model_base`,
`model_api_key`, `model`, `tandem_api_base`, and `owner_name`. The model base must
end in `/v1`; its key is optional. `TANDEM_MODEL_BASE`, `TANDEM_MODEL_API_KEY`, and `TANDEM_MODEL`
override file values. First launch with no native model config opens onboarding. The app is
standalone: chat, history, memory, and tools need only the model endpoint, and every other
surface degrades cleanly when its optional service is unset.

Chat history starts fresh on a native install by design; prior Open WebUI conversations are
not imported. Knowledge collections are the one dataset carried over, migrated server-side
into the vera-api document store (see `docs/SETUP.md`). The app has no Pulse screen. Pulse
cards that were continued into a chat earlier stay in that chat as native conversations, with
their text, citations and provenance saved locally.

Native tools live in Settings, Tools and are disabled by default. Apple Reminders runs
locally after macOS permission. Web search and research use the SearXNG URL saved in Settings,
Search; with no search URL they are unavailable and their rows say so. Reading a page you link
needs no search URL.
Research reports render with citation chips and a numbered sources row that persist with the
conversation.

Advanced model controls (Settings, Model, Advanced) tune per-model request parameters:
sampling, tokens and stops, reasoning, streaming, a context-length ceiling, and custom
chat-template-kwargs entries. Overrides are stored per endpoint profile and model in
`native_chat.parameterOverrides`; unset controls are omitted from the payload, capability
gating follows the model's profile (including the reasoning flag), and
`TANDEM_CHAT_TEMPLATE_KWARGS` still replaces the kwargs object wholesale when set. The
section's Last request panel shows the resolved parameter set for the most recent send.

Config-driven tools extend the same registry. A JSON declaration dropped in
`~/.tandem/tools.d/` loads at startup and again on every Settings save, and a valid one joins
the built-ins in Settings, Tools, the tool-calling loop, and the confirmation path exactly
like a native tool defined in code.

`NativeContextAssembler` builds each request's system context deterministically, in a fixed
order: app policy, the active persona, user context, per-conversation instructions, session
facts (date, time, owner name), recalled memory, a world-model seam, and capability context (per-tool usage contracts plus the ask,
artifact, chart, and citation format contracts, injected only when the model and
configuration support them; citations join only when a research-capable tool is active). Every section has a character cap, identical inputs assemble byte-identical context,
and `--dump-context` shows exactly what a request would contain.

The prompt library (Settings, Persona) manages that user-authored text in the local
database: personas with one active selection, user-context profiles, and reusable prompts
inserted into the composer as message text. Every save keeps a revision snapshot with exact
restore, entries import and export as markdown with a small front-matter header, and
validation rejects oversize content, credential-shaped text, and anything claiming the
policy scope. The legacy single system prompt migrates in as the default persona on first
launch. Per-conversation instructions live on the conversation row and are edited from a
chip above the composer.

## Package & install

Packaging requires Python 3.14 or later on the build machine. `package.sh` bundles an arm64 Python 3.12 runtime, Node 24, the pinned Pi 1.0.4 SDK and the DSH execution libraries, so the packaged Pi experiment does not need a checkout or developer tools on its destination Mac. This app requires macOS 26 or later. Normal launch still opens the existing native app; bundling the runtime does not enable a live Pi assistant automatically.

Runtime inputs are pinned in `runtime/runtime-lock.json` and the Pi and DSH npm locks. Assembly verifies every download and never executes package installation scripts. `TANDEM_RUNTIME_CACHE` chooses the download cache. With `TANDEM_RUNTIME_OFFLINE=1`, all pinned inputs must already be present. The bundle includes dependency notices and a complete inventory whose digest is compiled into the executable. Startup checks this seal and every runtime file before execution. Developer-path overrides remain available only as a complete `--repo`, `--python`, `--node` set; ordinary development builds cannot implicitly load a bundled runtime.

General companion work uses the bundled DSH libraries through app-owned model and tool adapters. The package carries its exact dependency tree and needs no global DSH installation. For a source build, install `services/dsh-runtime` dependencies from the repository root with `npm ci --ignore-scripts --no-audit --no-fund --prefix services/dsh-runtime` and make Node 24.9 or newer available on PATH. The app never installs packages at launch.

The packaged headless fixture uses a fresh explicit data directory and injected credentials and model responses:

```sh
build/Tandem.app/Contents/MacOS/Tandem --pi-candidate-contract --root /tmp/tandem-packaged-fixture
```

For checkout-denied cancellation, real process-kill recovery and integrity checks, copy the package outside the checkout and run the portable contract from the repository with the development Python environment:

```sh
python3 scripts/tests/packaged_runtime_contract.py --app /tmp/tandem-portable/Tandem.app --output-dir /tmp/tandem-portable/evidence
```

These are offline fixture checks. Clean-user onboarding, real provider access, signing distribution policy and target-device validation remain separate requirements. User settings, conversations and credentials are never package inputs.

```bash
scripts/package.sh              # -> build/Tandem.app
scripts/deploy.sh               # package + install to /Applications (+ a second Mac if configured)
TANDEM_STUDIO_HOST=user@my-other-mac scripts/deploy.sh
```
The version comes from the root `VERSION` file, and the build number is the git short sha. Packaging signs ad-hoc unless a local signing identity is configured, see [stable signing for local builds](../../docs/SETUP.md#stable-signing-for-local-builds). Weather needs a Developer ID build with its WeatherKit profile, see [Apple Weather signing](../../docs/SETUP.md#apple-weather-signing).

### First launch of an ad-hoc build
An ad-hoc signed build isn't notarized, so Gatekeeper will block a double-click
on a downloaded copy. A copy you build and install with `deploy.sh` isn't downloaded, so macOS doesn't quarantine it, and installing keeps whatever attributes the copy had. For a downloaded copy, either right-click → **Open** once, or:
```bash
xattr -dr com.apple.quarantine /Applications/Tandem.app
```
`spctl --assess` will report it as rejected: expected for ad-hoc; it still runs.


## Persistent assistant experiment

The Pi experiment uses the existing native window, sidebar, transcript, composer and task cards. The companion conversation is separate from focused chats created with New chat. Assistant messages and pending requests stay in the isolated Pi session journal; they are not inserted into focused-chat history or submitted to its turn scheduler. Leaving the companion conversation keeps its background tasks running.

Normal launch preserves the existing configuration and shows the assistant as disconnected until an app-owned session is supplied. There is no automatic test runtime or cloud connection. The old standalone prototype shell is not the native app frontend.

`--pi-native-contract` exercises the native presentation adapter headlessly with the app-owned mock provider. Supply the same explicit `--root`, `--repo`, `--python`, `--node` and `--port` arguments as the Pi candidate contract. `--pi-native-reopen-contract` verifies the saved session after that process exits. These contracts make no real credential or model calls.

The explicitly requested `--pi-candidate-mock` visual fixture now enters through `TandemApp` and `ContentView`. It requires `CFFIXED_USER_HOME` to point to a separate disposable home, and both `--root` and any `TANDEM_CONFIG_DIR` override, including one set under the older name, must stay inside that home. Its focused chats have separate local history and no model connection. Native assistant attachments and ratings remain unavailable; classic chat retains its existing controls. Output buttons reveal validated workspace files in Finder.

Task approval uses the exact decision displayed. Recovery first refreshes the original reply and tasks; Continue without reply archives that request without resending or stopping its work. A changed draft is preserved. No visual acceptance or live cloud-model result is implied by the headless contracts.
