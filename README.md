<p align="center">
  <picture>
    <source media="(prefers-color-scheme: dark)" srcset="Nightjar/Assets.xcassets/Logo.imageset/mark-dark.svg">
    <img src="design/nightjar-mark.svg" width="180" height="180" alt="Nightjar logo, a bird folded from a letter">
  </picture>
</p>

<h1 align="center">Nightjar</h1>
<p align="center"><strong>Your Gmail, and nothing else.</strong></p>
<p align="center">A free, open source Gmail app for iPhone Duo, iPhone and iPad.</p>
<p align="center">
  <a href="https://github.com/blurbery/nightjar/actions/workflows/checks.yml"><img src="https://github.com/blurbery/nightjar/actions/workflows/checks.yml/badge.svg?event=pull_request" alt="Result of the latest checks"></a>
  <img src="https://img.shields.io/badge/iOS%20%C2%B7%20iPadOS-27.1%2B-2F6690?style=flat&amp;logo=apple&amp;logoColor=white" alt="Requires iOS or iPadOS 27.1 or later">
  <img src="https://img.shields.io/badge/Swift-SwiftUI-F05138?style=flat&amp;logo=swift&amp;logoColor=white" alt="Built with Swift and SwiftUI">
  <a href="#licence"><img src="https://img.shields.io/badge/licence-GPLv3-287FF5?style=flat" alt="Licence: GPLv3 with Apple distribution permission"></a>
  <a href="https://github.com/sponsors/blurbery"><img src="https://img.shields.io/badge/sponsor-%E2%9D%A4-EA4AAA?style=flat&amp;logo=githubsponsors&amp;logoColor=white" alt="Sponsor blurbery on GitHub"></a>
</p>
<p align="center">
  <a href="#try-it">Try it</a> ·
  <a href="docs/using-nightjar.md">User guide</a> ·
  <a href="docs/README.md">Documentation</a> ·
  <a href="docs/privacy-and-security.md">Privacy</a> ·
  <a href="#get-involved">Get involved</a> ·
  <a href="https://github.com/sponsors/blurbery">Sponsor</a>
</p>

---

Nightjar is a Gmail app written in native SwiftUI. It works with the inbox you already have, including your categories, labels and stars, and it is designed around the iPhone Duo as well as iPhone and iPad.

Your email moves only between your device and Google. The app has no ads, analytics, paid features or AI features.

> [!NOTE]
> Nightjar is an early work in progress and isn't on the App Store. To use it, you build it yourself with Xcode, and connect it to Gmail with your own free Google Cloud project. You can try it with sample mail first. See [Limitations](docs/limitations.md) for what isn't built yet.

## What it does

- **Your Gmail, organised**: Primary, Social, Promotions and Updates each have their own list, beside your folders and labels.
- **Quick sorting**: swipe, or select several emails at once, to archive, delete or mark them. Most actions can be undone, and changes made offline are sent when you reconnect, as long as the app stays open.
- **Sender rules**: always move someone's emails to a category or label, including the ones you already have. Gmail keeps the rule, so it works when the app is closed.
- **Writing**: formatting, photos, scanned documents, files, signatures and drafts.
- **Several accounts**: switch between them from the menu.
- **Notifications**: optional, for new email in Primary. They need [a small relay you run yourself](docs/set-up-notifications.md).

## Made for each screen

| Device | Layout |
| --- | --- |
| **iPhone Duo, closed** | One list, with **Profile and menu** at the top of the right dock and mail actions at the bottom |
| **iPhone Duo, open** | List and email side by side, with **Show menu** beside the title and **Expand email** in the right dock |
| **iPhone** | One list, with search and writing at the bottom |
| **iPad** | List and email side by side, with an optional menu and actions on the right |

Folding or unfolding an iPhone Duo keeps your open email and your place in the list.

## Private by design

- **Straight to Google**: your email and sign-in never pass through a Nightjar server. The optional notification relay learns only that something changed in an account.
- **Limited access**: Nightjar asks for the least Gmail access that works, and can't empty your Bin or Spam.
- **Images wait for you**: remote images are blocked until you choose to load them, so senders can't use them to see that you opened an email. Scripts in emails never run.

[Privacy and security](docs/privacy-and-security.md) has the full details.

## Try it

You need Xcode 27.1 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. Run `xcodegen generate` in the repository root and open `Nightjar.xcodeproj`.
2. Build and run the `Nightjar` scheme on a simulator or device.
3. Choose **Try sample mail** on the welcome screen. No Google account is needed.

To connect your own Gmail account, follow [Set up Google sign-in](docs/set-up-google.md).

## Documentation

- [Using Nightjar](docs/using-nightjar.md): every feature and setting.
- [Set up Google sign-in](docs/set-up-google.md): your own Google Cloud project, and fixing sign-in errors.
- [Set up notifications](docs/set-up-notifications.md): running your own relay.
- [Privacy and security](docs/privacy-and-security.md): permissions, what is stored and how emails are displayed safely.
- [Limitations](docs/limitations.md): what isn't built yet and known limits.
- [Architecture](docs/architecture.md): how the app fits together.
- [Contributing](docs/contributing.md): building, testing and adding features.

The [documentation map](docs/README.md) shows which guide covers which files.

## Get involved

- **Found a bug or have an idea?** [Open an issue](https://github.com/blurbery/nightjar/issues/new). Issues are public, so leave out email addresses, screenshots of your real inbox and anything else private.
- **Want to send a fix?** The [contributing guide](docs/contributing.md) covers building, testing and what a pull request needs.

> [!IMPORTANT]
> **Yes, Nightjar is built with AI.**
> AI coding tools, mainly Claude Code, write most of the code.
> I decide what goes into the app, design every screen and test it on an iPhone Duo.
> I read over some of the code but not every line, so the checks matter.
> Every change to the app has to pass the full test suite before it's merged, and each pull request says which AI tools were used.

## Support Nightjar

Nightjar is free, with nothing held back for people who pay. If you'd like to help, you can [sponsor me on GitHub](https://github.com/sponsors/blurbery).

## Licence

Copyright 2026 blurbery and contributors.

Nightjar is licensed under [GPL-3.0-only](LICENSE) with an [Apple distribution permission](LICENSE-APPLE-EXCEPTION). You can use, change and share it. If you distribute your own version, you must share its source under the same licence. The extra permission lets versions be distributed through the App Store and TestFlight.

The licence doesn't give you rights to Nightjar's name or logo as trade marks.
