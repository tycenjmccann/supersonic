# Contributing

## Build and test

```bash
swift build                          # everything
swift test                           # the offline tests; no AWS, no microphone, no sound
.build/debug/SuperSonic --selftest   # the app's own checks
scripts/bundle.sh                    # build/SuperSonic.app
```

The app is an executable target, so its checks live in the binary (`Sources/SuperSonic/SelfTest`) and run with `--selftest`.

Some tests drive the real Mac: they open apps, move the pointer and type. They are skipped unless you ask for them, they work only in windows they open themselves, and they leave the Mac as they found it. Keep it that way.

```bash
SUPERSONIC_LIVE_MAC=1 swift test --filter MacControlTests.LiveChecks
```

`supersonic-cli` and `sonic-probe` run against the real model. They need an AWS sign-in and make no sound.

## Rules

- **Every test must fail when its behaviour is broken.** Before you trust a new test, break the code it covers on purpose, see the test fail, and put the code back. A test that passes whatever the code does is removed.
- **Tests do not wait on real time where a clock can stand in.** `SuperSonicCore` and the voice session take a clock; their tests own it.
- **No third-party packages, and no AWS SDK.** Foundation, CryptoKit and Apple's frameworks only.
- **Nothing personal in the repository.** No names, home-folder paths, AWS account ids or profile names, signing identities, host names, or text copied from a real screen. Fixtures are made up. AWS examples use the documentation's own values (`111122223333`, `AKIAIOSFODNN7EXAMPLE`).
- **Plain words.** Tool results are read aloud by the voice model and errors are shown to the user, so both are short plain sentences that say what happened and what to do. Comments are written the same way.
- **The prompt changes only with a run against the live model.** `supersonic-cli --print-spec` prints the prompt and tools; `--system <file>` tries a wording.
- **Say where code came from.** Code adapted from another project is named at the top of the file and listed in `THIRD-PARTY-NOTICES.md` with that project's licence.
