---
name: duo-preview
description: Test a website on a simulated iPhone Duo (foldable) or iPhone 13 on this Mac with the `duo` command. Use when asked to check, try, screenshot or record a site or localhost page on an iPhone, on both phones, in portrait or landscape, folded or open, or across Safari tabs. Lighter than Xcode's Simulator.
---

# Duo Preview

`duo <command>` drives one shared app window and starts it in the background if needed. Failures print a reason and exit non-zero. `duo help` lists everything.

The person may be using the same window. Run `duo tabs` and `duo state` first, work in a tab of your own, and put the phone back as you found it. Send one command at a time: they all act on the current tab.

## Tabs

```sh
duo tabs                       # JSON: number, title, url, current, asleep
duo tab new localhost:3000     # opens it and switches to it
duo tab 1                      # switch
duo tab close 2                # without a number, closes the current one
```

Numbers shift when a tab closes, so list again. Tabs share cookies. Those marked asleep reload when you switch to them.

## Phones and rotation

```sh
duo device iphone-13           # or duo; tabs and page state are kept
duo rotate landscape           # or portrait
duo pose closed                # iPhone Duo only: closed, book, open, split
duo fold 120                   # iPhone Duo only: hinge angle, 0-180
```

Folding or opening the Duo can change its orientation, so rotate after `pose`, and check `orientation` and `viewport` in the JSON these print.

To cover the layouts that matter: iPhone 13 portrait and landscape, then the Duo closed, open and split.

## Use the page

```sh
duo inspect                    # interactive elements with selectors; overflowsHorizontally flags a broken layout
duo tap '#email'
duo type 'me@example.com'
duo wait '.results'
duo console                    # logs and errors
duo eval 'innerWidth'
```

## Look at it

```sh
duo screenshot --screen a.png  # the display, flat; best for checking layout
duo screenshot a.png           # the whole phone
duo record start demo.mp4      # films everything after it, changes of phone included
duo record stop                # prints the file's path
```

Open the image and look before saying a layout works. Always stop a recording you started, and don't use `duo quit` unless you were the one who started the app.
