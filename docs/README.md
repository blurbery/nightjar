# Documentation

This folder holds the user and developer guides for Opal Mail. Every document reflects the current codebase; where a design mockup or older note differs, the Swift code is the source of truth.

## For people using Opal Mail

| Document | Covers | Source files |
| --- | --- | --- |
| [Using Opal Mail](using-opal-mail.md) | Lists, folders, reading, replying, selecting, swiping, Undo, marking as read, labels, stars, search, writing, images, syncing, profile photo and device layouts | [Mailbox.swift](../OpalMail/Model/Mailbox.swift), [MailStore.swift](../OpalMail/Model/MailStore.swift), [Draft.swift](../OpalMail/Model/Draft.swift), [MailboxView.swift](../OpalMail/Views/MailboxView.swift), [MenuView.swift](../OpalMail/Views/MenuView.swift), [ThreadListView.swift](../OpalMail/Views/ThreadListView.swift), [ThreadView.swift](../OpalMail/Views/ThreadView.swift), [ActionItems.swift](../OpalMail/Views/ActionItems.swift), [ComposeView.swift](../OpalMail/Views/ComposeView.swift), [Style.swift](../OpalMail/Views/Style.swift), [WelcomeView.swift](../OpalMail/Views/WelcomeView.swift) |
| [Set up Google sign-in](set-up-google.md) | Creating a personal Google Cloud project, local build settings and resolving sign-in errors | [GoogleAuth.swift](../OpalMail/Gmail/GoogleAuth.swift), [OpalMailApp.swift](../OpalMail/App/OpalMailApp.swift), [MailService.swift](../OpalMail/Model/MailService.swift), [Config/Base.xcconfig](../Config/Base.xcconfig), [Config/Local.example.xcconfig](../Config/Local.example.xcconfig), [project.yml](../project.yml) |
| [Privacy and security](privacy-and-security.md) | Google OAuth scopes, network traffic, Keychain storage, remote image blocking and HTML isolation | [GoogleAuth.swift](../OpalMail/Gmail/GoogleAuth.swift), [GmailService.swift](../OpalMail/Gmail/GmailService.swift), [HTMLBody.swift](../OpalMail/Model/HTMLBody.swift), [HTMLMessage.swift](../OpalMail/Views/HTMLMessage.swift), [SimpleHTML.swift](../OpalMail/Model/SimpleHTML.swift), [Draft.swift](../OpalMail/Model/Draft.swift), [MailContact.swift](../OpalMail/Model/MailContact.swift) |
| [Limitations](limitations.md) | Features not built yet and known limits in the current app | [OpalMail/](../OpalMail), [project.yml](../project.yml) |

## For developers

| Document | Covers | Source files |
| --- | --- | --- |
| [Architecture](architecture.md) | App structure, `MailStore` optimistic state and retry queue, reading and prefetching, HTML safety, sign-in and Keychain, adaptive layouts | [OpalMailApp.swift](../OpalMail/App/OpalMailApp.swift), [MailStore.swift](../OpalMail/Model/MailStore.swift), [Mail.swift](../OpalMail/Model/Mail.swift), [Mailbox.swift](../OpalMail/Model/Mailbox.swift), [MailService.swift](../OpalMail/Model/MailService.swift), [GmailService.swift](../OpalMail/Gmail/GmailService.swift), [GmailModels.swift](../OpalMail/Gmail/GmailModels.swift), [GoogleAuth.swift](../OpalMail/Gmail/GoogleAuth.swift), [HTMLBody.swift](../OpalMail/Model/HTMLBody.swift), [SimpleHTML.swift](../OpalMail/Model/SimpleHTML.swift), [HTMLMessage.swift](../OpalMail/Views/HTMLMessage.swift), [MailboxView.swift](../OpalMail/Views/MailboxView.swift), [ThreadListView.swift](../OpalMail/Views/ThreadListView.swift), [ThreadView.swift](../OpalMail/Views/ThreadView.swift) |
| [Contributing](contributing.md) | Building with XcodeGen, sample mail, running tests and performance checks, adding features and the docs update rule | [project.yml](../project.yml), [AGENTS.md](../AGENTS.md), [SampleMailService.swift](../OpalMail/Model/SampleMailService.swift), [OpalMailTests/](../OpalMailTests), [design/mockup.html](../design/mockup.html) |
