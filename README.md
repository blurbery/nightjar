# Opal Mail

A free, open source Gmail client for iPhone Duo, iPhone and iPad. Early work in progress.

Your email goes only between your device and Google. There are no ads, analytics, paid features or servers.

## Try it

Needs Xcode 27.1 or later and [XcodeGen](https://github.com/yonaskolb/XcodeGen).

1. Run `xcodegen generate` and open `OpalMail.xcodeproj`.
2. Run it and choose **Try sample mail**. No Google account is needed.

## Use your own Gmail

Opal Mail has no shared Google project, so each builder makes a free one.

1. In [Google Cloud Console](https://console.cloud.google.com/), create a project and enable the **Gmail API**.
2. Set up the consent screen with the **External** audience, and add the scopes `https://www.googleapis.com/auth/gmail.modify` and `https://www.googleapis.com/auth/userinfo.profile`. The second is only for your profile photo.
3. Create an OAuth client of type **iOS** with your bundle ID (`io.github.blurbery.opalmail` unless you changed it).
4. Copy `Config/Local.example.xcconfig` to `Config/Local.xcconfig`, then add your client ID and signing team.
5. Run `xcodegen generate`, build, and sign in. Google shows an "unverified app" warning because the project is yours.

While the Google project's status is **Testing**, add yourself as a test user. Google also ends the sign-in after 7 days until you publish the project.

## Not built yet

Notifications, offline mail, saved drafts, sending or opening attachments, forwarding, undo send, snooze and mute.
