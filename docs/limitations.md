# Limitations

Opal Mail is an early work in progress. This page lists features that are not built yet and known limits in the current code.

## Not built yet

- **Notifications**: there are no push or background notifications. New mail is fetched only while the app is open.
- **Offline mail storage**: emails are kept in memory only and are not saved to disk for offline reading. Offline label changes wait in memory while the app stays open, not across app restarts.
- **Automatic drafts**: an email is saved as a draft only when you choose to. Several drafts can't be changed at once.
- **Inline (`cid:`) images**: embedded `cid:` images inside HTML emails are not fetched or displayed.
- **Undo send**: sending an email cannot be undone once tapped.
- **Snooze and mute**: you can view Gmail's **Snoozed** folder, but you cannot snooze or mute a conversation from Opal Mail.
- **Bcc and links**: you can't add **Bcc** to a new email, though one already on a draft is kept. Formatting can't include links or pictures within the text. Quoted or forwarded text cannot be edited before sending.
- **Removing or managing labels**: **More > Label as** can add an existing Gmail label, but cannot remove a label or create, rename or delete labels.
- **Multiple accounts**: only one Google account can be signed in at a time.
- **Multiple iPad windows**: `UIApplicationSupportsMultipleScenes` is disabled, so the app opens in a single window.
- **Settings screen**: there is no in-app settings screen yet.
- **Permanent deletion**: there is no "Delete forever" or "Empty Bin" action. By design, Opal Mail uses the `gmail.modify` scope instead of full account access, so Gmail removes items in **Bin** and **Spam** automatically after 30 days.

## Known limits

- **Forwarding**: **Forward** passes on the same email that **Reply** answers, not an earlier one in the conversation. The write page shows the original's words, not its design. A forward can't be saved as a draft while its files are still downloading. Attached emails are passed on as `.eml` files.
- **Attachments**: a file is downloaded again each time you open or save it, because no copy is kept. One download runs at a time, and asking for another file stops the first. ZIP files, contacts, calendar files, web pages and attached emails can be saved but not opened.
- **iOS version**: requires iOS 27.1 or later.
- **Unread badge cap**: unread counts request up to 99 messages per view, so larger totals appear as `99+`.
- **Search scope**: Gmail search excludes **Spam** and **Bin**.
- **Replying in a conversation**: **Reply** and **Reply all** answer the newest message that belongs to the list you opened, not an earlier one. In **Bin**, that is the newest message in the bin.
- **No suggestions**: there is no contact autocomplete. A pasted name with an address keeps only the address.
- **Actions on sent-only threads**: in **Sent**, actions that only apply to received mail (**More > Move to**, **Mark important** and **Report spam**) report "Nothing to change" on conversations containing only your own sent messages.
- **7-day sign-in expiry in Google Testing mode**: personal Google Cloud projects left in **Testing** require signing in again every 7 days. See [Set up Google sign-in](set-up-google.md).
- **Wide HTML emails**: emails with fixed-width tables wider than the screen are reflowed where possible and zoomed down (to a minimum of 25%) if they still overflow.
