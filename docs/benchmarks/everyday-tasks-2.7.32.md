# Everyday tasks, Zeus 2.7.32 (26 December 2026)

Real desktop, one try per task and round, five minutes at most. A check outside Zeus decides the result: the saved file, event, reminder, note or setting, or a code that only the finished form shows.

## Ten tasks, three rounds

Builds before 2.7.32 was final; Zeus was changed between rounds.

| Task | Round 1 | Round 2 | Round 3 |
|---|---|---|---|
| Look something up on a website | pass, 30 s | pass, 9 s | pass, 13 s |
| Add a calendar event | **fail**, 21 s | **fail**, 17 s | pass, 21 s |
| Fill in a web form | pass, 21 s | **fail**, 24 s | pass, 22 s |
| Sort files into folders | pass, 13 s | pass, 15 s | pass, 8 s |
| Change a Mac setting | pass, 18 s | pass, 27 s | pass, 24 s |
| Set a reminder | pass, 43 s | pass, 50 s | **fail**, 24 s |
| Write a note | pass, 6 s | pass, 10 s | pass, 7 s |
| Edit a letter | pass, 31 s | pass, 18 s | **fail**, 20 s |
| Answer from a PDF | pass, 8 s | pass, 8 s | pass, 8 s |
| Make a smaller picture | pass, 10 s | pass, 7 s | pass, 8 s |
| **Passed** | 9 of 10 | 8 of 10 | 8 of 10 |

## Ten new tasks

| Task | Result |
|---|---|
| Compare products on a web page | pass, 12 s |
| Move a calendar event * | pass, 31 s |
| Fill in a form in Chrome | pass, 18 s |
| Zip a folder without one file | pass, 8 s |
| Hide the Dock | pass, 17 s |
| Set two reminders | **fail**, 59 s |
| Add to an existing note | pass, 16 s |
| Correct a name | pass, 20 s |
| Read a photo of a receipt * | pass, 22 s |
| Rename files by date | pass, 8 s |
| **Passed** | 9 of 10 |

\* The test itself was faulty the first time: one task never reached Zeus, one picture was unreadable. The table shows the first valid try, on a later build. The reminder task passed on that later build too; that second try is not counted.

## Limits

- The runs used several builds, so the totals do not describe one fixed version.
- Forty runs are too few for a precise success rate.
- No other product has done these tasks yet, so they say nothing about a ranking.
