# Duo Preview

An iPhone Duo or iPhone 13 on your Mac for testing websites. The Duo folds Apple's own 3D model, and the page stays live on the glass at every angle: tap it, scroll it and type into it while the phone is half open.

It is a small native app (SceneKit and WebKit). It does not use Xcode's simulator.

This is an unofficial project. It is not affiliated with, sponsored by or endorsed by Apple. iPhone and Safari are trademarks of Apple Inc.

## Install

You need macOS 26 or later and Apple's command line tools with Swift 6.2 or later. If you don't have the tools, run `xcode-select --install`. The full Xcode app works too, but isn't required.

```sh
git clone https://github.com/furkanksl/duo-preview.git
cd duo-preview
python3 scripts/prepare-model.py   # once, downloads the phone models from Apple
./scripts/run                      # builds the app and opens it
```

The app is `dist/Duo Preview.app`. You can move it to your Applications folder and open it from there.

To let Claude Code or Codex use it, open **Settings** (⌘,) in the app and choose **Install All**.

<details>
<summary>Or set it up by hand</summary>

Run this from the `duo-preview` folder. If you moved the app, change the first line to where it is now.

```sh
APP="$PWD/dist/Duo Preview.app/Contents"

# The duo command
mkdir -p ~/.local/bin
ln -s "$APP/Helpers/duo" ~/.local/bin/duo

# The skill for Claude Code
mkdir -p ~/.claude/skills
ln -s "$APP/Resources/skills/duo-preview" ~/.claude/skills/duo-preview

# The skill for Codex
mkdir -p ~/.codex/skills
ln -s "$APP/Resources/skills/duo-preview" ~/.codex/skills/duo-preview
```

If your terminal can't find `duo`, add `export PATH="$HOME/.local/bin:$PATH"` to `~/.zshrc` and open a new window. Then restart your agent so it picks up the skill.

There is no MCP server to add. Any other agent that can run terminal commands can use `duo` too; `duo help` lists everything.

</details>

To update, run `git pull` and then `./scripts/run` again. `./scripts/build` builds without opening the app.

## Use

| To | Do |
|---|---|
| Change phone | The name in the control bar, or ⌥⌘1 for iPhone Duo and ⌥⌘2 for iPhone 13. Your tabs come along |
| Fold | Drag the hinge slider, pinch on the phone, or press ⌘1 to ⌘4 for Closed, Book, Open and Split |
| Turn it around | Drag outside the screen. Double-click the backdrop or press ⌘0 to face front |
| Rotate | ⌥⌘R |
| Scroll | Two fingers, or drag and flick like a finger |
| Type | Tap a field, then use the on-screen keys or your Mac's keyboard |
| Go somewhere | ⌘L, or tap the address on the phone. `localhost:3000` and `:3000` both work. Mac shortcuts such as ⌥←, ⌘A and ⌘Z work there, and a long address scrolls when you drag it or use two fingers |
| Open a tab | `+` on the phone, or ⌘T. Links that open a new window get their own tab |
| See all tabs | The squares button on the phone, or ⇧⌘\. Tap a card to switch, × to close |
| Switch tabs | Tap one in the row on an open Duo or an iPhone 13 on its side, swipe the address bar sideways, or ⇧⌘[ and ⇧⌘]. Swiping past the last tab opens a new one |
| Go back or forward | Swipe in from the left or right edge of the page, or use the arrows |
| Inspect | Right-click the page when the phone is flat, or use Safari's Develop menu |
| See what it can do | ⌘D opens the demo, a postcard that folds with the phone |
| Start afresh | Duo Preview › Clear Website Data…. Until then sites keep you signed in, even after quitting. Your tabs come back too |
| Save a screenshot | ⌘S, to the Desktop |
| Record a video | The round button beside the camera, or ⇧⌘S; again to stop. Saves an MP4 of the phone to the Desktop, with a dot where you touch and no sound |

## Viewports

These match the sizes Apple published for [Safari 27.1](https://webkit.org/blog/18486/webkit-features-for-safari-27-1/). The small height applies while Safari's bar is expanded, and the large one after you scroll down.

| Display | Width | Small height | Large height |
|---|---|---|---|
| Cover, portrait | 382 | 580 | 618 |
| Cover, landscape | 594 | 368 | 406 |
| Inner, portrait | 669 | 867 | 902 |
| Inner, landscape | 951 | 585 | 620 |
| Inner, split | 385 | 571 | 609 |

With two or more tabs open, the open Duo shows them in a row under the address bar, as Safari does. That takes another 42 points off the small height: 825 in portrait and 543 in landscape. The row was measured in landscape on Apple's simulator; portrait assumes the same.

The iPhone 13's were measured in Safari 27.0 on Apple's own simulator:

| iPhone 13 | Width | Small height | Large height |
|---|---|---|---|
| Portrait | 390 | 699 | 739 |
| Landscape | 750, or 844 with `viewport-fit=cover` | 280 | 390 |

On its side, `env(safe-area-inset-*)` gives 20 at the bottom, and 47 left and right with `viewport-fit=cover`. In portrait they are all 0, because Safari's own controls already keep clear of the notch.

`svh`, `lvh`, `innerHeight` and a device pixel ratio of 3 follow from these. The keyboard shrinks `visualViewport` and leaves the layout alone, as on iOS. A page without a viewport tag is laid out 980 pixels wide.

## Keyboards

Tapping a field brings up the keyboard Safari would show for it:

| Field | Keyboard |
|---|---|
| Text | Suggestions, and capitals as `autocapitalize` asks. `autocorrect="off"` or `spellcheck="false"` removes the suggestions |
| `type` or `inputmode` of `email`, `url`, `search`, `tel`, `numeric`, `decimal`, and `type="number"` | The matching keys or number pad. `pattern="[0-9]*"` gives the number pad too |
| Password, or the user name of a login form | The Passwords bar, or the [accounts](#passwords) saved for the site |
| `enterkeyhint` | The return key's symbol. A form with an `action` gets Go or Search by itself |

## Passwords

Keep test accounts in **Settings** (⌘,) under **Passwords**, and the phone uses them as iOS does:

- **Signing in:** the bar above the keyboard shows the accounts saved for the site. Tap one to fill in the form, or the key to see them all.
- **Signing up:** an empty new-password field is offered a strong password, which is saved when you send the form.
- **After signing in:** the phone offers to save a new password or update a changed one. It doesn't if the site asks for the password again.

An account saved for `example.com` is offered on `login.example.com` too. A port only has to match if you saved one, so `localhost:3000` and `localhost:5173` can have their own. `autocomplete` values of `username`, `current-password` and `new-password` are followed, and without them the form's layout decides.

They are stored as plain text in `~/Library/Application Support/Duo Preview/passwords.json`, and agents can read them. **Only use test accounts.** Your real passwords in Apple's Passwords app are never read. Passkeys aren't supported, `passwordrules` is ignored, and filled fields don't turn yellow or match `:autofill`.

## From a terminal or an agent

`dist/duo` drives the same window, and starts the app in the background if needed.

```sh
./dist/duo open localhost:3000
./dist/duo inspect                    # elements, selectors and positions as JSON
./dist/duo tap 'text=Sign in'
./dist/duo fill '#email' 'me@example.com'
./dist/duo swipe '.carousel' left      # also: select, upload, hold, key, scroll
./dist/duo eval --tab 2 'location.href'  # JavaScript in any tab
./dist/duo dialog accept               # answer an alert, confirm or prompt
./dist/duo tab new localhost:3000/cart   # then: tabs, tab 1, tab close 2
./dist/duo device iphone-13            # or duo
./dist/duo pose book                   # iPhone Duo only
./dist/duo screenshot phone.png       # the phone; --screen for the display, --website for the page
./dist/duo record start demo.mp4      # then: record stop
./dist/duo console                    # logs and errors from the page
```

So that agents working in any project can find it, open **Settings** (⌘,) and choose **Install All**. This links `duo` into `~/.local/bin` and the skill in `skills/duo-preview` into Claude Code and Codex. Both live inside the app, so they stay up to date with it; if you move the app, Settings offers to update them.

Run `./dist/duo help` for everything. Failures print a reason and exit with a non-zero status.

## Differences from a real phone

- The engine is your Mac's WebKit, not iOS's.
- `pointer` and `hover` media queries answer as a phone's do, because the app rewrites them in the page's styles and in `matchMedia`. Stylesheets from another site can't be read, and still see a Mac. Touch events are simulated, one finger at a time, and are not trusted events.
- The Device Posture and Viewport Segments APIs are absent. On the phone they are off by default.
- The four most recent tabs keep running. Older ones sleep to save memory and reload when you return, losing unsaved form text.
- Pages stop dead at the top and bottom instead of bouncing.
- The Mac's engine has no safe areas, so on an iPhone 13 held sideways the app rewrites `env(safe-area-inset-*)` in the page's styles. Stylesheets from another site can't be read, and keep 0.
- The iPhone 13's landscape sizes were measured with several tabs open. With one tab, Safari may leave the page a little taller.
- The second window in Split is a placeholder.
- The keyboard is a drawing of iOS's, in English. Its layouts, sizes and motion were measured on Apple's simulators. The microphone is only for show, suggestions come from the Mac's dictionary, and nothing is corrected for you.
- How much of the page stays visible above the keyboard (`visualViewport.height`) was measured on Apple's simulators for the Duo closed upright and open sideways. The other positions follow the same rule.
- Safari's bar on the open Duo was measured in landscape. Its portrait and scrolled-down versions may differ in detail, and the bookmarks button is only for show.

## Test

`xcrun swift test` checks the viewports, touch mapping on both phones, address handling, and the app end to end. It briefly opens windows behind your others.

## License

[MIT](LICENSE). The hinge geometry is adapted from [Doan Labs' Duo](https://github.com/doan-labs/duo) (also MIT, see `vendor/`).

The phone models belong to Apple and are not covered by this license. They are not in this repository; `scripts/prepare-model.py` downloads them from Apple to your Mac. A built app contains them, so share the source rather than the app.

The app icon is drawn in `scripts/AppIcon.svg`; run `scripts/make-icon` after changing it.
