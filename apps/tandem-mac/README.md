# Tandem (macOS app)

Native SwiftUI client for Tandem. Text chat streams directly from a configured OpenAI-compatible
`/v1` endpoint and stores conversations in `~/.tandem/tandem.sqlite`. Chat, the companion,
Library, Scheduled, Plugins (in the rail), memory, projects and work in folders you add all run
in the app with no other service. vera-api is optional and only adds its own server features.

## Develop

Install Node 24.22.3 or newer for the execution runtime. Start in the repository root.

```sh
mise run dsh-deps
cd apps/tandem-mac
swift build
.build/debug/Tandem --selftest
.build/debug/Tandem --shot out.png --view chats
```

Run `swift run` in `apps/tandem-mac` to launch the app. For other screenshots, replace `chats` with `scheduled`, `artifacts`, `integrations`, `memory`, `settings` or `onboarding`. The diagnostic command `.build/debug/Tandem --dump-context` prints the assembled system context, which can include your personal settings.

Open Settings (⌘,) to configure a model endpoint ending in `/v1`. Tandem saves settings in `~/.tandem/config.json` and endpoint keys in the Mac Keychain. Use `owner_name` for your name and `tandem_api_base` for the optional `vera-api` address. For manually added endpoints, `TANDEM_MODEL_BASE`, `TANDEM_MODEL_API_KEY` and `TANDEM_MODEL` override the saved address, key and model. Servers added through **Find nearby servers** keep their own values. See [Mac settings and data](../../docs/SETUP.md#mac-settings-and-data) for upgrades and older settings.

A fresh install starts with empty chat history. Tandem doesn't import Open WebUI conversations. You can [migrate knowledge collections](../../docs/SETUP.md#migrating-open-webui-knowledge-collections) into the `vera-api` document store. The app has no Pulse screen. Pulse cards you previously continued in a chat keep their text, citations and provenance in that conversation.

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

General companion work uses the bundled DSH libraries through app-owned model and tool adapters. The package includes its dependencies and needs no global DSH installation. The app never installs packages at launch.

In `apps/tandem-mac`, run `scripts/package.sh` to build `build/Tandem.app`. The following fixture uses a fresh data directory and simulated credentials and model responses.

```sh
build/Tandem.app/Contents/MacOS/Tandem --pi-candidate-contract --root /tmp/tandem-packaged-fixture
```

To check cancellation, recovery after a forced quit and integrity with checkout access denied, copy the package outside the checkout. Run the portable contract from the repository root with the development Python environment.

```sh
python3 scripts/tests/packaged_runtime_contract.py --app /tmp/tandem-portable/Tandem.app --output-dir /tmp/tandem-portable/evidence
```

These are offline fixture checks. Clean-user onboarding, real provider access, signing distribution policy and target-device validation remain separate requirements. User settings, conversations and credentials are never package inputs.

From `apps/tandem-mac`, run `scripts/deploy.sh` to package and install to `/Applications`. Set `TANDEM_STUDIO_HOST` to an SSH destination to install on a second Mac too. For a local install only, leave both `TANDEM_STUDIO_HOST` and `VERA_STUDIO_HOST` unset.

The version comes from the root `VERSION` file. The build number is the short Git commit hash. Packaging uses ad-hoc signing unless you configure a [local signing identity](../../docs/SETUP.md#stable-signing-for-local-builds). Weather requires a Developer ID build with a matching [WeatherKit profile](../../docs/SETUP.md#apple-weather-signing).

### First launch of an ad-hoc build

An ad-hoc build isn't notarized. If macOS blocks a downloaded copy, review [Apple's guidance on opening apps from unknown developers](https://support.apple.com/guide/mac-help/open-a-mac-app-from-an-unknown-developer-mh40616/mac). If you've verified the source and trust the app, open **System Settings > Privacy & Security** after trying to launch Tandem and look for **Open Anyway**.

A copy you build with `deploy.sh` is local. The installer preserves the bundle's existing attributes, including quarantine if present.

## Persistent assistant experiment

The Pi experiment uses the existing native window, sidebar, transcript, composer and task cards. The companion conversation is separate from focused chats created with New chat. Assistant messages and pending requests stay in the isolated Pi session journal; they are not inserted into focused-chat history or submitted to its turn scheduler. Leaving the companion conversation keeps its background tasks running.

Normal launch preserves the existing configuration and shows the assistant as disconnected until an app-owned session is supplied. There is no automatic test runtime or cloud connection. The old standalone prototype shell is not the native app frontend.

`--pi-native-contract` exercises the native presentation adapter headlessly with the app-owned mock provider. Supply the same explicit `--root`, `--repo`, `--python`, `--node` and `--port` arguments as the Pi candidate contract. `--pi-native-reopen-contract` verifies the saved session after that process exits. These contracts make no real credential or model calls.

The explicitly requested `--pi-candidate-mock` visual fixture now enters through `TandemApp` and `ContentView`. It requires `CFFIXED_USER_HOME` to point to a separate disposable home, and both `--root` and any `TANDEM_CONFIG_DIR` override, including one set under the older name, must stay inside that home. Its focused chats have separate local history and no model connection. Native assistant attachments and ratings remain unavailable; classic chat retains its existing controls. Output buttons reveal validated workspace files in Finder.

Task approval uses the exact decision displayed. Recovery first refreshes the original reply and tasks; Continue without reply archives that request without resending or stopping its work. A changed draft is preserved. No visual acceptance or live cloud-model result is implied by the headless contracts.
