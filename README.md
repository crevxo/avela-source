# Avela

A voice assistant that uses your Mac with you. Say what you want, and it looks at the screen, moves its own pointer, clicks and types.

[Download it](https://github.com/crevxo/avela/releases/latest/download/Avela.dmg), or build it yourself.

Built with SwiftUI and Metal. Early version, so keep an eye on what it does.

## What it does

- Listens when you press ⌃Space, and works out the words on your Mac.
- Uses your ChatGPT plan through the Codex app server. Live, which hears you directly, is optional and needs your own OpenAI API key.
- Writes answers, notes, sketches and arrows on the screen.
- Asks before it sends, pays or deletes, when it recognizes the step. Press Tab for yes. After 10 seconds without an answer, it cancels.
- Stops when you press Escape.
- Does simple things at once, without the AI: “scroll down”, “new tab”, “split screen”, “click”, “again”.
- Stops listening after a quiet minute, so it doesn’t use up your plan. You can change that.
- Updates itself from the releases while you aren’t using it. An update has to be signed with the same certificate, and you can turn this off.
- Opens its settings when you ask, from its Dock icon, or with ⌘, when it is in front.

## Privacy

Avela sends pictures of your screen to OpenAI while it works on a request. Password fields are blacked out first, and so are windows it can’t check in time. Some apps don’t say where their password fields are, so close anything private. It doesn't type passwords. You fill those in yourself.

## Build

Needs macOS 26, Xcode, and the ChatGPT app or Codex CLI, signed in.

```bash
./build.sh
```

This installs Avela in Applications. macOS then asks for Accessibility, Screen Recording and the microphone. Each new build has to be allowed again, unless your keychain has a code signing certificate called Avela Signing, which the script then uses.

## Release

```bash
./release.sh
```

This puts Avela.dmg and Avela.zip into `dist`, built from what is committed. Avela updates itself from the zip.

## Test

```bash
swift test
```
