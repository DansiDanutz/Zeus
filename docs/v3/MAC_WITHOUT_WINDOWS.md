# Calendar, Contacts, Mail, files and documents without a window

Zeus does these directly, then reads the result again before it says that it is done. Settings, "Without opening a window", and `zeus mac status` show what is ready.

| | Can | Cannot |
|---|---|---|
| Calendar and Reminders | find, add, change: title, calendar or list, start, end, time zone, all-day, place, notes, due date, completed | delete, invite, set up repeats or alerts |
| Contacts | find people | add, change |
| Mail | write a draft with To, Cc, Bcc, subject, text, attachments; change a draft Zeus wrote since it was opened, while it is open | send, reply, format, change any other draft |
| Files | list, copy, move, rename, write text files | delete, hidden files, `~/Library`, programs |
| PDF | read text by page | change, scanned pages |
| Excel `.xlsx` | read; set values of cells | formulas, merged or protected cells, `.xls` |
| Word `.docx`, PowerPoint `.pptx` | read; replace words of one style | tracked changes, words in several styles, older formats |
| CSV, TSV | read; set values | formulas |

This list is all there is. It was tested with a few files made by openpyxl, python-docx and python-pptx, and is **not** general compatibility with Office.

## Rules

- What a change replaces goes to the Trash: replaced files, and the old version of a document that is changed in place.
- Several files are done all or none. If something cannot be taken back, Zeus says which files were changed.
- If macOS or Mail does not answer, Zeus looks for the result and does not do it again. If it cannot tell, it says so.
- A task is only "Done and checked" when everything Zeus changed was read again.
- Changing something for the guests of an event, and replacing files, count as risky and follow your approval setting.

## Permissions

macOS asks the first time a task needs it: Calendar, Reminders, Contacts, Automation for Mail, and folders such as Documents.

**A signed Zeus app also needs these two lines in `packaging/Zeus.entitlements`**, or macOS refuses Calendar, Reminders and Contacts without asking:

```xml
<key>com.apple.security.personal-information.calendars</key><true/>
<key>com.apple.security.personal-information.addressbook</key><true/>
```

They are not in this version, because signing settings were not to be changed. Until they are, Zeus uses those apps through the screen.

## Not tested

The real Calendar, Reminders, Contacts and Mail of a person. Tests use stand-ins that can lose answers, refuse access or save something else. Mail's script was compiled but not run.
