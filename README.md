<p align="center">
  <a href="https://yatofix.com/wispad/en"><img src="docs/images/banner-en.webp" alt="Wispad. Talk. It's typed. Dictation for Mac, free and open source." width="100%"></a>
</p>

<p align="center">
  <a href="https://github.com/samirmedani/wispad/releases/latest/download/Wispad.dmg"><img src="https://img.shields.io/badge/Download%20for%20Mac-f0381b?style=for-the-badge&logo=apple&logoColor=white" alt="Download for Mac"></a>
</p>

<p align="center">
  <a href="https://github.com/samirmedani/wispad/releases"><img src="https://img.shields.io/github/v/release/samirmedani/wispad?label=version&color=141211" alt="Version"></a>
  <img src="https://img.shields.io/badge/macOS-14%2B-141211" alt="Runs on macOS 14 or later">
  <a href="LICENSE"><img src="https://img.shields.io/badge/license-MIT-141211" alt="MIT license"></a>
  <a href="https://github.com/samirmedani/wispad/actions/workflows/ci.yml"><img src="https://img.shields.io/github/actions/workflow/status/samirmedani/wispad/ci.yml?branch=main&label=checks" alt="Checks"></a>
  <a href="https://github.com/samirmedani/wispad/releases"><img src="https://img.shields.io/github/downloads/samirmedani/wispad/total?label=downloads&color=141211" alt="Downloads"></a>
</p>

<p align="center">
  <a href="https://yatofix.com/wispad/en">Website</a> · <a href="CHANGELOG.md">What's new</a> · <a href="CONTRIBUTING.md">Contribute</a> · <a href="README.fr.md">Français</a>
</p>

Hold a key, talk, let go: your words appear where your cursor is, punctuated and tidied up. In every Mac app. The speech
model runs on your Mac, so there is no account, no API key and nothing to pay, and your voice stays home.

> **Said:** Um, let's meet on Tuesday, no wait, Thursday at two thirty pm.<br>
> **Typed:** Let's meet on Thursday at 2:30 PM.

## Install

[Download Wispad.dmg](https://github.com/samirmedani/wispad/releases/latest/download/Wispad.dmg), open it and drag Wispad
to Applications. Or, with [Homebrew](https://brew.sh):

```sh
brew tap samirmedani/wispad https://github.com/samirmedani/wispad
brew install --cask samirmedani/wispad/wispad
```

The app is signed and notarized by Apple, and updates itself in one click. A short tour sets up the microphone, lets you
try it, then asks macOS for permission to type in your other apps. macOS words that last step alarmingly:
[here is what it means](https://yatofix.com/wispad/en/install).

You need macOS 14 or later. Dictating without a connection takes an Apple silicon Mac; on an Intel Mac, Wispad works with
an online service and your own key.

## Use it

| Press | What happens |
| :--- | :--- |
| Hold <kbd>fn</kbd> | Wispad listens while you hold it, and types when you let go. |
| <kbd>fn</kbd> <kbd>fn</kbd> | Hands-free. Press once more to finish. |
| <kbd>⇧</kbd> while you talk | Finishes, types, then presses Return for you. |
| <kbd>esc</kbd> | Cancels. Nothing is typed. |

A single tap does nothing, on purpose. You can pick another key in Settings › Dictation.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/journal-en-dark.webp">
    <img src="docs/images/journal-en-light.webp" alt="Wispad's journal: today's dictations, each with the time and the app it was typed into" width="820">
  </picture>
</p>

## What it does

- **Tidies what you say.** Ums go, corrections made out loud are applied, and dates, times, amounts and units are written
  properly. All of it on your Mac.
- **Shows its work.** Every dictation keeps its recording and the word-for-word version, so you see what was removed.
- **Loses nothing.** If the text can't be pasted, it waits in the journal. If something fails, the recording is there to
  transcribe again.
- **Learns your words.** Fix a name once and Wispad offers to remember it.
- **Speaks 14 languages.** English, French, German, Spanish, Italian, Portuguese, Dutch, Polish, Greek, Arabic, Chinese,
  Japanese, Korean and Vietnamese.
- **Hears you in a noisy room,** and when you speak very softly.
- **Syncs if you want it to,** through your own iCloud, S3 or WebDAV storage, encrypted with a key only you have.

<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/statistics-en-dark.webp">
    <img src="docs/images/statistics-en-light.webp" alt="Wispad's statistics: words dictated in thirty days, speaking speed and apps" width="400">
  </picture>
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="docs/images/engines-en-dark.webp">
    <img src="docs/images/engines-en-light.webp" alt="The Engines settings: the voice on this Mac, or online with your own key" width="400">
  </picture>
</p>

## On your Mac, or with your own key

| | On this Mac | Online |
| :--- | :--- | :--- |
| **Voice** | Fast (335 MB) or precise (1.4 GB). The default. | xAI or OpenAI |
| **AI proofreading**, optional | Ollama or LM Studio | DeepSeek, OpenAI, xAI or Anthropic |
| **Price** | Free | You pay the provider directly. Wispad takes nothing. |

Proofreading adds what rules can't do: breaking a long dictation into paragraphs, turning a run of items into a list, or
rewriting selected text when you say "make it shorter". Only the text is sent to it, never your voice.

## How well it hears

Wrong words out of 100, in French, on 120 public recordings of people reading aloud:

| | Quiet | Noisy room | Real racket |
| :--- | ---: | ---: | ---: |
| Wispad, precise | 2.6 | 2.8 | 3.5 |
| Wispad, fast | 4.4 | 5.0 | 8.5 |

Real dictation is messier than reading, so expect a few more. English, the other languages, the method and its limits are
in [docs/BANC-VOIX.md](docs/BANC-VOIX.md) (in French); `scripts/voice-bench.py` runs it on your Mac.

## Privacy

There is no Wispad server for your voice or your text. By default neither leaves your Mac. Your dictations are stored in a
file only your account can read, and logs never contain what you say.

Wispad connects to the internet to download the speech model once, and to look for updates. It also tells yatofix.com
which version you run, once a day, so active Macs can be counted: one switch in Settings › Privacy turns that off.
[What leaves your Mac, line by line](https://yatofix.com/wispad/en/privacy).

## Build it yourself

You need Xcode 26 or later. No Apple developer account.

```sh
brew install xcodegen
git clone https://github.com/samirmedani/wispad.git && cd wispad
scripts/install.sh
```

[CONTRIBUTING.md](CONTRIBUTING.md) covers the tests and how changes are reviewed. The
[architecture](docs/ARCHITECTURE.md) and [behavior](docs/COMPORTEMENT.md) guides are in French; issues and pull requests are
welcome in English or French. Found a security problem? [Report it privately](SECURITY.md).

Wispad is only on the Mac for now. What could come next is [open to votes](https://yatofix.com/wispad/en#roadmap).

## License

[MIT](LICENSE). Speech recognition is [Cohere Transcribe](https://huggingface.co/CohereLabs) (Apache 2.0), run by
transcribe.cpp (MIT). Every bundled work and its license: [THIRD-PARTY-NOTICES.md](THIRD-PARTY-NOTICES.md).
