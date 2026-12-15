# OpenRouter evaluation

Tandem can use OpenRouter as an OpenAI-compatible endpoint. This guide prepares an optional cloud evaluation. Normal conversations can contain persona, memory, knowledge, attachments, and tool results. Use the isolated synthetic harness below to evaluate a provider before connecting normal chat.

## Model identity

Checked against the [OpenRouter catalog](https://openrouter.ai/api/v1/models) on October 5, 2026:

| Field | Catalog value |
| --- | --- |
| API model ID | `qwen/qwen3.8-flash` |
| Display name | Qwen: Qwen3.8 Flash |
| Linked weights | `Qwen/Qwen3.8-Flash-Next` |
| Inputs / output | Text, images, video / text |
| Context / maximum completion | 1,000,000 / 131,072 tokens |
| Tool parameters | `tools`, `tool_choice` |
| Reasoning | Optional, enabled by default |
| Input / output price | $0.15 / $0.47 per million tokens |
| Cache read / write price | $0.016 / $0.20 per million tokens |

There is no separate `qwen/qwen3.8-flash-next` entry in that catalog snapshot. [Qwen describes](https://huggingface.co/Qwen/Qwen3.8-Flash-Next) the hosted Qwen3.8 Flash as the official version based on Flash Next with additional production features. The catalog link establishes that relationship; it does not establish identical inference behavior to the open checkpoint. Choose the hosted ID explicitly before testing it. No harness default substitutes a different model.

[OpenRouter's model page](https://openrouter.ai/qwen/qwen3.8-flash) lists Alibaba Cloud Int. as a provider. Public listing does not prove account access or successful inference. Refresh the catalog and prices before each live run. Streaming and native app compatibility require separate validation. The harness covers non-streamed tool calling, a tool-result continuation, and one image input. It does not test video, audio, durable tasks, or native chat lifecycle behavior.

## Existing secure setup

In Tandem, open **Settings > Endpoints > Saved endpoints**. Choose **Add endpoint** for your first connection or **Add** if you already have one. Enter OpenRouter as the saved name, `https://openrouter.ai/api/v1` as the base URL and your key in **API key**. Choose **Save**. This can change the active endpoint. Tandem saves the key in the Mac Keychain, separate from settings and conversations.

Then open **Settings > Model**, refresh discovery, and explicitly choose the approved exact model ID. For `qwen/qwen3.8-flash`, the current bundled name rules fall back to text-only. Under **Capabilities**, enable image input and tool calling, and set images per request to one for this evaluation. Do not configure a vision bridge for the direct-image smoke test. This guide does not modify saved endpoints, capabilities, credentials, or the active model.

The standalone harness reads `OPENROUTER_API_KEY` from its environment only for an authorized live run. It doesn't read the Mac Keychain, Tandem settings, conversations, memory, home files or project files. Keep keys out of this repository, command arguments, reports and chat.

## Synthetic smoke test

From the repository root, the free preflight fetches the public catalog without authorization headers:

```sh
python3 scripts/openrouter_smoke.py --model qwen/qwen3.8-flash
```

Offline tests use only mocked model responses and make no network calls:

```sh
python3 -m unittest discover -s scripts/tests -p 'test_openrouter_smoke.py' -v
```

A live run requires both an exact model choice and explicit budget approval. After the person paying approves that model and a $0.01 test budget, with the credential already securely supplied to the process:

```sh
python3 scripts/openrouter_smoke.py --model qwen/qwen3.8-flash --live --approved-budget-usd 0.01
```

The budget flag records approval; its presence is not a substitute for obtaining approval. At the catalog prices above, three requests with 4,096 input tokens allowed for each and at most 256 output tokens each forecast **$0.00220416**. Input tokens are an estimate, including image tokenization, not a provider-enforced token ceiling. The budget is a preflight and between-request stop condition, not an account spending limit or a guarantee against overbilling. Provider price ceilings reject routes above the catalog token rates. Reported usage cost is required before the next request. No purchases or automatic retries occur.

The first request offers only `synthetic_add`, with `tool_choice: "auto"`, and asks for `synthetic_add(19, 23)`. The harness validates the exact name and arguments, calculates 42 locally, and sends a sanitized assistant/tool exchange for the second request. The third request contains a programmatically generated 32 by 32 red PNG and asks for its color. No arbitrary returned tool executes. Calls, outputs, response size, and individual HTTP operations are bounded. HTTP redirects are refused. Unknown models, moving aliases, unsupported capabilities, tiered or additional pricing, invalid tool arguments, response-model mismatches, missing usage, and incomplete completions stop the run.

Reports contain the exact model, pass/fail checks, durations, and reported costs. Response bodies, authorization headers, and keys are withheld on errors. A failed request can still incur cost; consult the provider's usage page if a failure prevents a usage receipt. A mocked pass establishes harness behavior only. Only a successful authorized live run establishes provider behavior.

## Test with the key saved in Tandem

If you've saved your OpenRouter key in Tandem, select that endpoint before testing. The native test uses the saved key without asking you to enter or export it. Run these commands from `apps/tandem-mac`.

```sh
swift build
.build/debug/Tandem --openrouter-smoke --credential-status
.build/debug/Tandem --openrouter-smoke --access-status
.build/debug/Tandem --openrouter-smoke --model qwen/qwen3.8-flash
```

`--credential-status` reports whether Tandem can read the selected credential without a Keychain prompt. It includes the read status and never prints the key. `--access-status` checks the credential against OpenRouter's key endpoint. `--model` alone refreshes the public catalog and forecast without reading the key. These commands leave settings and credentials unchanged. The model ID comes from the command line.

With the model and credit usage authorized, run:

```sh
.build/debug/Tandem --openrouter-smoke --model qwen/qwen3.8-flash --live --approved-budget-usd 0.01
```

This uses the native request builder and response parser with fresh synthetic messages. It does not initialize the app's configuration store, import a persona, load conversations, enable tools, or access project/Home data. The only callable test tool adds the fixed integers. The saved key stays in the native process and is sent only as authentication to the saved, validated OpenRouter HTTPS API root. No environment key fallback or second credential lookup is attempted. Redirects, persistent URL caches, and cookie storage are disabled. Each request has a 45-second resource deadline and a two-megabyte response limit.

If the saved credential cannot be read without user interaction, the command stops without opening a Keychain prompt. A successful credential-availability check is not authentication validation. An HTTP authentication, account-limit, or provider error stops the test without retries or alternate keys. Both harnesses use the same three-request plan and forecast, and both stop between requests when reported cost leaves insufficient budget. The native command reports each usage receipt before checking the final result.

`mise run check` includes the offline native provider self-test. Run it separately with `.build/debug/Tandem --provider-smoke-selftest`. Native provider smoke results do not establish API worker integration: the server's `model_client` authentication path is separate.


## Diagnose a routing failure

A model can advertise `tool_choice` while supporting only some of its modes. The [Qwen3.8 Flash endpoint metadata](https://openrouter.ai/api/v1/models/qwen/qwen3.8-flash/endpoints) currently advertises `auto` and `none`, but not `required` or a forced named `function`. Sending a forced function can therefore return HTTP 404 even when the model and tool-capable provider are available. Both harnesses use `auto`, matching Tandem's native client, and fail the test unless the model actually calls the one permitted synthetic tool with the exact expected arguments.

The native harness can isolate each surface while retaining the same saved credential and exact model:

```sh
.build/debug/Tandem --openrouter-smoke --model qwen/qwen3.8-flash --case minimal-text --live --approved-budget-usd 0.01
.build/debug/Tandem --openrouter-smoke --model qwen/qwen3.8-flash --case tools --live --approved-budget-usd 0.01
.build/debug/Tandem --openrouter-smoke --model qwen/qwen3.8-flash --case image --live --approved-budget-usd 0.01
```

Each invocation requires prior credit authorization. `minimal-text` sends just model, synthetic messages, `stream: false`, and `max_tokens: 256`. It uses provider/account defaults without custom routing or reasoning parameters and never changes those settings. It may spend its output allowance on reasoning if the model defaults to thinking. `tools` performs the validated call and continuation; `image` independently submits the generated PNG. Those cases retain price ceilings, required-parameter routing, disabled provider fallbacks, and disabled reasoning. Omit `--case` for the original three-request combined test. The displayed three-request forecast remains a catalog-based estimate for each smaller case. Minimal text has no per-route price ceiling; the account/key cap remains authoritative.
