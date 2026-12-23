# Using Opal Mail

Opal Mail connects directly to your Gmail accounts (or a built-in sample mailbox) and adapts its layout to iPhone Duo, iPhone and iPad.

## Lists and folders

Your mail is grouped into main views, folders and your own Gmail labels.

- **Main views**: **Primary**, **Social**, **Promotions**, **Updates**, **Starred** and **Important**. On iPhone and a closed iPhone Duo, these appear as a scrollable bar under the title. On an open iPhone Duo and iPad, they are in the menu beside the list.
- **Folders**: **Sent**, **Drafts**, **Spam**, **Bin**, **All mail**, **Whole inbox**, **Snoozed** and **Forums**. Open them from the menu, which sets similar ones together.
- **Labels**: your own labels appear in alphabetical order below Folders. Tap **New label** (the plus beside **Labels**) to make one. Press and hold a label and tap **Rename label…** to rename it. See [Labels, categories and stars](#labels-categories-and-stars).

**Primary** shows the same emails as in Gmail. If you turned off a tab there, such as **Updates**, Gmail puts those emails in Primary, and so does Opal Mail. **Updates** still shows them by themselves.

The main views show their unread message count (up to `99+`) in the menu, category bar and list header; other folders and labels show their unread count once you open them. **Whole inbox** shows all inbox categories together. Tap an email in **Drafts** to carry on writing it. Lists show the newest first, by the time on each row, so a new reply brings its conversation to the top.

## Marks in the list

Each row in the list uses distinct marks so you can scan quickly:

- **Unread**: a blue dot beside the sender's name, bold sender and subject text, and a bold tinted date.
- **Conversation count**: a grey number beside the sender's name when a conversation has more than one email.
- **Important**: an orange exclamation mark (`!`) beside the date.
- **Your labels**: a tinted tag beside the preview showing the first label on the conversation. If there are more, it shows `+1`, `+2` and so on.
- **Star**: an orange filled star on the right.
- **Sender circle**: the sender's first letter or number on a fixed colour.

## Opening and replying

Tap a conversation to open it.

- Opal Mail expands the newest email and any unread emails automatically.
- Under the subject you see **Important** and your labels, if it has any. Each email shows a short date, such as "Today, 10:47 PM". Emails from earlier years also show the year.
- If a conversation starts with three or more older read emails, they collapse behind a **`<N> earlier emails`** button. Tap it to show them.
- Under the sender is who the email went to, such as "To you and 2 others". Tap it to see every address. If Opal Mail can't read one of them, it says so instead of giving a number.
- Tap the line with the sender's name to expand or collapse that message. Tap the sender's circle to open [their profile](#a-senders-profile).
- An email is marked as read only after it is expanded on screen and its body has finished loading. Long emails that load separately stay unread until they finish loading. Nothing is marked as read while you are writing, selecting, in Settings, on a sender's profile or using another app, and an email you mark as unread stays unread while you have it open. To stop emails being marked by themselves, turn off [Mark as read when opened](#settings).
- If a message has attachments, Opal Mail lists them beneath the message. See [Attachments](#attachments).

To answer the newest email in an open conversation (in **Bin** or **Spam**, the newest one in that folder):

- Tap **Reply** to reply to the sender, or to the address they asked for replies at if that is different. If the newest message is your own, it goes to the people you sent it to.
- Open **More** and tap **Reply all** when there is more than one person on the email.

To pass the same email on to someone else, open **More** and tap **Forward**. See [Forwarding](#forwarding).

If a newer reply arrives in the conversation while it is open, Opal Mail loads it automatically, hides **Reply** and turns off **Forward** until the new email finishes loading so you do not answer the wrong message.

## Attachments

Each file on an email has its own row with its name and size. Nothing is downloaded until you ask for it.

- **Tap a file** to download and open it in Apple's Quick Look. The row shows how far it has got. Tap **Stop downloading** to give up.
- **Tap the three dots, or press and hold**, for **Open**, **Save to Photos** (pictures and videos only), **Save to Files** and **Share**.
- **Save all to Files** appears when an email has more than one file. If Gmail doesn't hand one over, Opal Mail says so before saving the rest.

Files are saved exactly as they were sent. The first time you use **Save to Photos**, iOS asks if Opal Mail may add to your photos. It can't see the ones you already have.

Some files can only be saved or shared, not opened:

- Web pages, SVG pictures, web archives, Markdown, playlists and scripts, because they can load things from the internet or run code. The same goes for files whose name and type disagree.
- Word, Excel, PowerPoint, Pages, Numbers and Keynote files, because they can refer to pictures on the internet.
- Kinds Opal Mail doesn't show, such as ZIP files, contacts and calendar files.
- Attached emails, which are saved as `.eml` files. If Gmail doesn't provide one, Opal Mail says it can't be opened.

Opening or saving a file never marks an email as read or changes it. Closing the email, opening another, changing view, selecting emails, writing or signing out stops a download. Folding or unfolding an iPhone Duo doesn't.

## A sender's profile

In an open email, tap the sender's circle. For the open email or one selected email you can also open **More** and tap **View sender**, which shows whoever sent the newest email you received in it. In the list, tapping a circle still selects the email.

- The full address is under the name. Check it if something seems odd, because anyone can write any name. Tap it to copy it.
- **New email** opens the write page with their address filled in.
- **Always load images** is on once you have loaded images in one of their emails. Turn it off to be asked again.
- **Recent emails** shows up to 10 of the latest from that address, wherever they are except **Spam** and **Bin**. A blue dot means unread. Looking at them here doesn't mark them read. Tap one to close the profile and open its conversation.

### Moving a sender's emails

The profile has two separate ways to sort someone's emails. Neither is shown for your own address.

**Always move to…** makes a rule for new emails. Gmail keeps it, so it works even when Opal Mail is closed.

1. Tap **Always move to…**. The first time, Opal Mail explains why Google will ask you to sign in again. Tap **Continue** and allow it, or **Not now** to leave things as they are. If you say no, everything else still works.
2. Leave **Move existing emails too** on to move the emails you already have as well, or turn it off.
3. Tap a category or label, or **New label…**. If existing emails will move too, Opal Mail asks you to confirm with **Set rule**.

- A label takes new emails out of the inbox. A category keeps them in it.
- The profile shows the rule beside **New emails go to**. To change it, tap **Always move to…** again and choose somewhere else.
- **Remove rule** stops it. Emails already moved stay where they are.
- If Gmail already has several rules for the same sender, the profile lists each one. Changing or removing one leaves the others alone.

**Move all emails…** moves the emails you have now, once, without a rule. It asks you to confirm with **Move all**, and needs no extra permission.

Moving to a label adds it to every email from that exact address and takes them out of the inbox. It doesn't take off other labels. Moving to a category changes only the emails still in the inbox. **Spam**, **Bin** and drafts are left alone, and so are other people's replies in the same conversations.

When it's done, a message says how many moved, with **Undo**. Undo puts back only what changed. If the emails moved along with a new rule, it also removes that rule, or puts the earlier one back, and says so.

To see every rule, open **Settings > Sender rules**. Tap one to change or remove it.

## Selecting multiple emails

You can act on several conversations at once:

- Tap any email's sender circle, or press and hold a row for a moment. A tip above the list says so until you have done it once or closed it.
- Tap additional rows to add or remove them from the selection.
- Tap **Select all** (or **Deselect all**) in the header.
- Use **Archive** (or **Restore** / **Not spam**), **Delete**, **Mark as read** (**Mark all as read** for several) / **Mark as unread**, or **More** to apply one action to every selected conversation.
- Tap **Stop selecting** to leave selection mode.

## Swiping

Swipe a row in the list for quick actions. Each way can have up to two buttons, and swiping all the way across does the one nearest the edge. You can change the first two in [Settings](#settings):

- **Swipe right**: **Read** or **Unread**.
- **Swipe left**: **Archive** and **Delete**. A full swipe archives, so it doesn't delete anything unless you choose **Delete** first in Settings.
- **Swipe left in Spam**: **Not spam** and **Delete**.
- **Swipe left in Bin**: **Restore**.

## Delete, Bin, Spam and restore

- **Delete** moves the conversation to **Bin**.
- **More > Report spam** moves received emails in the conversation to **Spam**.
- In **Bin**, tap **Restore** (in the toolbar or by swiping left) to put received emails back in the inbox and your own replies back in **Sent**.
- In **Spam**, tap **Not spam** to do the same.
- You can also use **More > Move to** from **Bin** or **Spam** to place a conversation straight into an inbox category (**Primary**, **Social**, **Promotions**, **Updates** or **Forums**) or under one of your labels.
- Archiving, deleting or restoring the open email opens the next one on an open iPhone Duo and iPad, and goes back to the list on a closed iPhone Duo and iPhone. Change either under **After archiving or deleting** in **Settings**.

There is no permanent delete button. As noted in the **Bin** and **Spam** headers, Gmail deletes messages in those folders permanently after 30 days.

## Undo

Most actions (archiving, deleting, restoring, marking read or unread, moving, labelling, marking important and reporting spam) show an **Undo** button at the bottom for 5 seconds (25 with VoiceOver). Longer messages, such as what went wrong, stay for 10. The ring beside it counts down the seconds left. It has words beside it only when there is something you couldn't see for yourself, such as a change that partly failed. VoiceOver always says what happened. Marking one email read or unread shows no bar, because doing it again undoes it.

Tap **Undo** to reverse only what changed. Undo works even if Gmail has not answered yet or your connection dropped. Starring and sending an email do not have an Undo button.

## Marking as read

Press and hold an email to select it. **Mark as read** appears at the top. Select more, or tap **Select all**, and it becomes **Mark all as read**. The read button beside **Archive** and **Delete** has the same name and does the same thing.

- After **Select all**, it also covers unread emails further down that haven't loaded yet. Otherwise it covers only the ones you selected, even if you ticked every email on screen yourself.
- After **Select all**, it only covers emails that arrived before you tapped **Select all**. If the list has more to load, those that were on it show as read at once, and **Undo** appears once Gmail finishes.
- If Gmail can't be reached, or is limiting how much Opal Mail can ask for, the change waits and is sent when it's back. If you close Opal Mail first, it is sent the next time you open it within a day, and then without an **Undo**. This is only for marking as read. For anything else, keep Opal Mail open until it is sent.
- It doesn't appear when nothing selected is unread. The envelope button beside it can mark emails unread.

## Labels, categories and stars

- **Stars**: tap the star on any list row or next to the subject of an open conversation to **Add star** or **Remove star**. Tapping a star does not cancel a multi-email selection.
- **Label as**: open **More > Label as**. Labels the email already has are ticked. Tap one to add it, or to take off one that is ticked. The email stays in the inbox. With several emails selected, a label is ticked only if all of them have it, and tapping one that isn't adds it to them all.
- **Move to**: open **More > Move to** and choose a category (**Primary**, **Social**, **Promotions**, **Updates** or **Forums**) or one of your labels. Moving to a label adds it and takes the email out of the inbox, **Spam** or **Bin**. If you are looking at one label and move the email to another, it leaves the first.
- **New label…** is at the bottom of both menus. The label you make is used straight away.
- The categories in **Move to**, **Mark important** and **Report spam** aren't shown for conversations that hold only emails you sent.
- **Importance**: open **More** and tap **Mark important** or **Mark not important**.

### Making and renaming labels

You can make a label from the menu, from **Move to** and **Label as**, and from **Settings > Labels**. Tap a label in **Settings > Labels** to rename it.

- Capital letters don't make a name different, so "work" and "Work" can't both exist. Gmail keeps some names for itself, such as "Inbox".
- A slash puts one label inside another, as in Gmail: "Work/Clients" is inside "Work". Renaming "Work" renames everything inside it too.

## Search

- On iPhone and a closed iPhone Duo, tap **Search**, type into **Search all mail** and press the keyboard's search key.
- On an open iPhone Duo and iPad, type directly into the **Search all mail** field above the list and press the search key.

When signed in to Gmail, search asks Gmail across your mailbox excluding **Spam** and **Bin**. Clearing the search text or tapping **Close search** returns you to the view you were in.

## Writing an email

Tap **Write an email** to open the composer.

1. Type an address in **To**. People you've emailed before appear underneath as you type part of their name or address. Tap one to add them. A comma, a space or Return turns it into a pill. Tap a pill, then tap it again, to remove it. An address with an orange outline isn't complete, and **Send** stays off until it is fixed. Tap **Cc** to add more people.
2. Add a **Subject** and write your email.
3. Tap **Send**.

If you have a [signature](#settings), it is already in new emails, replies and forwards, with an empty line above it to write on. Change or delete it there for that email only.

A small bar sits above the keyboard:

- **Format** (Aa) opens Apple's own Format panel: headings, bold, italic, underline, strikethrough, colour, font, size, lists, alignment and indents.
- **Attach** (the paperclip) offers **Take photo or video**, **Photo library**, **Scan document**, **Scan text** and **Attach file**. Scanned pages become one PDF, and scanned text goes into the email.

Photos are made smaller before they are sent, and lose the place they were taken and other camera details. Moving GIFs keep moving and lose any hidden details. Files you attach are sent exactly as they are. One email holds about 18 MB, because Gmail's limit is 25 MB and files grow on the way.

When replying, the original email appears in a block below your text and is included when sent. An email that came only as a designed page, with no plain text, isn't quoted. If Opal Mail cannot safely read a sender's reply address or a recipient on a **Reply all**, it shows a warning at the top so you can check **To** and **Cc** before sending.

### Forwarding

**More > Forward** opens a new email with the original below your own words, under who it was from, when, its subject and who it went to. It starts a new conversation, and works on emails you sent as well. It is off until the original has loaded.

- The original keeps its design, including the pictures inside it. You see its words here, and **Sent with its original design** below them. Remote images aren't loaded.
- Its attachments come along, exactly as they were. They download while you write, and **Send** is off until they are ready. Tap the cross on one to leave it out.
- If a file can't be downloaded, or doesn't fit in one email, Opal Mail says so. You can try again or leave it out, and it asks before sending or saving without it.
- A saved forward keeps its design, pictures and files when you open it again from **Drafts**. If another app has changed it since, Opal Mail tells you when the design can't be kept.

### If the app closes while you're writing

iOS can close Opal Mail while you use another app. The email you were writing is kept on this device and opens again when you come back, with its formatting and files. If it was being sent at that moment, Opal Mail asks you to check **Sent** first. A photo or file that was still being added may have to be attached again. Opal Mail tells you, and asks before sending without it.

### Drafts

If you tap **Close** after writing something, you can choose **Save draft**, **Discard** or **Keep writing**. Tap a draft in **Drafts** to carry on, then send it or save your changes. Swipe left on a draft to delete it. Deleted drafts can't be brought back.

A draft can only keep full email addresses. If one is unfinished, Opal Mail asks before leaving it out.

If you change, send or delete a draft somewhere else while it is open here, Opal Mail doesn't replace the other version. You can save or send yours as a separate email.

A draft begun in another app can have formatting Opal Mail can't keep. It tells you so before you change it. If it can't read the words at all, it leaves the draft alone and asks you to open it in Gmail.

If your connection drops while sending, Opal Mail does not retry automatically and warns you to check **Sent** so the email is not sent twice.

## Images in emails

Remote images in HTML emails are blocked by default so senders cannot tell when you open a message.

- When an email has remote images, a **Load images** button appears above it.
- Tapping **Load images** loads HTTPS images, and trusts that sender: images in their other emails, and the next ones they send, load by themselves. Trust is for one exact address in one account.
- To change your mind, tap the sender's circle and turn off **Always load images**. **Forget trusted senders** in [Settings](#settings) does it for all of them at once.
- To be asked less, set **Load images** in Settings to **Primary and Important**, or to **Always**.
- Emails in **Spam** and **Bin** always wait for you to tap **Load images**. There it is only for that email, during that visit, and trusts nobody.
- Links inside emails always open outside Opal Mail.

For technical details, see [Privacy and security](privacy-and-security.md).

## How new mail arrives

- While Opal Mail is open on screen, it quietly checks for new mail every 20 seconds.
- Returning to the app after switching away refreshes the current view.
- Pull down on the list, or tap the current view again in the menu or category bar, to refresh immediately.
- Opal Mail remembers your scroll position in each view when you switch views or fold and unfold an iPhone Duo.

If you lose your connection while organising mail, your changes stay on screen and a banner shows how many changes are waiting for Gmail. Opal Mail retries automatically every 15 seconds and again when you refresh.

## Notifications

Turn on **New email** in **Settings > Notifications**. iOS asks for permission the first time. Each account has its own switch.

- A notification says who the email is from and its subject. With more than one account on, it also says which account it came to.
- You hear only about new email in **Primary**, the same as the list shows. **Social**, **Promotions** and the rest never notify you.
- Tap one to open that email, in its own account. If you are writing an email, that stays open instead.
- The number on the app's icon is how many emails still have a notification waiting, in every account that has them on. It isn't everything unread, so older email doesn't count. It goes down as you read, archive or delete them, here or on another device. If you clear the notifications away yourself, it goes the next time you open the app.
- Opening an email clears its notification. If you read, archive or delete it on another device, it is cleared the next time your device hears from Gmail.
- While the account is open on screen, the list updates by itself and nothing is announced.
- Now and then a silent **No new email** can appear among your notifications. See [Limitations](limitations.md#known-limits).

## Settings

Open the menu and tap **Settings** at the bottom, which stays in place while the list scrolls. Changes take effect at once, and folding or unfolding an iPhone Duo keeps Settings open. Tap **Close** when you're done.

| Setting | Choices | To begin with |
| --- | --- | --- |
| **Appearance** | **Match device**, **Light**, **Dark** | **Match device** |
| **Preview** | **None**, **1 line**, **2 lines** | **1 line** |
| **Swipe left** | **Archive**, **Delete**, **Mark read or unread**, **Star**, **None** | **Archive** |
| Its **Second button** | The same | **Delete** |
| **Swipe right** | The same | **Mark read or unread** |
| Its **Second button** | The same | **None** |
| **Load images** | **Ask for each sender**, **Primary and Important**, **Always** | **Ask for each sender** |
| **Mark as read when opened** | On or off | On |
| **After archiving or deleting**: **Closed or iPhone** | **Next email**, **Back to the list** | **Back to the list** |
| **After archiving or deleting**: **Open or iPad** | **Next email**, **Back to the list** | **Next email** |
| **Signature** | On or off, and your own text | Off |

- **Account** shows the account that is open. **Manage Google Account** opens Google's own page in your browser. **Sign out** is here too, and is only for the account shown.
- **Notifications** turns them on or off for the account shown. See [Notifications](#notifications). It is there only if the build is [set up for them](set-up-notifications.md), and not in sample mail.
- **Labels** opens a page where you can make and rename labels.
- **Sender rules** lists the rules made with **Always move to…**, and any filter made in Gmail that does the same. Tap one to change or remove it. Other Gmail filters aren't listed or changed.
- **Appearance** covers the whole app. Emails that choose their own colours stay on white.
- **Preview** is how much of each email the list shows under its subject. At the largest text sizes it shows one line more than you choose, unless you choose **None**.
- **Swipe left** and **Swipe right**: swiping all the way across does what you choose, and **Second button** adds another beside it. If you choose what the other one has, they change places. If you choose **Delete** first, a full swipe deletes, and you can still tap **Undo**. **Bin**, **Spam** and **Drafts** keep their own swipes.
- **Load images**: loading images can tell senders you opened their email. **Primary and Important** covers everything Gmail puts in Primary, even after you archive it, and anything it marks important. None of the choices apply to emails in **Spam** or **Bin**. **Forget trusted senders** shows once you have trusted someone. See [Images in emails](#images-in-emails).
- **Mark as read when opened**: when it's off, emails stay unread until you mark them yourself, including one that opens by itself after you archive another. Turning it on again affects emails you open from then on.
- **After archiving or deleting** also applies after moving an email or reporting spam.
- **Dark emails**, under **Experimental**, is off until you turn it on. In dark mode it redraws emails designed on white on black instead. Photos, strong colours and anything over a picture stay as designed. Tap **Original colours** above an email to see it as it was sent, and **Dark colours** to go back.
- **Signature** is plain text, added to new emails, replies and forwards, above the original email. Drafts you open again don't get another one. An email with nothing but the signature closes without asking to save. Each account has its own, and signing out removes it. Your other settings are the same for every account, apart from the senders you trust with images and whether sender rules are allowed.
- **Privacy** says how your email is handled, and **About** shows the app's version.

## More than one account

The menu shows a round photo for each account down its left side, with a ring around the one that is open. If there are more than fit, scroll them.

- **Add account** (the plus below the photos) opens Google's sign-in page. Choose or enter another account there. Opal Mail keeps the others signed in and opens the new one. If you choose one you already have, its sign-in is renewed and it opens. If you close Google's page, or signing in fails, nothing changes.
- **To switch**, tap a photo. Only one account is open at a time, and you see only its emails, labels, counts and address suggestions. The one you used last opens the next time you start the app.
- **Changes still on their way** to Gmail get about 5 seconds to arrive before the switch. If some can't be sent, such as when you're offline, Opal Mail asks first, because switching could lose them. Tap **Cancel** to stay and let them finish, or **Switch** to go anyway. You can't tap **Undo** for a change in the other account after switching.
- **While an email is being written or sent**, the account doesn't change. An account you were adding at that moment is still added, and you can tap its photo later.

If your Google project is still in testing, add every account to its list of test users first. See [Set up Google sign-in](set-up-google.md).

Sample mail has two made-up accounts, so you can try switching. **Add account** only explains there that it needs a real sign-in.

## Your profile photo and signing out

If you allowed the optional profile permission when signing in, Opal Mail shows your Google profile photo in the menu and compact top bar. Without it, you see your initial or a person icon. After the app starts, each of your other accounts shows its initial until you open it.

If Google asks you to sign in again, use the same account, so changes still waiting are sent. To sign out, open the menu, tap **Settings**, then **Sign out**, and confirm. That signs out only the account that is open. Another of your accounts opens in its place, or the welcome page if there are no others. The question says if Gmail hasn't confirmed some of your changes yet, because signing out could lose them. When trying sample mail, tap **Leave sample mail** there instead.

## Layouts

Opal Mail adapts to each device and screen width:

- **iPhone Duo closed**: a single-column list with a side dock for **Profile and menu**, **Search**, **Write an email** and selection or reading actions. Tap **Profile and menu** to slide the menu over the page, leaving the dock in view. Your photo and the **Settings** button are down its left side. Or switch views with the category bar under the header. The app stays upright while the Duo is closed.
- **iPhone Duo open**: three areas side by side: the menu, the email list and the open email. Held upright, there is room for two, and **Show menu** slides the menu over the list. With the menu showing, the list ends at the fold. Tap **Hide menu** beside the list's title, or swipe the menu left, to give the list and the email more room. The list then ends a little before the fold, so the email gets the larger share. The same button brings the menu back. If **Reduce Motion** is on in iOS Settings, the menu, the list and the email change places at once instead of sliding. Folding the Duo keeps your open email and scroll position; if you were selecting emails, folding keeps the selection and closes the open email.
- **iPhone**: a single-column list with **Profile and menu** in the top right, **Search** and **Write an email** in the bottom bar, and the category bar under the header.
- **iPad**: the same menu, list and reading layout as an open iPhone Duo, with the same buttons down the right side.

On an open iPhone Duo, an iPad or a large iPhone on its side, tap **Expand email** to fill the screen with the open email. It is above the email, at the top left. Tap **Show list** in the same place to go back, with the menu as you left it. Archiving, deleting or moving the email keeps the next one full screen, and **Undo** shows there too. If no email is left open, the list comes back by itself. Folding the Duo also ends full screen. On an 11-inch iPad held upright, **Show menu** slides the menu over the list, as on a Duo held upright.

On wide layouts (open iPhone Duo and iPad), archiving, deleting, moving or reporting spam on a single open conversation automatically opens the next conversation in the list, unless you choose **Back to the list** in [Settings](#settings).
