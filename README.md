# Avela

The source of [Avela](https://github.com/crevxo/avela), an open source alternative to OpenAI’s Skydive. Tell your Mac what you want, and Avela looks at the screen, moves its own pointer, clicks and types. It works with a ChatGPT plan, Claude Code, the Claude API, Gemini, OpenAI, Grok, OpenRouter, or a model on your own Mac.

To use it, [download it](https://github.com/crevxo/avela/releases/latest/download/Avela.dmg). The other README covers installing, permissions and privacy.

## Build

Needs macOS 26 and Xcode.

```bash
./build.sh
```

Settings shows the release version and build number. The build number counts commits in the local Git history. Use a full clone for releases.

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
