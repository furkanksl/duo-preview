---
name: duo-preview
description: Test a website on a simulated iPhone Duo (foldable) or iPhone 13 on this Mac with the `duo` command. Use when asked to check, try, screenshot or record a site or localhost page on an iPhone, test signing in or up with saved passwords, on both phones, in portrait or landscape, folded or open, or across Safari tabs. Lighter than Xcode's Simulator.
---

# Duo Preview

`duo <command>` drives one shared app window and starts it in the background if needed. Failures print a reason and exit non-zero. `duo help` lists everything. If `duo` isn't found, use `~/.local/bin/duo`.

The person may be using the same window. Run `duo tabs` and `duo state` first, work in a tab of your own, and put the phone back as you found it. Send one command at a time: they all act on the current tab.

While a field is focused, `duo state` says which keyboard Safari would show (`keyboardType`, `returnKey`) and how much of the page stays above it (`visibleHeight`). Use it to check `type`, `inputmode` and `enterkeyhint`.

## Tabs

```sh
duo tabs                       # JSON: number, title, url, current, asleep
duo tab new localhost:3000     # opens it and switches to it
duo tab 1                      # switch
duo tab close 2                # without a number, closes the current one
```

Numbers shift when a tab closes, so list again. Tabs share cookies, and sites stay signed in after the app quits. The person's tabs come back when it starts, so open your own with `duo tab new` before `duo open`. Those marked asleep reload when you switch to them.

## Phones and rotation

```sh
duo device iphone-13           # or duo; tabs and page state are kept
duo rotate landscape           # or portrait
duo pose closed                # iPhone Duo only: closed, book, open, split
duo fold 120                   # iPhone Duo only: hinge angle, 0-180
```

Folding or opening the Duo can change its orientation, so rotate after `pose`, and check `orientation` and `viewport` in the JSON these print. On an open Duo, a second tab adds Safari's row of tabs and makes the page 42 points shorter.

To cover the layouts that matter: iPhone 13 portrait and landscape, then the Duo closed, open and split.

## Use the page

```sh
duo inspect                    # interactive elements with selectors; overflowsHorizontally flags a broken layout
duo tap 'text=Sign in'         # or a CSS selector, or x y; a real, trusted click
duo fill '#email' 'me@example.com'
duo select '#country' Turkey   # dropdowns, by label or value
duo upload '#photo' cat.png
duo key Enter                  # Tab, Escape, ArrowDown and so on
duo swipe '.carousel' left     # up, down, left, right; add a distance in pixels
duo hold '.card'               # long press
duo scroll 'footer'            # bring something into view
duo wait '.results'
```

Prefer these over scripting a click: they fail when something is covered or off screen, as it would be for a person. Use `>>` to go inside a frame or shadow root: `duo tap 'iframe#pay >> button'`. A frame from another site only takes `tap x y`.

`fill` replaces what is there. Use `focus` and `type` to test the on-screen keyboard or typing itself.

If a page opens an alert, confirm or prompt, it stops and commands say so. Answer with `duo dialog accept [text]` or `duo dialog dismiss`.

## Sign in

```sh
duo passwords                  # saved test accounts as JSON, passwords included; add a site to filter
duo passwords add localhost:3000 ada@example.com secret   # without a password, makes a strong one
duo passwords remove localhost:3000 ada@example.com
duo tap '#email'               # state lists offeredLogins for the site
duo passwords use              # fills name and password like the bar above the keyboard; add a name to choose
duo tap 'text=Sign in'
duo passwords save             # or dismiss, when state says passwordCard is save or update
```

Tapping an empty new-password field may bring a card with a strong password (`passwordCard` is `strong`): `duo passwords use` accepts it, `duo passwords dismiss` brings the keyboard. Any tap, fill or typing on the page closes a card by itself.

If `use` says the field isn't part of a sign-in form, iOS may not offer passwords there either; check its `autocomplete`. The list is shared with the person and kept as plain text, so only add test accounts, and remove those you added.

## The console

```sh
duo console                    # logs and errors; console clear to start afresh
duo eval 'document.title'      # runs in the page; prints the last value, and await works
duo eval --tab 2 'location.href'
```

`inspect`, `text`, `eval` and `console` take `--tab` to reach a tab that isn't on screen. What `eval` changes is lost when the page reloads.

## Look at it

```sh
duo screenshot --screen a.png  # the display, flat; best for checking layout
duo screenshot a.png           # the whole phone
duo record start demo.mp4      # films everything after it, changes of phone included
duo record stop                # prints the file's path
```

Open the image and look before saying a layout works. Always stop a recording you started, and don't use `duo quit` unless you were the one who started the app.
