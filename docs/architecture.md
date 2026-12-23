# Architecture

Opal Mail is a SwiftUI app (Swift 6, iOS 27.1) with a small extension for notifications, built around one `@MainActor @Observable` store (`MailStore`) and a `Sendable` service protocol (`MailService`) with two implementations: `GmailService` for live Gmail and `SampleMailService` for the in-memory sample mailbox.

## Parts of the app

```mermaid
flowchart LR
    Views["Views (SwiftUI)"] --> Store["MailStore + Reading (@MainActor)"]
    App["OpalMailApp + Session"] --> Store
    App --> Auth["GoogleAuth (actor)"]
    Store --> Service["MailService (protocol)"]
    Service --> Gmail["GmailService"]
    Service --> Sample["SampleMailService (actor)"]
    Gmail --> Auth
    Gmail --> API["Gmail & Userinfo APIs"]
    Auth --> Keychain["iOS Keychain"]
    Auth --> OAuth["Google OAuth2"]
```

- **`OpalMail/App/`**: `OpalMailApp` and `Session` own the sign-in lifecycle, know every account, and hold the active `MailStore` and `AppSettings`.
- **`OpalMail/Model/`**: value models (`Mail`, `MailAttachment`, `Mailbox`, `UserLabel`, `SenderRule`, `Draft`, `MailContact`, `HTMLBody`, `SimpleHTML`, `HTMLText`), the `MailService` protocol, `SampleMailService`, `Reading`, `ReceivedFiles`, `FileShelf`, `AppSettings` and `MailStore`.
- **`OpalMail/Gmail/`**: `GoogleAuth` (PKCE sign-in, token refresh, Keychain), `GmailService` (direct REST calls, retries, summary cache), `Download` (files) and `GmailModels` (MIME decoding, charset handling, HTML unescaping).
- **`Alerts/`**, **`Shared/`** and **`relay/`**: see [Notifications](#notifications).
- **`OpalMail/Views/`**: `WelcomeView`, `MailboxView`, `MenuView`, `ThreadListView`, `ThreadView`, `AttachmentList`, `FilePresenter`, `ActionItems`, `LabelViews`, `SenderView`, `RuleViews`, `ComposeView`, `SettingsView`, `HTMLMessage` and `Style`.

## MailStore

[MailStore.swift](../OpalMail/Model/MailStore.swift) separates server truth from user intent so the interface reacts immediately without getting corrupted by slow responses, retries or partial failures.

### Layered state

1. **What Gmail last said (`base` and `confirmedLabels`)**: `base` holds the current view's `Entry` list, while `confirmedLabels` records the latest confirmed Gmail label set for every message ID seen in any view.
2. **Changes on their way (`operations`)**: each user action appends an `Operation` containing target `LabelEdit` steps (what the final label change should be, not just a diff against optimistic state, so later operations still hold if an earlier one fails).
3. **Confirmed changes (`confirmed`)**: a rolling log of the last 500 confirmed label batches, each numbered by `confirmedCount`. When a thread list response returns from Gmail, `entries(_:asOf:)` replays any `confirmed` edits recorded after that request started. Slow refreshes cannot resurrect archived or deleted mail.
4. **Derived UI state (`rebuild()`)**: overlays non-cancelled `pendingEdits` on top of `base` and passes each thread through `Mailbox.scoped(_:)`. A conversation stays listed after a read, star or label change and disappears as soon as its labels no longer match the current mailbox. Unread counts (`counts`) are derived the same way via `unreadDelta(_:)`, except for `99+` totals which are marked stale and refreshed after pending operations finish.

### Undo

- Every label change is reduced per message via `LabelEdit.edits(for:_:)` to only the labels that actually change (`effective(on:)`).
- While an operation is still in `operations`, tapping **Undo** marks it `isCancelled = true` and rebuilds immediately. When the runner finishes or exits that operation, any chunks already sent (or left uncertain) are reversed by inserting an `.undo` operation at the front of the queue (`first: true`) so newer user actions queued behind it still win.
- For completed operations, `applied` stores the exact `LabelEdit` list (keeping the most recent 200 operation IDs) and **Undo** enqueues their inverses. `inverse(of:doneBy:)` leaves out any label that something later asked about on the same message (`asked`), so undoing an older change can't reverse a newer one.
- **Mark all as read**, after **Select all** in a list with more to load, uses the time **Select all** was tapped (`selectedAll`, then `pressed`) and fetches matching unread IDs with Gmail's `before:<unix_seconds>` filter before mutating, so mail arriving after that stays unread and partial progress can still be undone. The unread messages already listed (`expected`) show as read at once. If Gmail's search leaves any of them out, or misses some that were just moved in, up to 25 of each are looked up, and only those still unread and still in that view are included. If there was any difference, the list is loaded again. When the whole list had loaded, only the messages listed when **Select all** was tapped are changed.

### Serial queue, retries and uncertainty

- `runner` processes `operations` strictly one at a time in order, splitting each step into batches of at most 1,000 messages (`messages/batchModify`).
- Inside [GmailService.swift](../OpalMail/Gmail/GmailService.swift), repeatable requests retry automatically on HTTP 429, 403 `rateLimitExceeded` and 5xx (up to 5 waits, honouring `Retry-After` up to 60 seconds or exponential backoff with jitter), up to 2 waits on mid-connection network failures, and once on HTTP 401 after refreshing the access token. A request for a list or a summary that hears nothing for 20 seconds counts as a network failure. Whole conversations, long bodies, files and changes get the usual minute. If Gmail still says it has had too many requests, the error is `MailError.busy`, which is never a reason to give a change up. A change that couldn't get an access token was never sent, so it fails as `.offline`, not as one that may have worked.
- Sending (`messages/send`) sets `isRepeatable = false`: once the request might have left the device, it never retries and throws `MailError.maybeSent` so an email is never sent twice. A 401 or a rate limit is still retried, because Gmail refused those before sending anything.
- If a label change still fails with a transient error (offline, lost answer, Gmail's limit, expired sign-in), `MailStore` stops the runner, updates `waitingChanges` and schedules a retry every 15 seconds (and also resumes on refresh or foreground check).
- When a request fails with `mayHaveWorked` (5xx or `.noAnswer`), the exact chunk and computed `edits` are saved in `operation.uncertain`. On retry or undo, the store uses those saved edits even if a reload already reflects the change on Gmail's side.
- If one request is refused after an earlier try inside it got no answer, `GmailService` throws `refusedAfterTrying`, so the store stops retrying. If **Undo** was tapped before then, the change is still reversed in case it went through. Otherwise the message says Gmail didn't confirm it and offers **Undo** for it all the same, which does no harm if it never happened, and the list is loaded again to show what really happened.
- A clear client refusal (4xx other than 403/429, or `.badResponse`) or 4 server errors without any progress between them drops that single operation and reports the error so one bad change cannot block the queue forever.

### Marking as read while the app is closed

- `WaitingChanges` ([WaitingChanges.swift](../OpalMail/Model/WaitingChanges.swift)) keeps what is still being marked as read, as `WaitingRead`, with only message and label IDs. Nothing else is kept: the person may have restored or moved an email on another device since, so an old archive, delete or **Undo** is never repeated.
- `MailStore` writes the file at once, each time `operations` changes what it should hold. Emails that a later change marks unread are left out, and so is anything undone. For everything in a view it keeps the view and the time, not what was found, and looks again.
- `findWaiting()` puts them back before the first refresh, unless they are more than a day old. If the file can't be read yet, it tries again at each refresh and saves nothing until then. They have no **Undo**, and say something only if Gmail refuses them (`isRestored`). An email marked unread on another device within that day can be marked read again.
- Switching account keeps them for when that account is opened again. Signing out removes them.

### Primary

- Which emails are in **Primary** depends on the tabs someone has in Gmail, so it is asked for with `category:primary` rather than a label. The Gmail API can't say which tabs those are. `foldedCategories()` works it out by looking whether the newest email of each category is in Primary too, each time the account is loaded.
  A category with no email in the inbox says nothing, so what was known about it stands.
- `Mailbox.contains(_:folded:)` uses that for your own changes, which show before Gmail confirms them. It is asked only when a change touches one of the view's `decidingLabels`. Otherwise Gmail's own list decides, so reading or starring an email never makes it leave.
- For a search, which Primary is too, Gmail's `threads.list` goes by the oldest email that matches, not the newest, so a new reply in an old conversation could be pages down. `GmailService.conversations(_:pageToken:)` asks `messages.list` instead, which gives the newest first, and shows each conversation once.
- `category:primary` is a search, and search can be slow to notice a change. For two minutes after you move something in or out of Primary (`searchDelay`), the store goes by its labels instead, for the list and for marking everything read. One that Gmail's list is missing is asked about by itself (`askAboutMissing(from:)`), in case it left again on another device.

### Moved mail and saved views

- Every list except **Drafts** is shown newest first by the time on its rows (`newestFirst(_:)`). That can be your own reply's, which Gmail doesn't go by in the inbox. `base` keeps Gmail's order, which paging relies on.
- `savedViews` caches up to 8 recent mailboxes in memory so switching back shows the list immediately while refreshing in the background. On refresh, `verified` tracks how many rows from the top Gmail has reconfirmed, and `checkLaterPages()` re-checks previously loaded pages so mail moved elsewhere does not linger below the fold.
- `moved` remembers about 200 recently changed threads, more after a large batch, each with the number of its last confirmed change (`lastChange`). `listAsOf` is the number of changes confirmed when Gmail was asked for the list on screen. `newsForList()` compares the two to find threads that list can't be right about, and `includeMoved()` puts them in, in date order, if they belong there. It runs when you switch view, tap **Undo** or receive a page from Gmail.
- Threads older than everything loaded wait for their own page. If a newer list from Gmail lacks a thread it should have, `forgetMovedElsewhere(asOf:page:)` drops it, because it was moved somewhere else since, and clears it from the other saved views. Search and **Snoozed** rely on Gmail alone.
- **Restore** changes each received message in one request, so a lost connection can't take it out of **Bin** without putting it in the inbox.

### Labels

- `Mailbox.label(id:)` holds only the ID. Views, saved lists, totals, scroll positions and queued changes are all keyed by `Mailbox`, so a rename can't lose any of them. The name lives only in `labels`, and `title(of:)` looks it up, which is also what makes every view update.
- `UserLabel.name(from:among:)` ([UserLabel.swift](../OpalMail/Model/UserLabel.swift)) checks a typed name before Gmail is asked. `GmailService` turns 409, 400 and 404 into a `LabelProblem`.
- Gmail nests labels by name alone, so `renamed(to:among:)` lists every label to change. The one you renamed goes last: if something fails on the way it still has its old name, and renaming it again finishes the rest.
- After a lost answer, `found(after:where:)` asks for the labels again to see whether the change went through. `labelChanges` spots a list of labels that was asked for before a change, and asks again.
- `move(_:to:from:)` for a label is an ordinary change in the queue, so **Undo** and retries work as for any other. `naming` holds the open card on the store, so folding keeps it. `LabelNamingCard` shows it, once on the main screen and once in each sheet that can start it.

## Reading and fetching ahead

- `Reading` lives on `MailStore` (cached in `readings`, up to 40 conversations) rather than inside SwiftUI view state, so folding or unfolding an iPhone Duo preserves expanded messages, loaded bodies and measured web view heights.
- **Progressive first page**: `GmailService.page` fetches thread summaries 6 at a time and calls `soFar` with the contiguous prefix ready from the top down so early rows appear without jumping. `SummaryCache` (up to 5,000 threads) skips re-fetching summaries for unchanged conversations. With each page, `updateSummaries()` asks Gmail's `history.list` what has happened since last time: label changes are applied to what is kept, and a conversation with a new or deleted email is fetched again. That usually costs 2 units, where fetching one conversation costs 40. Changes made here are applied as soon as Gmail confirms them. If its answer was lost, or the history disagrees with a change made here in the last two minutes, which of them came last isn't known, so the conversation is fetched again. If the history can't be had, it is asked for once more after the list has loaded. If that fails too, or it doesn't go back far enough, everything is fetched again. The exception is when Gmail's limit or the connection is the problem and there is already a history: then the load fails and what is on screen stays.
- **Gmail's limit**: `GmailService.Budget` counts what every request costs over the last minute. Fetching ahead waits once 3,000 of the 6,000 units are gone, checking a sender's emails at 4,000, loading more of a list at 5,000 and the first page of one at 5,500. What the person asks for, such as marking as read or opening an email, isn't held back by it, though changes are still sent one at a time, so one can wait behind a long move of a sender's emails. The count is kept for each account while the app is open. If Gmail says to stop all the same, whatever can wait does so for 10 seconds. It can't see what the notification extension or other apps use.
- **Prefetching**: once scrolling settles (`ThreadListView` waits 300 ms, `MailStore.prefetch` waits 250 ms), up to 8 visible conversations are fetched 3 at a time. Opening a conversation also prefetches its neighbours (`+1`, `-1`, `+2`). It fetches at most 20 conversations a minute (`mostFetchedAhead`), through `messagesAhead(in:)`, which shares one allowance (`Pace`) with checking a sender's emails, and none while a sender's emails are being moved and stops when everything is being marked read, to leave room in Gmail's limits for what you ask for. Prefetching never marks messages read and pauses while changes are waiting or sign-in is needed.
- **Long bodies and read state**: Gmail stores very large message parts as separate attachment IDs (`unfinished`). `finishBodies(in:)` fetches them lazily only when a message is expanded, newest first. `markShownAsRead()` marks a message read only when it is in `markWhenSeen`, expanded on screen, fully loaded (`unfinished == nil`) and not hidden behind multi-selection, the composer, Settings or a sender's profile, and only if **Mark as read when opened** is on. `presented` records which messages have been on screen, as opposed to only fetched ahead, `keptUnread` those you marked unread on this visit, and `isInFront` whether the app is on screen.
- **Polling**: while `scenePhase == .active`, `MailboxView` runs `store.watchForMail()` every 20 seconds as a quiet refresh (`isQuietLoad = true`, suppressing transient error toasts) and refreshes when returning to the foreground.

## Attachments

- `MailAttachment` ([MailAttachment.swift](../OpalMail/Model/MailAttachment.swift)) describes a file without its contents. It decides on `safeName`, on whether Quick Look may show it (`opening`, from its declared type and its ending) and on whether it belongs in Photos (`media`).
- Gmail's attachment IDs change between fetches. `GmailService.attachment` uses the one it has, and if Gmail refuses it, loads the message again and finds the same file by `position`, name, type and size. It does that once.
- `Download` and `FileDecoder` ([Download.swift](../OpalMail/Gmail/Download.swift)) decode Gmail's answer as it arrives, so a 25 MB file is held once and not as text as well. An answer that stops short, or holds less than the size it gives, is an error, never a shorter file. The usual rules for retrying and signing in again apply.
- `ReceivedFiles` ([ReceivedFiles.swift](../OpalMail/Model/ReceivedFiles.swift)) belongs to `MailStore`, so folding doesn't interrupt it. It runs one request at a time, and `cancel()` is called when the email is left or something else covers it.
- `FileShelf` ([FileShelf.swift](../OpalMail/Model/FileShelf.swift)) is the only code that writes received files to disk. Each request has its own folder inside one that is cleared at launch, at sign-out and whenever a file is finished with.
- `FilePresenter` ([FilePresenter.swift](../OpalMail/Views/FilePresenter.swift)) shows Quick Look, the export picker or the share sheet from outside the layouts, and reports when each has really gone.

## Sender profiles

- `showSender(_:)` puts a `SenderProfile` on `MailStore.sender`, which presents the sheet above the layouts, so folding keeps it. It is fetched only then.
- `recentEmails(from:)` searches with the address in quotes, then checks each email's `From`, because Gmail's search also finds addresses that only look alike. Each result carries its whole conversation.
- The results go through `entries(_:asOf:)` like a list, so your own changes are laid over them and **Undo** knows their labels.
- `open(_:in:)` opens a result as part of **All mail**. Judged by the list on screen, it would close as soon as it was marked read.
- `composeToSender()` keeps the new draft in `nextDraft` until `leftSender()`, because one sheet can't replace another that is still closing.

### Moving a sender's emails

- `moveAll(from:to:)` queues a `.moveSender` operation with no steps. Like **Mark all as read**, it finds its messages when its turn comes, so it can wait offline and follows the changes before it.
- `messages(from:before:inInbox:knowing:)` lists the message IDs, then asks for each one's `From` and labels in one request. Gmail's search is loose, so every one is checked, and what it had comes from a single moment. `findMoves` puts that in `confirmedLabels`. From there the usual queue works out what each message really needs, and **Undo** reverses exactly that.
- `Mailbox.move` is the change: a label adds itself and removes `INBOX`. A category replaces the other categories, and only for mail in the inbox.

### Sender rules

- A rule is a Gmail filter. `SenderRule(filter:)` ([SenderRule.swift](../OpalMail/Model/SenderRule.swift)) reads one only if its sole criterion is one exact `from`, and all it does is add one label or category, with or without skipping the inbox. Anything else returns nil, so the app can't list, change or delete it.
- Rules don't go through the queue. `inTurn` does one thing at a time, and `changeRules` asks Gmail for the current rules each time. Gmail can't edit a filter, so the new one is created before the old one is deleted. If creating fails, the old one is still there. Only the rule that was chosen is replaced or removed. If it isn't in Gmail as it was shown, or there is one that wasn't shown, `ruleChanged` stops it. `RuleChange.after` lets **Undo** see that nothing has changed since.
- Creating isn't safe to repeat. After a lost answer, `GmailService.createRule` looks for the new one in Gmail's list a few times, and never asks for it again. If it isn't there, it says so with `ruleUncertain`.
- `ruleChanges` links a move to the rule set with it, so one **Undo** reverses both. If the rule was changed again since, it stays.
- `asksBeforeRules` is true for Gmail and false for sample mail. `canSetRules` combines it with `AppSettings.allowsRules`, and `RuleQuestions.whenAllowed` asks before carrying on.

## Writing

- `Draft` ([Draft.swift](../OpalMail/Model/Draft.swift)) holds the email. `body` is always the plain words, and `rich` is a `RichText` only when there is formatting. `encoded` builds the finished email: plain text alone, or plain text and HTML together, with files beside them. Words are sent as quoted-printable, which stays readable, because spam filters count words hidden in base64 against an email. Files are base64.
- `RichText` ([RichText.swift](../OpalMail/Model/RichText.swift)) is the formatted text as simple values. It writes its own small set of HTML and reads the same set back. Anything else returns nil, so a draft from another app is opened as plain text with a warning, never changed silently. If there are no plain words either, opening it throws `draftUnreadable`.
- `BodyEditor` ([BodyEditor.swift](../OpalMail/Views/BodyEditor.swift)) wraps a `UITextView` and applies the choices made in `UITextFormattingViewController`, Apple's Format panel.
- `AddressBook` ([AddressBook.swift](../OpalMail/Model/AddressBook.swift)) finds people you have written to by the start of any word in their name or address, those you write to most first. `MailStore.loadAddresses()` fills it from **Sent**, four pages of 25, the first time you write. Those requests share `Pace` with moving a sender's emails. `send` adds to it. `Suggestions` holds what is on screen, and changes it only when something is typed, so a row can't move under a finger as more pages arrive.
- `DraftFile` ([DraftFile.swift](../OpalMail/Model/DraftFile.swift)) prepares files away from the main thread. Emails with files go to Gmail's upload address, under the same rules for trying again as any other email.
- `Draft.forward` ([Forward.swift](../OpalMail/Model/Forward.swift)) starts a forward. `quoted` holds the header and the original's words, taken from its HTML by `HTMLText` ([HTMLText.swift](../OpalMail/Model/HTMLText.swift)) if it had no plain text. `original` holds its untouched HTML (`MailMessage.source`) and the pictures it refers to by `cid:`. The only thing changed is a `<meta charset>`, because it is sent as UTF-8.
- `ForwardedHTML.pictures(in:)` decides which files the design really shows, using `HTMLTags` ([HTMLTags.swift](../OpalMail/Model/HTMLTags.swift)), which reads tags and quoted attributes the way a browser does. Any other file stays in view, where it can be taken off.
- `ForwardedHTML.page(after:)` puts your words, the header and the original in one page with two HTML comments between them. `ForwardedHTML.read(_:)` uses those to take a saved draft apart again. If another app removed them, or changed only the plain version, the draft opens as plain text with the usual warning. A `cid:` counts only where a picture would be drawn, and only for a picture. A long design is prepared away from the main thread.
- A forward with pictures is `multipart/related` around the text and HTML, inside `multipart/mixed` if it has files. Attached emails are sent as `application/octet-stream`, because `message/rfc822` may not be base64.
- `IncomingFiles` fetches a forward's files one at a time while the write page is open. It checks each size before downloading, and keeps the ones that failed until you try again or leave them out.
- Saved drafts use Gmail's drafts API. A new draft is sent only once, because trying twice could leave two. Gmail gives a draft a new message each time it is saved, so `savedMessageID` is checked before every replacement (including each retry) and before sending. A different one throws `draftChanged`, and the write page offers to carry on as a separate email. `deleteDraft(messageID:)` deletes only a draft that still holds that message. `draft(messageID:)` opens a draft only if every piece of it arrived.
- A conversation's drafts are in `MailThread.drafts`, not `messages`, because Gmail refuses label changes on them.
- `UnfinishedEmail` ([UnfinishedEmail.swift](../OpalMail/Model/UnfinishedEmail.swift)) keeps the email being written when the app leaves the screen, and `MailStore.start()` brings it back. Each account has a file of its own, named with `accountID`, and `find(for:)` takes over the single file of earlier versions. Each save takes a turn from `nextTurn(for:)` first, and only the latest is written, so a slow one can't replace a newer one or bring back an email that was sent. `Draft.lostFiles` counts files that weren't ready in time. `ExtraTime` ([ExtraTime.swift](../OpalMail/App/ExtraTime.swift)) asks iOS for time to finish sending and saving.
- `Prompt` ([Prompt.swift](../OpalMail/Views/Prompt.swift)) replaces system alerts, which are centred beside the closed Duo's dock and not on the page. With a `Field` it also takes a line of text. Then it stays clear of the keyboard, and stays open until `submit` returns nil.

- `Draft.signed(_:)` puts the signature in a new email. Only `MailStore.compose()`, `reply(to:all:)` and `forward(_:)` call it, so a draft opened again is never signed. `isSigned` puts the cursor above it, and `hasChanges(since:)` decides whether closing has to ask.

## Settings

- `AppSettings` ([AppSettings.swift](../OpalMail/Model/AppSettings.swift)) is one observable object over `UserDefaults`, with keys that start `settings.`. `Session` holds it and gives it to each `MailStore`, so views and the store read the same values and changes show at once. A missing or unknown value counts as the default.
- Without a `UserDefaults`, it saves nothing. That is what `Session` and `MailStore` use unless told otherwise, so tests, which run inside the app, can't touch real settings. Only `OpalMailApp` passes `.standard`.
- The store applies the settings that change what happens: `markShownAsRead()` checks `marksReadWhenOpened`, `change(…)` checks `afterMoving`, or `afterMovingAlone` when no list is beside it, before opening the next email, and `loadsImagesUnasked(in:)` looks at the message's own labels as well as the list it was opened from. `leftSwipe(in:)` and `rightSwipe(in:)` give a row's swipe buttons, first the one a full swipe runs.
- `isShowingSettings` is on `MailStore`, not in a view, because folding replaces the layout. Nothing is marked read behind Settings.
- `WindowAppearance` ([SettingsView.swift](../OpalMail/Views/SettingsView.swift)) sets `overrideUserInterfaceStyle` on the window, which also covers sheets, web views and Apple's own screens.
- `signature`, `usesSignature` and `allowsRules` belong to one account, under `settings.account.<accountID>.`. `accountID` is a SHA-256 of the address, because the address itself stays in the Keychain. `opened(for:)` makes a new object for each account that is opened, so a late write from the last one's screens or answers can't reach it. The rest is read from the same keys by all of them.
- `belong(to:)` runs at launch and gives the account what earlier versions saved without saying whose it was. `forgetAccount()` runs on signing out, removes these three and stops that object saving them again. `forgetAccounts(except:)` runs when an account is added, and clears what is left of any that aren't signed in.

## HTML safety and rendering

Emails follow a two-path renderer:

1. **Native text fast path (`SimpleHTML`)**: when an HTML body is under 60,000 UTF-8 bytes and contains only basic structural and inline tags (`div`, `p`, `ul`, `ol`, `li`, `blockquote`, `span`, `a`, `b`, `strong`, `i`, `em`, `u`, `br`, `wbr`, `html`, `body`, `head`) with no styling attributes (`style`, `background`, `bgcolor`, `color`, `align`) and only links whose attributes can be read in one way, [SimpleHTML.swift](../OpalMail/Model/SimpleHTML.swift) converts it to an `AttributedString` on arrival. Plain-text emails also detect links once via `HTMLBody.linked(_:)`.
2. **Isolated web view (`HTMLBody` + `HTMLMessage`)**: emails with tables, styles, headings or images are cleaned once in [HTMLBody.swift](../OpalMail/Model/HTMLBody.swift) (stripping `<link>`, `<meta>`, `<base>`, `<iframe>`, `<object>` and `<embed>`) and rendered inside `MeasuringWebView` in [HTMLMessage.swift](../OpalMail/Views/HTMLMessage.swift).
   If **Dark emails** is on, `DarkEmail` ([DarkEmail.swift](../OpalMail/Model/DarkEmail.swift)) redraws an email designed on white, as a user script that runs once its words are there. It works out every element's real background first, then changes one colour at a time. The page is hidden until it is done, and shows itself after 1.5 seconds whatever happens.

`WebEngine` keeps two pre-warmed `WKWebView` instances ready from app launch with JavaScript disabled, a non-persistent `WKWebsiteDataStore` of its own for each web view, a strict `Content-Security-Policy` (`default-src 'none'`, `img-src data:` until `MailStore.loadsImagesUnasked` or a tap on **Load images** adds `https:; upgrade-insecure-requests`), disabled link previews and external link opening for `https`, `http`, `mailto` and `tel` URLs only. `MeasuringWebView.fit()` adds a `narrow` class when content overflows horizontally and scales wide layouts down with CSS `zoom` (to a minimum of `0.25`), reporting measured heights back into `Reading.heights` keyed by message ID, width and image state.

## Sign-in and the Keychain

- `SignInRequest` ([GoogleAuth.swift](../OpalMail/Gmail/GoogleAuth.swift)) builds an OAuth 2.0 Authorization Code URL with PKCE (SHA-256 `code_challenge`) and random `state`, using the reversed client ID as a custom redirect scheme with `ASWebAuthenticationSession` (`WebAuthenticationSession`).
- `Session.readSignIns()` tells "none" from "can't be read yet", because iOS can start the app before the device has first been unlocked. It is tried again whenever the app comes to the front, and until it works nobody is treated as signed out.
- `Session.finish` ([OpalMailApp.swift](../OpalMail/App/OpalMailApp.swift)) validates the new token and fetches the account's Gmail address using an isolated `GoogleAuth.candidate` before touching the Keychain or replacing the active `MailStore`. If it is the open account, `store.signedInAgain(using:)` keeps the current navigation and draft. Any other is saved beside the ones already there and then opened as if its photo had been tapped. A monotonic `attempt` counter ensures signing out during sign-in always wins: it is checked in the same step as saving, with nothing in between.
- `Session.change(to:)` goes to another account. It gives `finishChanges(within:)` up to 5 seconds, then checks `unconfirmedChanges` and replaces the store in one step, so no change can slip in between. If some are left it sets `leaving`, which `AccountPrompts` shows as a question. It does nothing while `isWriting`. `opening` marks the photo in `AccountRail` and stops more taps, and `OpalMailApp` ignores touches in the mailbox until it is done.
- One `MailStore` is live at a time. `stop(forgetting: false)` ends the old one without removing its unfinished email. Each account has its own `GoogleAuth`, `GmailService` and `URLSession`, so nothing remembered by a connection can answer for another account. `GoogleAuth.rest()` lets a renewal that is already on its way be saved before the object is retired.
- `SignInStorage` keeps one Keychain item for each account, and one called `current` with the address used last. Earlier versions had a single item called `sign-in`. That account stays in it, so there is no move that could fail. An item is changed in place, never deleted first. `renew(_:with:)` saves a renewed token only if the one it replaces is still there, so it can't bring back an account that signed out or replace a newer sign-in.
- `Session.allowRules(using:)` signs in to the same account again with `gmail.settings.basic` added, because Google doesn't support adding a scope from an installed app. `finish` sets `allowsRules` from what Google says was granted. `keepsRules` makes later sign-ins to that account ask for it again, and only those.
- A filter request without the permission throws `rulesNotAllowed`, not `missingPermission`, so it never leads to **Sign in again**.
- `GoogleAuth` is an `actor` that coalesces concurrent refreshes into a single `refreshing` task, refreshes tokens when fewer than 60 seconds remain, persists `SavedSignIn` (`refreshToken` and `address`) through `SignInStorage` in the Keychain under service `io.github.blurbery.opalmail.google` with `kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly`, and on sign-out deletes that account's Keychain item before revoking the refresh token with Google.

## Notifications

Four parts, because iOS won't let an app wait for email by itself:

1. **Gmail** is asked, with `users.watch`, to report changes to a Pub/Sub topic. Other categories, Spam, Bin, Sent and drafts are left out. It forgets after a week, so [NewMail.swift](../Shared/NewMail.swift) asks again when a day has passed, whenever the app opens or a notification arrives.
2. **The relay** ([relay/](../relay)) is a Cloudflare Worker with one Durable Object per account, named by `String.accountID`. It checks that a report has Google's signature, passes on the first change at once and gathers any others within 5 seconds into one, and tries again if Apple can't be reached.
3. **[AlertService.swift](../Alerts/AlertService.swift)**, a notification service extension, runs for each nudge. `NewMail.check` reads Gmail's history since the last one, waits briefly if Gmail hasn't caught up with its own report, and returns new email in Primary along with what has been read or put away. It also sets the number on the app's icon, which is always worked out again from the notifications that are left (`AlertContent.waiting`), so it can't drift. `NewMail.isNew` must agree with `Mailbox.primary`, and a test compares them.
4. **[Alerts.swift](../OpalMail/App/Alerts.swift)** in the app turns them on and off, passes on a new sign-in or device token when the app comes to the front, opens what is tapped, and for a few seconds after you leave takes away the quiet notification that your own last change caused.

[AlertAccount.swift](../Shared/AlertAccount.swift) keeps what the extension needs in a Keychain group of its own. The app alone writes `AlertAccount`. `AlertProgress` belongs to `NewMail.check` once it has started, and `AlertStanding`, written by both, is separate so that neither can undo the other's progress. An answer is dropped if the account was turned off, or off and on again, while Gmail was answering. The app's sign-ins stay where they were, out of the extension's reach, and only accounts with notifications on are copied. Progress is saved only after Gmail has answered everything, so a failure shows an email late rather than never.

A build from Xcode and one from TestFlight use different Apple servers. The relay finds out which by trying the other when the first doesn't know the device.

## Colours

[Style.swift](../OpalMail/Views/Style.swift) names every tone, each with a light and a dark value: `opalBase` for the list and the open email, which is pure black at night, `opalMenu` for the menu, `opalRaised` for fields, `opalSelected` for the open or ticked row, and `opalGrey` for quieter words. Use these instead of system greys. Text needs a contrast of at least 4.5:1, so `opalOrange` is for marks only and `opalOrangeText` is for words.

## Layouts

[MailboxView.swift](../OpalMail/Views/MailboxView.swift) branches on `horizontalSizeClass`:

- **`AccountRail`** is the left side of the menu: every account's photo, **Add account** and **Settings**. It comes and goes with the rest of the menu. On a wide screen the menu is always loaded and only moves, because making it each time would stutter. The button that shows and hides it is part of the list's title, so the two move as one with the list.
- **`MenuPanel`** gives the menu its glass and shape. It is a material under a nearly opaque fill (`opalMenu`), because Apple's own glass is never as dark as the page at night. It is black then, with a purple glow in the bottom corner. Its rows use `opalMenuInk`, `opalMenuQuiet` and `opalVeil`, which have no tint: `ConcentricRectangle` follows the screen's corners, but is never less than 30 pt, except beside a closed Duo's hinge. There the screen is nearly square, so those two corners are 8 pt.
- **`OrientationLock`** ([OrientationLock.swift](../OpalMail/App/OrientationLock.swift)) keeps a closed Duo upright. `HingeReader` hears about folding from `UIHingeInteraction`.
- **`CompactLayout`** (iPhone and closed iPhone Duo): a single `NavigationStack` with `ThreadListView` pushing `ThreadView`, plus `MenuDrawer`, which slides `MenuView` over it and stops short of a side dock. `ThreadListView` and `ThreadView` read `@Environment(\.toolbarVerticalEdge)` to detect when iOS places a vertical side dock (closed Duo) and adjust toolbar item placements and horizontal margins accordingly.
- **`WideLayout`** (open iPhone Duo and iPad): `ThreadListView` and `ThreadView` in one row, with `MenuView` at the left. The menu slides in and out in one piece. From 820 pt wide, not counting an iPad's dock, it moves the list along. Below that it comes over the list, no taller than 660 pt. Apple's `NavigationSplitView` isn't used, because its sidebar can't float or change its height. `fold(in:)` inspects `reservedRegions(kind: .division, options: .includeInactive)` for the Duo's vertical fold. `listWidth(in:menu:fold:)` ends the list there beside the menu, and at 88% of the way to it without the menu, which is 44% of the screen. With no fold it falls back to 42% of available width (clamped between 260 and 340 pt). **Expand email** sets `expands`, which moves the list and menu off the left side without unloading them, so the list keeps its place. They are disabled and hidden from VoiceOver there. `Mover` ([Mover.swift](../OpalMail/Views/Mover.swift)) slides the menu, the list and the email, for the menu and for **Expand email**, so that a move costs no layout. First everything is laid out in one step as the move needs it (`Laid`): the list as wide as it gets, the email's page reaching as far left as it gets, and the email's words wrapped for where they will stop. Then a display link moves `shown`, which the parts read for themselves (`Moved`, `ListEdge`), on a spring that never overshoots (`glide`), and when it stops everything is laid out once more, as it stays. Laying it out in every frame would squeeze the words and stutter. SwiftUI's own animations aren't used, because a list doesn't pass them on to its rows and each column would start a frame or two apart. Parts are drawn on whole pixels (`snapped`), because iOS lays out and paints some of them again whenever they sit differently on the pixels. While the list moves, its edge passes over the rows: their stars and dates move in with it (`Kept`), their words fade out there (`Faded`) and are cut to fit once it stops, and the header is laid out to fit (`Fitted`). In the email only the left side slides. The star, the times, the buttons at the far edge and the far ends of the attachment rows stay where they are (`undone`, `Stretched`), because the email's right edge never moves. Where a bar runs along the top of the email (a Duo held upright, or a large iPhone on its side), its page is laid out in every frame so that the bar keeps beside the list (`PageEdge`), and only the email's words are held (`Held`). With Reduce Motion everything is in its new place at once. The line around `MenuPanel` is cut out of a gradient, because a line drawn with one is painted again in every frame that the menu moves. `ThreadView` shows the toast instead of the list. The button is drawn over the email, level with the menu button, unless there is a bar along the top to hold it (a Duo held upright, or a large iPhone on its side).
- **`SideDock`** ([ActionItems.swift](../OpalMail/Views/ActionItems.swift)) is an iPad's copy of the bar iOS puts down the side of an open Duo, because iOS has no such bar for an iPad. Both use `ActionItems.buttons`, so their buttons and menus can't drift apart.
