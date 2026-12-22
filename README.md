# Opal Mail

Opal Mail is a free, open source Gmail client written in native SwiftUI for iPhone Duo, iPhone and iPad. It is an early work in progress and requires iOS 27.1 or later.

Your email moves only between your device and Google. There are no ads, analytics, paid features, AI tools or Opal Mail servers.

## Try it

Building requires Xcode 27.1 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. Run `xcodegen generate` in the repository root and open `OpalMail.xcodeproj`.
2. Build and run the `OpalMail` scheme on a simulator or device.
3. Choose **Try sample mail** on the welcome screen. No Google account is needed.

To connect your own Gmail account, follow [Set up Google sign-in](docs/set-up-google.md).

## Documentation

Start with the [documentation map](docs/README.md), or go straight to a guide:

- [Using Opal Mail](docs/using-opal-mail.md): folders, reading, selecting, swiping, search, writing and device layouts.
- [Set up Google sign-in](docs/set-up-google.md): creating your own Google Cloud project, configuring `Config/Local.xcconfig` and fixing common sign-in errors.
- [Privacy and security](docs/privacy-and-security.md): Google permissions, what stays on your device and how HTML emails are handled.
- [Limitations](docs/limitations.md): features not built yet and known limits.
- [Architecture](docs/architecture.md): how the app, `MailStore`, HTML rendering, sign-in and layouts work.
- [Contributing](docs/contributing.md): building, running tests, adding features and keeping the docs up to date.
