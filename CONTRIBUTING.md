# Contributing to Wispad

*En français : [CONTRIBUTING.fr.md](CONTRIBUTING.fr.md)*

Thank you for helping. Every change goes through a pull request, reviewed and merged by the maintainer. Open an issue
before you write a new feature, a change of behavior, a speech engine or a dependency: an unannounced pull request can
be declined even if it works.

## Set up your Mac

You need macOS 15.6 or later, Xcode 26 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen). You do not need
an Apple developer account.

```sh
brew install xcodegen
git clone https://github.com/samirmedani/wispad.git
cd wispad
scripts/install-hooks.sh
```

The last line turns on Git hooks that refuse secrets, private files and direct pushes to `main`.

## Build and open your copy

```sh
scripts/build.sh
open "build/DerivedData/Build/Products/Debug/Wispad Dev.app"
```

Wispad Dev lives next to the Wispad you use every day, with its own permissions, settings, keys and history (in
`~/Library/Application Support/Wispad Dev`). Both listen to the same shortcut: quit the other one first, or choose
another shortcut in one of them.

To work in Xcode, run `xcodegen generate`, then open `Wispad.xcodeproj`. Git ignores that project: change `project.yml`
instead.

**Permissions after a rebuild.** Without an Apple account, each build looks like a new app to macOS. If the shortcut
stops working, remove Wispad Dev from System Settings › Privacy & Security › Accessibility, then add it again. A free
Apple account avoids this: sign in under Xcode › Settings › Accounts, then create `Signing.local.xcconfig` at the root
of the repository (Git ignores it).

```
DEVELOPMENT_TEAM = YOUR_TEAM_ID
CODE_SIGN_IDENTITY = Apple Development
ENABLE_HARDENED_RUNTIME = YES
```

## Test

```sh
scripts/test.sh
scripts/test.sh --filter SnapshotTests
scripts/check.sh
```

- `scripts/test.sh` runs every test, without a microphone, a network, a key or a window. `--filter` runs some of them.
- If your Mac is not in French, run `swift scripts/language-data.swift` once: macOS then downloads the French words that
  the text tests need.
- `scripts/check.sh` is what GitHub runs on a pull request: tests, translations, Release build.
- To see the screens without opening the app: `WISPAD_APERCU=/tmp/wispad scripts/test.sh --filter SnapshotTests` writes
  an image of each one.
- To dictate without a key: on Apple silicon, a new copy uses the voice recognition of your Mac. It downloads its model
  once: 335 MB, then 1.4 GB more on a Mac with 16 GB of memory or more.
- Tests that call online services need keys created for them (`scripts/test-keys.sh`), never the keys of the app. They
  cost a few cents and nobody asks you to run them.
- To try the whole release without an Apple account and without publishing anything:
  `WISPAD_RELEASE_REHEARSAL=1 WISPAD_SIGNING_IDENTITY=- scripts/release.sh`.

## Send a pull request

1. Fork the repository, then create one branch per topic: `fix/paste-in-chrome`, `feat/numbered-lists`.
2. Add a test for what you add or fix. It fails before your change and passes after.
3. If the behavior changes, update [docs/COMPORTEMENT.md](docs/COMPORTEMENT.md) in the same pull request. That document
   and the code comments are in French; you can write yours in English.
4. Run `scripts/check.sh`.
5. Keep the pull request small, on one topic. It becomes a single commit on `main`, with its title as the message.

Commit rules, checked by GitHub:

- First line of 72 characters at most: "Fix pasting in Chrome". Then an empty line and the reason, if it is not obvious.
- Signed off with `git commit -s`: you certify that you have the right to submit this code under the license of the
  project ([Developer Certificate of Origin](https://developercertificate.org)). If you forgot, run
  `git rebase --signoff main`, then `git push --force-with-lease` on your branch.
- No merge commit: rebase your branch on `main`.

## Add an engine or a language

[docs/ARCHITECTURE.md](docs/ARCHITECTURE.md) gives the details (in French, section "Ajouter…").

- **Online speech engine**: one case in `ProviderID` (`Sources/WispadCore/Speech/Catalog.swift`). The compiler then shows what
  is missing: live stream, recording, prices.
- **Correction service**: one entry in `CleanupProvider.all` (`Sources/WispadCore/Proofreading/CleanupProvider.swift`).
- **On-device model**: one entry in `Sources/LocalVoice/VoiceModel.swift`, for a file that transcribe.cpp can read and
  whose license allows redistribution. Credit it in `THIRD-PARTY-NOTICES.md`.
- **Dictation language**: one case in `DictationLanguage` (`Sources/WispadCore/Speech/Language.swift`), then its correction
  instructions, dates and numbers. Test it with invented sentences.
- **Interface text**: written in French in the code, then translated into English with `scripts/localize.sh export` and
  `scripts/localize.sh import`. For another interface language, open an issue first.

## What we decline

- Logging or sending dictated text, the text around the cursor, audio or keys. Wispad has no telemetry.
- Taking the focus, showing a window or opening the microphone when nobody asked. A short press of the shortcut does
  nothing.
- API keys handled outside `APIKeys`, or stored in the macOS Keychain.
- A dependency added without an issue, or code taken from another dictation app.

## What must never enter the repository

- Keys, tokens, certificates, Apple team identifiers.
- Names, e-mail addresses, paths of your Mac, voice recordings, dictation history, logs.
- A sentence that someone really dictated, even to show a bug. Invent one with the same mistake.

A secret pushed by mistake must be revoked where it was created, even after you delete it.

## Conduct, security and license

By taking part, you agree to follow the [Code of Conduct](CODE_OF_CONDUCT.md). Report a vulnerability privately, as
described in [SECURITY.md](SECURITY.md). Your contribution is published under the [MIT License](LICENSE).
