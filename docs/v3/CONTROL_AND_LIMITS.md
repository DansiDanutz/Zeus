# Clicks, scrolling and limits

- **The same button.** Just before a click Zeus looks again. If the name of the control, the place of the window or the screens changed, it does not click and looks again.
- **Scrolling is measured.** Zeus compares the pictures before and after. It is told when nothing moved, or when it moved the wrong way, and after three attempts without movement it stops scrolling there.
- **A dead button.** After six clicks that changed neither the controls nor the picture, the same click is no longer sent. Beside a film nobody can tell, so there Zeus only gets a hint.
- **Limits.** At most 50 steps and 45 minutes for one task. Time spent waiting for you does not count.
- **Return on an order.** Where a button such as "Place order" is in sight, Zeus presses it and not Return. After a press the order is never sent again until the page says that it failed.

## Dexter (off by default)

A Dexter server can look for something on the screen that nothing else finds. Switch it on in Settings and enter its address. The picture of the screen, without private apps, is sent to that address. The place it returns is only a suggestion: Zeus checks it like any other click. Tested with a stand-in, not with a real Dexter model.
