# Limitations

Opal Mail is an early work in progress. This page lists features that are not built yet and known limits in the current code.

## Not built yet

- **Notifications**: there are no push or background notifications. New mail is fetched only while the app is open.
- **Offline mail storage**: emails are kept in memory only and are not saved to disk for offline reading. Offline label changes wait in memory while the app stays open, not across app restarts.
- **Saved and editable drafts**: you can read existing Gmail drafts in **Drafts**, but you cannot edit, send, delete or move them in Opal Mail. Closing the composer after typing discards the message rather than saving a draft.
- **Attachments**: attachments are listed by filename and file size below a message, but cannot be opened, downloaded or attached to outgoing emails.
- **Inline (`cid:`) images**: embedded `cid:` images inside HTML emails are not fetched or displayed.
- **Forwarding**: only **Reply** and **Reply all** are supported.
- **Undo send**: sending an email cannot be undone once tapped.
- **Snooze and mute**: you can view Gmail's **Snoozed** folder, but you cannot snooze or mute a conversation from Opal Mail.
- **Rich text and Bcc**: outgoing emails are plain text only, with **To** and **Cc** fields (no **Bcc**). Quoted reply text cannot be edited before sending.
- **Removing or managing labels**: **More > Label as** can add an existing Gmail label, but cannot remove a label or create, rename or delete labels.
- **Multiple accounts**: only one Google account can be signed in at a time.
- **Multiple iPad windows**: `UIApplicationSupportsMultipleScenes` is disabled, so the app opens in a single window.
- **Settings screen**: there is no in-app settings screen yet.
- **Permanent deletion**: there is no "Delete forever" or "Empty Bin" action. By design, Opal Mail uses the `gmail.modify` scope instead of full account access, so Gmail removes items in **Bin** and **Spam** automatically after 30 days.

## Known limits

- **iOS version**: requires iOS 27.1 or later.
- **Unread badge cap**: unread counts request up to 99 messages per view, so larger totals appear as `99+`.
- **Search scope**: Gmail search excludes **Spam** and **Bin**.
- **Replying in a conversation**: **Reply** and **Reply all** answer the newest message that belongs to the list you opened, not an earlier one. In **Bin**, that is the newest message in the bin.
- **Recipient address format**: **To** and **Cc** require plain email addresses (without display names or angle brackets), and there is no contact autocomplete.
- **Actions on sent-only threads**: in **Sent**, actions that only apply to received mail (**More > Move to**, **Mark important** and **Report spam**) report "Nothing to change" on conversations containing only your own sent messages.
- **7-day sign-in expiry in Google Testing mode**: personal Google Cloud projects left in **Testing** require signing in again every 7 days. See [Set up Google sign-in](set-up-google.md).
- **Wide HTML emails**: emails with fixed-width tables wider than the screen are reflowed where possible and zoomed down (to a minimum of 25%) if they still overflow.
