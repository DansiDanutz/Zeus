# Calendar, Contacts, Mail, files and documents without a window

Zeus performs these operations directly. Mail has specific verification limits described below. Settings, "Without opening a window", and `zeus mac status` show what is ready.

| | Can | Cannot |
|---|---|---|
| Calendar and Reminders | find, add, change: title, calendar or list, start, end, time zone, all-day, place, notes, due date, completed | delete, invite, set up repeats or alerts |
| Contacts | find people | add, change |
| Mail | List and read messages in named mailboxes. Write and send messages. Reply to messages in Inbox or Sent. | Reply to a message found only in another mailbox, format mail or edit arbitrary drafts. |
| Files | list, copy, move, rename, write text files | delete, hidden files, `~/Library`, programs |
| PDF | read text by page | change, scanned pages |
| Excel `.xlsx` | read; set values of cells | formulas, merged or protected cells, `.xls` |
| Word `.docx`, PowerPoint `.pptx` | read; replace words of one style | tracked changes, words in several styles, older formats |
| CSV, TSV | read; set values | formulas |

This list is all there is. It was tested with a few files made by openpyxl, python-docx and python-pptx, and is **not** general compatibility with Office.

## Mail drafts and confirmation

Zeus can edit or send an ordinary draft by ID while it is open if Zeus created it in the current session. A saved reply draft cannot be edited or sent by ID through Zeus, even in the same session. Zeus can mark a saved reply as checked without reading it back. Inspect the draft in Mail before sending it.

For a new message, Zeus checks for a new Sent item matching the subject and first To recipient. For a reply, it checks the subject alone. Both subject and recipient checks use case-insensitive substring matching, so even xfoo@example.com can match foo@example.com. Even “Done and checked” cannot identify the exact message or prove delivery. Check Sent before retrying.

## Rules

- What a change replaces goes to the Trash: replaced files, and the old version of a document that is changed in place.
- Several files are done all or none. If something cannot be taken back, Zeus says which files were changed.
- If macOS or Mail does not answer, Zeus looks for the result and does not do it again. If it cannot tell, it says so.
- For Mail, “Done and checked” is subject to the matching limits above.
- Changing something for the guests of an event, and replacing files, count as risky and follow your approval setting.

## Permissions

macOS asks the first time a task needs it: Calendar, Reminders, Contacts, Automation for Mail, and folders such as Documents.

**A signed Zeus app also needs these two lines in `packaging/Zeus.entitlements`**, or macOS refuses Calendar, Reminders and Contacts without asking:

```xml
<key>com.apple.security.personal-information.calendars</key><true/>
<key>com.apple.security.personal-information.addressbook</key><true/>
```

The release includes both entitlements. You still control access in System Settings.

## Not tested

Reminders, Contacts, sending mail and replying with a person's real data. Automated tests use stand-ins that can lose answers, refuse access or save something else.

With one person's real Calendar and Mail, on macOS 27.3.1, these were tried once each: adding, finding and changing an event, listing the newest message in Inbox, and saving a draft.
