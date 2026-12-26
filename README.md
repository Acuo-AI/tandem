<div align="center">

# [![Tandem by Acuo. A frontier experience for any model.](docs/assets/tandem.png)](https://tandem.acuo.ai/)

[![CI](https://github.com/Acuo-AI/tandem/actions/workflows/ci.yml/badge.svg)](https://github.com/Acuo-AI/tandem/actions/workflows/ci.yml)
[![Last commit](https://img.shields.io/github/last-commit/Acuo-AI/tandem)](https://github.com/Acuo-AI/tandem/commits/main/)
[![Latest release](https://img.shields.io/github/v/release/Acuo-AI/tandem)](https://github.com/Acuo-AI/tandem/releases/latest)
[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Swift 6](https://img.shields.io/badge/Swift-6-F05138?logo=swift&logoColor=white)](apps/tandem-mac)
[![macOS app](https://img.shields.io/badge/macOS-26%2B-000000?logo=apple&logoColor=white)](apps/tandem-mac)

[Website](https://tandem.acuo.ai/) · [Get started](#get-started) · [Docs](https://tandem.acuo.ai/docs/) · [Settings](https://tandem.acuo.ai/docs/settings/)

</div>

**Tandem is [Acuo](https://acuo.ai/)’s open-source AI app for Mac.** Chat, research, write and code with your choice of local or hosted models. You can switch models without losing your conversation or saved memories.

Start a separate chat for each project or keep a conversation going with your companion. You can use tools, work with files and run code in both.

Press <kbd>⌥</kbd> <kbd>⇧</kbd> <kbd>Space</kbd> to open [Quick ask](https://tandem.acuo.ai/docs/companion/#ask-from-another-app) from any app. Drop in a screenshot or a file, ask a question and open the same conversation in Tandem when you need more room.

<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/companion-dark.webp">
    <img alt="A conversation with the companion alongside recent activity, finished documents and upcoming checks." src="docs/assets/companion-light.webp">
  </picture>
</p>

Keep talking while your companion works. Ask a follow-up, change direction or put something aside for later. Click your companion to see what’s ready, what needs your input and what’s coming up.

## Write and revise together

Ask Tandem to turn a conversation into a document. Open the draft beside the chat and tell it what to change.

> The tomatoes shaded the lettuce last year. Move them to the north bed and keep the sowing dates the same.

<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/document-dark.webp">
    <img alt="A planting plan for three raised beds with a sowing calendar open beside the chat that produced it." src="docs/assets/document-light.webp">
  </picture>
</p>

Ask for a [research report](https://tandem.acuo.ai/docs/research/) and follow the links back to the sources. Find it again in **Library** to revise it or save a copy. If you’ll need the same research next month, [save the steps as a skill](https://tandem.acuo.ai/docs/research/#skills) right from the chat.

## Work with files and code

Drop a [folder](https://tandem.acuo.ai/docs/folders/) into a chat. Ask Tandem to find where a setting is used, make a change and run the project’s checks. Review the edits and read the command output in the conversation.

<p>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/assets/folder-dark.webp">
    <img alt="Tandem shows the lines added to a watering log and the results of running make check in the selected folder." src="docs/assets/folder-light.webp">
  </picture>
</p>

Use a model that supports tools and enable commands in **Settings → Tools**. In [Rules](https://tandem.acuo.ai/docs/rules/), you can allow file edits, set commands to **Ask first** and block changes in connected apps. You can make the rules stricter for a single chat.

## Make Tandem yours

| Feature | What you can do |
| --- | --- |
| [Companion](https://tandem.acuo.ai/docs/companion/) | Pick a name and a face. Set a preference like “Give me the recommendation first, then the numbers.” |
| [Models](https://tandem.acuo.ai/docs/models/) | Use one model or pick different ones for planning, doing the work and reading images. Share a model with another Mac. |
| [Memory](https://tandem.acuo.ai/docs/memory/) | Review suggestions, correct a detail or forget it. Memory is off by default. |
| [Schedules](https://tandem.acuo.ai/docs/schedules/) | Get a Monday reading list in the chat you choose. Keep Tandem running and your Mac awake for scheduled checks. |
| [Images](https://tandem.acuo.ai/docs/images/) | Ask about a screenshot with a model that can read images, or connect ComfyUI to make pictures in chat. |
| [Apps](https://tandem.acuo.ai/docs/connections/) | Use Apple Reminders in chat or connect services like GitHub and Home Assistant through MCP. |

**[What leaves your Mac?](https://tandem.acuo.ai/docs/models/#what-leaves-your-mac)** Your chats and approved memories live in Tandem. A hosted provider receives your messages and any context Tandem sends with them, which can include earlier messages, memories and file contents.

## Get started

You’ll need a Mac with Apple silicon running macOS 26 or later and an OpenAI-compatible model server or API. [Connect Ollama, oMLX, llama.cpp or another runtime](https://tandem.acuo.ai/docs/models/#model-runtimes) or [use a hosted model](https://tandem.acuo.ai/docs/models/#use-a-hosted-model). [Web research](https://tandem.acuo.ai/docs/research/#set-up-web-search) and [image generation](https://tandem.acuo.ai/docs/images/#generate-an-image) use separate, optional services.

If you’re upgrading from an earlier build, [check the migration guide first](docs/SETUP.md#mac-settings-and-data).

Install Python 3.14 or later and a version of Xcode with Swift 6.2 or later. Open Xcode once to finish setup, then run these commands in Terminal.

```sh
git clone https://github.com/Acuo-AI/tandem.git
cd tandem
apps/tandem-mac/scripts/deploy.sh
```

1. Choose **Find nearby servers** or enter your provider’s address ending in `/v1`.
2. Add an API key if needed, choose **Connect** and pick a model if prompted.
3. Choose **Start chatting** and send your first message.

[Walk through setup](https://tandem.acuo.ai/docs/) · [Find a setting](https://tandem.acuo.ai/docs/settings/) · [Troubleshoot a connection](https://tandem.acuo.ai/docs/troubleshooting/)

## For contributors

[Contributing](CONTRIBUTING.md) · [Mac app](apps/tandem-mac) · [Setup reference](docs/SETUP.md) · [Memory](docs/NATIVE_MEMORY.md) · [Tools](docs/TOOLS.md) · [MIT license](LICENSE) · [Credits](THIRD-PARTY-NOTICES.md)
