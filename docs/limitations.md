# Limitations

Nightjar is an early work in progress. This page lists features that are not built yet and known limits in the current code.

## Not built yet

- **Offline mail storage**: emails are kept in memory only and are not saved to disk for offline reading. Marking as read is kept for a day if you close Nightjar first. Every other change made offline, such as archiving, deleting or **Undo**, waits only while the app stays open.
- **Automatic drafts**: an email is saved as a draft only when you choose to. Several drafts can't be changed at once.
- **Inline (`cid:`) images**: embedded `cid:` images inside HTML emails are not fetched or displayed.
- **Undo send**: sending an email cannot be undone once tapped.
- **Snooze and mute**: you can view Gmail's **Snoozed** folder, but you cannot snooze or mute a conversation from Nightjar.
- **Bcc and links**: you can't add **Bcc** to a new email, though one already on a draft is kept. Formatting can't include links or pictures within the text. Quoted or forwarded text cannot be edited before sending.
- **Deleting labels**: you can make and rename labels, but not delete them or change their colours. Deleting one can't be undone, so do that in Gmail.
- **Other rules**: a rule can only be for one sender, and only send their email to one place. For anything else, such as rules by subject, use Gmail's filters.
- **All accounts together**: one account is open at a time. There is no combined inbox, and new mail in your other accounts isn't counted until you open them, though each can have notifications.
- **Notification buttons**: a notification has no **Archive** or **Reply** of its own.
- **Multiple iPad windows**: `UIApplicationSupportsMultipleScenes` is disabled, so the app opens in a single window.
- **Permanent deletion**: there is no "Delete forever" or "Empty Bin" action. By design, Nightjar uses the `gmail.modify` scope instead of full account access, so Gmail removes items in **Bin** and **Spam** automatically after 30 days.

## Known limits

- **Notifications**: they need a relay, which each person who builds the app sets up. See [Set up notifications](set-up-notifications.md). Gmail says only that something changed, not what. So reading or archiving email on another device can leave one silent **No new email** in your notifications, because iOS doesn't let an app show nothing. It has no banner or sound, there is never more than one, and it goes when you open Nightjar. What you do in the app itself is cleared up as you leave. If your device wakes but can't reach Gmail, it says **You may have new email**. At most 8 emails are shown at once.
- **Switching account**: the list, your place in it, open searches and **Undo** start afresh each time. An account's photo shows as an initial until that account has been open since the app started.
- **Several accounts in Google Testing mode**: each account has to be on the project's list of test users, and each has its own 7-day limit.
- **Forwarding**: **Forward** passes on the same email that **Reply** answers, not an earlier one in the conversation. The write page shows the original's words, not its design. A forward can't be saved as a draft while its files are still downloading. Attached emails are passed on as `.eml` files.
- **Attachments**: a file is downloaded again each time you open or save it, because no copy is kept. One download runs at a time, and asking for another file stops the first. ZIP files, contacts, calendar files, web pages and attached emails can be saved but not opened.
- **iOS version**: requires iOS 27.1 or later.
- **Unread badge cap**: unread counts request up to 99 messages per view, so larger totals appear as `99+`.
- **Nested labels**: a label inside another is listed by its full name, such as "Work/Clients", not folded under it. Renaming one with others inside changes them one at a time, so if the connection drops partway, rename it again to finish.
- **Sender rules**: Gmail decides which new emails a rule applies to, and its matching is looser than Nightjar's. A very similar address could match too. Changing a rule doesn't take an earlier label off emails you already have. If Undo can't reach Gmail to take back the rule, it says so and doesn't try again by itself, though moved emails still go back.
- **Moving a sender's emails**: every email is checked for the exact address first, at about 200 a minute so Gmail's limit isn't reached. A sender with 3,000 emails takes about 15 minutes. Keep Nightjar open until it says it's done. Emails you sent from another address of your own count as someone else's until a sent one shows in **Recent emails**.
- **Search scope**: Gmail search excludes **Spam** and **Bin**.
- **Replying in a conversation**: **Reply** and **Reply all** answer the newest message that belongs to the list you opened, not an earlier one. In **Bin**, that is the newest message in the bin.
- **Sender's circle**: in an open email or sender profile, it shows up to two initials on a grey circle. Nightjar doesn't look up contacts or photos of other people.
- **Address suggestions**: they come from the last 100 emails you sent, plus any you send while Nightjar is open. Your iPhone contacts and people who only wrote to you aren't included. The first time you write after opening the app, they can take a few seconds to appear. A pasted name with an address keeps only the address.
- **7-day sign-in expiry in Google Testing mode**: personal Google Cloud projects left in **Testing** require signing in again every 7 days. See [Set up Google sign-in](set-up-google.md).
- **Dark emails**: this is experimental. A dark logo with a see-through background can be hard to see on black, and an email with more than 12,000 parts stays white. **Original colours** always shows it as it was sent.
- **Wide HTML emails**: emails with fixed-width tables wider than the screen are reflowed where possible and zoomed down (to a minimum of 25%) if they still overflow.
