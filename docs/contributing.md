# Contributing

Opal Mail is built with Swift 6, SwiftUI and XcodeGen. Before changing code, read [AGENTS.md](../AGENTS.md) and review [Architecture](architecture.md).

## Requirements

- Xcode 27.1 or later (iOS 27.1 SDK)
- [XcodeGen](https://github.com/yonaskolb/XcodeGen)

## Building and running

`OpalMail.xcodeproj` is generated from [project.yml](../project.yml) and ignored by Git.

1. Run `xcodegen generate` in the repository root.
2. Open `OpalMail.xcodeproj` and build the `OpalMail` scheme.

Re-run `xcodegen generate` whenever you add, remove or move source files. Keep the app name defined in [project.yml](../project.yml).

### Trying changes with sample mail

You do not need a Google Cloud project to develop or test UI changes:

- Tap **Try sample mail** on the welcome screen, or
- Add `-sampleMail` to the `OpalMail` scheme's Launch Arguments in Xcode to launch directly into [SampleMailService](../OpalMail/Model/SampleMailService.swift).

Sample mail stays in memory: sending a message adds it to the sample **Sent** folder and nothing leaves the device.

To test against a real Gmail account, follow [Set up Google sign-in](set-up-google.md). Never commit `Config/Local.xcconfig`, client IDs, signing teams, tokens or real email addresses.

## Running tests

Unit tests use Swift Testing in [OpalMailTests/](../OpalMailTests) and run completely offline using `FakeServer` (a `URLProtocol` stub), `ControlledService` and `SampleMailService`:

- `GmailServiceTests`: OAuth sign-in and sign-out flows, retries, rate limits, token refresh, streaming pages, summary caching and photo validation.
- `MailStoreTests`: optimistic updates, undo, offline queueing, marking as read, moved mail insertion, prefetching, read-when-seen rules and multi-message threads.
- `ParsingTests`: contact header parsing, RFC 2822 draft encoding, MIME multipart decoding, character sets, `SimpleHTML`, `HTMLBody` CSP and `Mailbox` membership.
- `AttachmentTests`: safe file names, which files may be opened, downloading and decoding, temporary files being cleaned up, and Photos permission.
- `ForwardTests`: forwarded headers, designs, pictures and files in what is really sent, saving and reopening, and files that fail or don't fit.
- `SettingsTests`: defaults, saved and unreadable values, what each setting changes, and the signature.
- `PerformanceTests`: timing and main-thread latency measurements, disabled by default because results depend on the machine.

Run the default suite in Xcode (`Cmd+U`) or from the command line:

```sh
xcodebuild test -scheme OpalMail -destination 'platform=iOS Simulator,name=<simulator name>'
```

Before a pull request is merged, push its last commit and run the whole suite on a Mac:

```sh
scripts/test-app.sh
```

It builds the app, runs every test on the iPhone Duo simulator, and shows the result on the pull request as **Build and test**. It needs Xcode, XcodeGen and the [GitHub CLI](https://cli.github.com), and posting the result needs write access to the repository. With `--no-post` it only prints the result. GitHub does not run these tests, because its Macs cost about ten times as much as its Linux machines.

To run the performance benchmarks, set `TEST_RUNNER_OPAL_MEASURE=1`:

```sh
TEST_RUNNER_OPAL_MEASURE=1 xcodebuild test -scheme OpalMail -only-testing:OpalMailTests/PerformanceTests -destination 'platform=iOS Simulator,name=<simulator name>'
```

## Design and code rules

- Open [design/mockup.html](../design/mockup.html) in a browser as the layout reference for closed Duo, open Duo, iPhone and iPad, while using native SwiftUI bars and system behaviour.
- Keep Gmail networking behind `MailService` so tests and sample mail stay self-contained.
- Follow the least-privilege and no-tracking rules in [AGENTS.md](../AGENTS.md) and [Privacy and security](privacy-and-security.md).

## Adding a feature

1. **Model and service**: extend [Mail.swift](../OpalMail/Model/Mail.swift), [Mailbox.swift](../OpalMail/Model/Mailbox.swift) or [MailService.swift](../OpalMail/Model/MailService.swift) if new data or API calls are needed, and implement them in both [GmailService.swift](../OpalMail/Gmail/GmailService.swift) and [SampleMailService.swift](../OpalMail/Model/SampleMailService.swift).
2. **Store**: add the state change or queued operation in [MailStore.swift](../OpalMail/Model/MailStore.swift), keeping optimistic state, undo and offline retry consistent.
3. **Views**: wire the controls in `OpalMail/Views/`, checking compact, wide, dark mode, Dynamic Type and VoiceOver labels.
4. **Project file**: run `xcodegen generate` if you added or moved files.
5. **Tests**: add Swift Testing cases in `OpalMailTests/` covering the new behaviour and edge cases.
6. **Documentation**: update the docs in the same pull request (see below).

## No regressions

[AGENTS.md](../AGENTS.md) lists the checks every change needs before it is done. The pull request template asks for the evidence, including a test that fails on the old code for each bug fix.

## Documentation rule

Any change people can see must update the documentation in the same pull request. That includes:

- Adding, removing or renaming a button, menu item, folder or layout behaviour: update [Using Opal Mail](using-opal-mail.md) and, if a gap was closed or introduced, [Limitations](limitations.md).
- Changing Google OAuth scopes, sign-in errors or build configuration: update [Set up Google sign-in](set-up-google.md) and [Privacy and security](privacy-and-security.md).
- Adding or reorganising core types or source files: update [Architecture](architecture.md) and the source file map in [docs/README.md](README.md).

## Licensing of contributions

Opal Mail is licensed under [GPL-3.0-only](../LICENSE) with the [Apple distribution permission](../LICENSE-APPLE-EXCEPTION). Unless you say otherwise, anything you submit for inclusion is licensed on the same terms. Submit only work you have the right to license that way, and point out any code that came from somewhere else.
