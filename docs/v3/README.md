# Zeus 3.0.2

- [Web pages without the screen](WEB_PAGES.md)
- [Calendar, Contacts, Mail, files and documents without a window](MAC_WITHOUT_WINDOWS.md)
- [Clicks, scrolling and limits](CONTROL_AND_LIMITS.md)

## How a task ends

Every task ends with one status, the same in the app, the command line and MCP (`outcome` in the answer of `zeus_run_task`).

| Status | Meaning |
|---|---|
| `verified` | Zeus checked the recorded changes. For outgoing mail, see [Sent matching limits](MAC_WITHOUT_WINDOWS.md#mail-drafts-and-confirmation). |
| `finished` | Done, or answered. Not everything was read again |
| `unverified` | It may or may not have been done. Look before you try again. `mayHaveBeenSent` is set when something may have been sent |
| `incomplete`, `failed`, `cancelled` | Not done, with the reason |

An order, booking or payment is sent once. Without a confirmation on the page it is never sent again by itself. Zeus learns a way to do a task only from runs that succeeded.

## What works where

| | App | `zeus run` | MCP `zeus_run_task` | Live voice | Remote desktop |
|---|---|---|---|---|---|
| Status of a task | yes | yes | yes | own messages | no, it only passes input on |
| An order is sent once | yes | yes | yes | yes, within one connection | no |
| Web pages through the browser | yes | yes | yes | no, it reads no pages; it uses the screen | no |
| Calendar, Mail, files, documents | yes | yes | yes | no, their results are read back by a task | no |
| The control is looked at again just before the click | yes | yes | yes | no, only private apps and risky buttons are checked | no |
| Scrolling is measured, limits | yes | yes | yes | no | no |

From a terminal or an MCP client, macOS asks for access in the name of that program, not of Zeus.

Steps in web pages and steps without a window are planned each time. They are not yet repeated from memory without the AI.

## Off, missing or not proven

| | State |
|---|---|
| Dexter | off until you switch it on; never tried with a real model |
| Calendar, Reminders, Contacts in the signed app | require user permission, see [here](MAC_WITHOUT_WINDOWS.md#permissions) |
| Safari without the screen | missing, see [here](WEB_PAGES.md#safari-what-is-missing) |
| Your own Chrome, Edge, Brave, Vivaldi | set up, but not yet tried live |
| Calendar and Mail with real data | adding, finding and changing an event, reading Inbox, saving a draft, sending and replying were [tried with one account](MAC_WITHOUT_WINDOWS.md#not-tested) |
| Contacts and Reminders with real data | not tried |
| Tasks planned by a real AI with these features | not measured |

## Benchmark

`scripts/release-benchmark.sh <checkout of the earlier version> <folder>` runs 34 tasks three times on both versions: 10 in web pages, 11 without a window, 13 with the screen. A task that a version cannot do counts as not done.

It measures how steps are carried out and checked, **not how well an AI plans them**: the planner is a script. Web pages are real, in a test browser without a window. Files are real, in a temporary folder. The screen, Calendar, Contacts and Mail are simulated. The tasks were chosen for what 3.0 adds, and the earlier version may do some of them through the visible screen, which was not measured. It is no comparison with other products. The 250 tasks of the larger benchmark can be added in the same form to `Tests/ZeusCoreTests/ReleaseBenchmarkTests.swift`.

Result of 28 December 2026, commit `52a5760` against 2.9.0 (`3291ff6`), 102 runs each:

| | 2.9.0 | 3.0 |
|---|---|---|
| Right | 18 | 102 |
| No way to do it | 63 | 0 |
| Said done, and it was not | 15 | 0 |
| Pressed something nobody asked for | 15 | 0 |
| Sent or written twice | 0 | 0 |
| Pointer or keyboard used in background tasks | 0 | 0 |
| Calls to the planner | 369 | 438 |
| Median, 95th percentile | 0.03 s, 1.80 s | 0.42 s, 3.18 s |

The times do not show which one is faster: a task that 2.9.0 cannot do ends at once. In the tasks with the screen, which both can do, the median is 0.40 s and 0.41 s.
The run before, on `f64e10b`, had 99 of 102: a clock on the screen made a button without effect look alive. That was repaired.
