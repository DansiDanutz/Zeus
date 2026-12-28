# Web pages without the screen

Zeus can read and use a page through a small browser extension. It needs no pointer, no keyboard and no window in front, so you can keep working. Without the extension Zeus uses the screen as before.

## Set up

1. In Zeus, open Settings, "Web pages", and choose **Set up** beside your browser. This writes one file, `NativeMessagingHosts/dev.danslab.zeus.browser.json`, into that browser's folder in `~/Library/Application Support`. From the Terminal: `zeus browser install`, and `zeus browser status` shows whether it works.
2. Choose **Show the extension folder**. In the browser, open the extensions page, switch on Developer mode and drag the folder onto it.
3. Restart the browser.
4. On each site Zeus may use, click the Zeus icon and **Allow Zeus on this site**.

## What it may do

- It has no site by itself. You allow each one, and you can take it back in the same place or in the browser's own settings.
- It does not work in private windows and reads no cookies, history or saved passwords.
- Passwords, one-time codes and card numbers are neither read nor filled in. They are recognised by the kind of field and its name; a page that names them misleadingly can defeat that.
- Only Zeus's own program, started by the browser with the fixed identifier of the extension, can talk to it.
- A step is checked in the page at the moment it is done: the same page, the same control, the same row, nothing in front of it. Otherwise nothing happens and Zeus looks again.
- A press without an answer is never repeated by itself.

## Remove

Choose **Remove** in Settings, or run `zeus browser uninstall`. Then remove the extension in the browser. Nothing else stays behind.

## What was tested

| | |
|---|---|
| Chrome for Testing (Chromium), without a window | the whole way: Zeus, connection, extension, real pages |
| Your installed Chrome, Edge, Brave, Vivaldi | setup files only, in a test folder. Not run in the browser itself |
| Safari | the script for the page runs in WebKit. **Not available**, see below |

Not supported: fields drawn on a canvas, uploads, drag and drop, pages of the browser itself, PDF pages.

## Safari: what is missing

Safari loads an extension only from inside a signed app. It needs a full Xcode project with a `SafariWebExtensionHandler` that passes the messages on, and an app group shared by Zeus and the extension. That changes signing, so it was left out. `page.js` can be used as it is. Until then Zeus uses Safari through the screen.
