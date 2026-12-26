<div align="center">

# [![Tandem by Acuo. A frontier experience for any model.](docs/assets/tandem.png)](https://acuo.ai/)

[![CI](https://github.com/Acuo-AI/tandem/actions/workflows/ci.yml/badge.svg)](https://github.com/Acuo-AI/tandem/actions/workflows/ci.yml)
[![Last commit](https://img.shields.io/github/last-commit/Acuo-AI/tandem)](https://github.com/Acuo-AI/tandem/commits/main/)
[![Latest release](https://img.shields.io/github/v/release/Acuo-AI/tandem)](https://github.com/Acuo-AI/tandem/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](apps/tandem-mac)
[![macOS app](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white)](apps/tandem-mac)

</div>

Tandem is [Acuo](https://acuo.ai/)’s open-source AI companion for Mac. You can switch between local and hosted models without losing your conversation or saved memories.

## What you can do

- Keep chatting while your companion works on a task. Change direction or pick it up later.
- Find files, edit documents and run code in folders you choose.
- Research a question and get a report with links to the sources.
- Generate images right in the conversation.
- Schedule a recurring check and get the results in chat.

You decide what Tandem can do on its own and when it needs to ask.

Tandem saves your chats and memories on your Mac. If you use a hosted model, your provider receives your messages and the context Tandem sends with them.

## Get started

You’ll need a Mac with Apple silicon running macOS 26 or later and an OpenAI-compatible model server or API. [Web research and image generation](docs/SETUP.md#quick-start-the-mac-app-on-its-own) need separate services.

The Mac app bundles [Theseus](https://github.com/Acuo-AI/theseus) and Node. You can use your chosen model without installing either separately.

If you’re upgrading from an earlier build, [check the migration guide first](docs/SETUP.md#mac-settings-and-data).

With Swift 6.2+ and Python 3.14+ installed, run this from the repository root to build and install Tandem.

```sh
apps/tandem-mac/scripts/deploy.sh
```

Open Tandem and choose **Find nearby servers** or enter your provider’s `/v1` address. Add an API key if needed, then pick a model.

[Setup](docs/SETUP.md) · [Memory](docs/NATIVE_MEMORY.md) · [Tools](docs/TOOLS.md) · [Contributing](CONTRIBUTING.md) · [MIT license](LICENSE) · [Credits](THIRD-PARTY-NOTICES.md)
