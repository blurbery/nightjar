# Privacy and security

Nightjar reads and sends email directly between your device and Google. There is no analytics service or third-party SDK. The only server is an optional relay for notifications, which each person who builds the app runs themselves and which never sees an email.

## Google permissions (OAuth scopes)

An ordinary sign-in requests two Google scopes:

1. **`https://www.googleapis.com/auth/gmail.modify`** (required): lets the app read, send, search and organise your email (archive, move to Bin, restore, report spam, mark read or unread, star, label, move between categories, and make or rename labels). Nightjar does not request `https://mail.google.com/` (full access), so it cannot permanently delete messages or empty Bin and Spam. If you do not tick this permission during sign-in, Nightjar refuses the sign-in.
2. **`https://www.googleapis.com/auth/userinfo.profile`** (optional): used only to look up your Google profile photo URL. If you do not grant it, the app works normally and shows your initial or a person icon instead.

A third is requested only if you use sender rules:

3. **`https://www.googleapis.com/auth/gmail.settings.basic`** (optional): lets the app list, create and delete Gmail filters, which is how **Always move to…** works when Nightjar is closed. Google's wording covers more, because it has no narrower permission for filters: "See, edit, create, or change your email settings and filters in Gmail". Nightjar uses it only for filters.
   - It is requested the first time you tap **Always move to…** or open **Settings > Sender rules**, after Nightjar explains why. Google can't add a permission to an existing sign-in from an app, so you sign in again to the same account.
   - If you say no, nothing else changes and you stay signed in.
   - If you say yes, Nightjar also requests it when Google asks you to sign in to that account again. Each account is remembered separately, and signing out forgets it. If you use **Add account** to sign in to it again, the permission isn't requested, so Nightjar asks the next time you use sender rules.
   - Nightjar changes or deletes a filter only if all it does is send one exact address to one category or label. Your other filters are never touched.

## Where data goes

- **Google endpoints only**:
  - `accounts.google.com` and `oauth2.googleapis.com` for OAuth 2.0 PKCE sign-in, token refresh and sign-out token revocation.
  - `gmail.googleapis.com` for all mailbox, message, label, filter and send operations.
  - `openidconnect.googleapis.com` to fetch your profile photo URL, and `*.googleusercontent.com` over HTTPS (without your OAuth bearer token) to download the photo image. Redirects to other hosts are refused, and neither request is made if you didn't allow the permission.
- **Sender profiles**: opening one asks Gmail for recent emails from that address, and nothing else. There is no contact lookup and no outside photo service. The list lives in memory until you close it.
- **Address suggestions**: the first time you write an email, Nightjar asks Gmail who your last 100 sent emails went to, and when. It asks for nothing else from them. The addresses are held in memory until the app closes, you switch account or you sign out, never saved on the device, and your contacts are never read.
- **No intermediary servers**: credentials, tokens and message contents never pass through any server operated by Nightjar. The [relay for notifications](#notifications) gets none of them.
- **External content you choose to open**: if you tap **Load images** in an HTML email, trust its sender by having tapped it before, or choose **Primary and Important** or **Always** in Settings, WebKit fetches HTTPS images from the hosts referenced in that message. If you tap a link in an email, iOS opens it outside the app.

## Notifications

They are off until you turn on **Settings > Notifications > New email**, separately for each account.

1. Your device asks Gmail to report changes to a Google Pub/Sub topic in your own Google project. Google passes each report to the relay. A report holds the account's address and a number saying how far the account has got, and nothing about any email.
2. The relay turns the address into a code (SHA-256), finds the devices waiting under that code, and asks Apple to wake them. It doesn't store or log the address.
3. iOS runs a small part of Nightjar for a few seconds. It asks Gmail, with the sign-in already on your device, what is new in Primary, and writes the notification itself.

- **The relay keeps**, for each account's code: the token Apple gives for reaching your device, a hash of a random secret that only your device has, when it last woke your devices, and for a short time the number from the last report. It never has your Google sign-in, and removes everything when the last device turns notifications off. Someone who already knows an address could work out its code.
- **Apple sees** the code, the number, the title "Mail" and the text "You may have new email". The relay sends Apple neither the sender nor the subject.
- **On your device**, the account's address and a copy of its sign-in are kept in a second Keychain group, shared only by the app and the part that writes notifications, with the same protection as the sign-in itself. iOS keeps the notifications on screen, with the sender and subject, until they are opened or cleared. Whether they show on the Lock Screen is up to your iOS settings.
- **Turning them off** or signing out removes all of that from the device at once, and tells the relay. Without a connection, the relay is told the next time you open the app.
- **Who can use the relay**: it accepts reports only with Google's signature and from your own subscription, and devices only from a build that has its key.

## What is stored on your device

- **Sign-ins, in the Keychain**: each account's Google refresh token and Gmail address are stored in an item of its own in the iOS Keychain, with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`. The address of the account you used last is kept there in the same way. That protection keeps them encrypted on this device and prevents them from being synced to iCloud or restored to another device.
- **Settings, in the app's preferences**: your choices in Settings are saved with `UserDefaults`, in the app's own storage. One more, saved by the app, says whether you allowed sender rules, and another lists the senders whose images you trust, each as a code worked out from the address (SHA-256). The signature, the trusted senders and the choice about rules are kept for each account, under a code worked out from its address (SHA-256). The address itself isn't there, though someone who already knows it could check that it matches. The one personal thing is your **Signature**, if you write one. It is saved as plain text, not in the Keychain, and like other app preferences it can be part of your device's backups. It is removed when you sign out of that account. Adding an account also removes any that belong to accounts that aren't signed in, such as after restoring a backup. Your other choices stay. Sample mail has settings of its own that are never saved, so it can't show your signature.
- **Files you open or save**: see [Attachments you receive](#attachments-you-receive). Apart from an email you are writing, this is the only part of an email that is ever written to disk.
- **An email you are writing**: iOS can close any app that isn't on screen. So when you leave Nightjar in the middle of writing, that one email, with its files, is saved in the app's own storage. There is at most one for each account, and it only ever comes back in that account. It has iOS's complete file protection, so it can't be read while the device is locked, and it isn't in backups. It is deleted when you send, save or discard it, and when you sign out of its account.
- **What you marked as read, until Gmail has it**: this is saved in the app's own storage, so closing Nightjar doesn't lose it. It holds Gmail's IDs for the emails and labels, which view it was, and when, with no address, subject or words from an email, and the file's name is a code. It can't be read until the device has been unlocked once after starting, and it is marked to be left out of backups. It goes once Gmail has everything, and when you sign out, and is ignored after a day.
- **In memory only**: thread lists, message bodies, search results, unread counts, your profile photo and other pending edits live in memory and are cleared when the app closes or you sign out. Switching account clears them too, except the profile photos, which stay in memory for the menu. The app's network connections keep no copies on disk, and each account has its own.
- **Web view isolation**: HTML emails use `WKWebsiteDataStore.nonPersistent()`, which writes nothing to disk and is separate for each email, so nothing one email's images leave behind can be read by another.
- **Signing out**: confirming **Sign out** affects only the account that is open. It clears the active store, cancels running requests, removes your signature, trusted senders and any temporary files, forgets that sender rules were allowed, and deletes that account's Keychain entry (so sign-out works even when offline), then sends a revocation request to `oauth2.googleapis.com/revoke`.

## Attachments you receive

Nothing is downloaded until you ask to open, save or share a file. Quick Look and Apple's pickers need a real file, so Nightjar writes one:

- It goes in one temporary folder of the app's own, with iOS's complete file protection, so it can't be read while the device is locked. Temporary folders are not backed up.
- It is deleted when you close Quick Look, the picker or the share sheet, or as soon as Photos has it. Stopping a download, or a download that fails, leaves nothing behind.
- The folder is also emptied each time the app starts, each time another file is opened, and when you switch account or sign out, in case something such as a crash left a file there.
- File names from an email are cleaned first: folder separators, leading dots, control characters and marks that reverse text are removed, long names are cut and two files never share a name.
- File names and contents are never logged.

Files that can load remote content or run scripts are never previewed. Nightjar checks both the type the sender declared and the ending of the name, and shows only pictures, PDFs, plain and rich text, sound and video, and only when both agree on the kind. Office files are never previewed, because they can refer to pictures on the internet and Apple doesn't say whether Quick Look fetches those. What is inside a file isn't checked before Quick Look gets it. You can still save them or share them, and what happens then is up to the app you choose.

PDFs and other allowed kinds are drawn by Apple's Quick Look, outside Nightjar's control. A link in one opens outside the app, and only if it is an `https`, `http`, `mailto` or `tel` link.

**Save to Photos** uses iOS's add-only permission, so Nightjar can't see your library. Copies you save to Photos, Files or another app are yours, and stay after signing out.

## Photos, camera and files you send

- **Photo library**: Apple's picker runs outside the app, so Nightjar sees only the photos you choose and never asks for access to the rest.
- **Camera and microphone**: asked for only when you take a photo or video, or scan. A video's temporary file is deleted once it is added.
- **Location**: photos from the library or camera, moving GIFs included, are made again without their location and other hidden details. Files added with **Attach file**, and videos, are sent as they are, so they can still include a location.

## How HTML emails, links and replies are protected

- **Remote images blocked by default**: HTML emails load with a `Content-Security-Policy` of `default-src 'none'; style-src 'unsafe-inline'; img-src data:; form-action 'none'; base-uri 'none'` and `x-dns-prefetch-control: off`. Tracking pixels and remote assets do not load unless you tap **Load images**, which enables `https:` image loading for that message and for that sender's other emails from then on. Trust goes by the address an email says it is from, which someone could fake. Gmail puts most fakes in **Spam**, where trust doesn't count. **Primary and Important** and **Always** in Settings load them without a tap. Nothing loads by itself in an email in **Spam** or **Bin**, even when it is part of a conversation opened from somewhere else. Fetching emails ahead never loads images.
- **Scripts and active tags disabled**: `WKWebpagePreferences.allowsContentJavaScript` is set to `false`, link previews are disabled, and `<link>`, `<meta>`, `<base>`, `<iframe>`, `<object>` and `<embed>` tags are stripped before rendering.
- **Nightjar's own scripts**: the app measures each email, and redraws its colours if **Dark emails** is on. The second runs in a separate WebKit world, reads and changes only colours, and sends nothing anywhere. An email's own scripts still never run.
- **Restricted link schemes**: only `https`, `http`, `mailto` and `tel` links are allowed to open (and only outside the app). Other schemes such as `javascript:` are ignored, and form submissions are blocked.
- **Forwarding**: the original's HTML is sent on as it was, so it can still have remote images that tell its sender when your recipient loads them. Nightjar never displays that copy or loads anything from it: the write page shows only its words. Its files are held in memory, not written to disk. **Bcc** is never passed on.
- **Safe reply and header handling**: `MailContact.parse(_:)` ignores addresses hidden inside display names or comments and flags malformed headers instead of guessing who to reply to. `Draft.encoded` strips line breaks from headers to prevent header injection, including the names, types and content IDs of forwarded files.

## Apple's privacy manifest

[PrivacyInfo.xcprivacy](../Nightjar/PrivacyInfo.xcprivacy) tells Apple that Nightjar doesn't track you, that its developer collects no data, and that it uses `UserDefaults` only for its own settings. Update it if any of that changes.

## What Nightjar never does

- No ads, paid tier, upgrade prompts, analytics, crash reporting or AI features.
- No permanent message deletion.
- No shared OAuth client ID or secret committed to the repository.
