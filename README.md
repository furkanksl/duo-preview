# Duo Preview

An iPhone Duo on your Mac for testing websites. It folds Apple's own 3D model, and the page stays live on the glass at every angle: tap it, scroll it and type into it while the phone is half open.

It is a small native app (SceneKit and WebKit). It does not use Xcode's simulator.

## Run

Needs macOS 26 or later and Xcode's command line tools.

```sh
python3 scripts/prepare-model.py   # once, downloads Apple's model
./scripts/run
```

`./scripts/build` builds without opening. The results are `dist/Duo Preview.app` and `dist/duo`.

## Use

| To | Do |
|---|---|
| Fold | Drag the hinge slider, pinch on the phone, or press ⌘1 to ⌘4 for Closed, Book, Open and Split |
| Turn it around | Drag outside the screen. Double-click the backdrop or press ⌘0 to face front |
| Rotate | ⌥⌘R |
| Scroll | Two fingers, or drag and flick like a finger |
| Type | Tap a field, then use the on-screen keys or your Mac's keyboard |
| Go somewhere | ⌘L, or tap the address on the phone. `localhost:3000` and `:3000` both work |
| Open a tab | `+` on the phone, or ⌘T. Links that open a new window get their own tab |
| See all tabs | The squares button on the phone, or ⇧⌘\. Tap a card to switch, × to close |
| Switch tabs | Swipe the address bar sideways, or ⇧⌘[ and ⇧⌘]. Swiping past the last tab opens a new one |
| Go back or forward | Swipe in from the left or right edge of the page, or use the arrows |
| Inspect | Right-click the page when the phone is flat, or use Safari's Develop menu |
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

`svh`, `lvh`, `innerHeight` and a device pixel ratio of 3 follow from these. The keyboard shrinks `visualViewport` and leaves the layout alone, as on iOS. A page without a viewport tag is laid out 980 pixels wide.

## From a terminal or an agent

`dist/duo` drives the same window, and starts the app in the background if needed.

```sh
./dist/duo open localhost:3000
./dist/duo inspect                    # elements, selectors and positions as JSON
./dist/duo tap '#email'
./dist/duo type 'me@example.com'
./dist/duo tab new localhost:3000/cart   # then: tabs, tab 1, tab close 2
./dist/duo pose book
./dist/duo screenshot phone.png       # the phone; --screen for the display, --website for the page
./dist/duo record start demo.mp4      # then: record stop
./dist/duo console                    # logs and errors from the page
```

Run `./dist/duo help` for everything. Failures print a reason and exit with a non-zero status.

## Differences from a real phone

- The engine is your Mac's WebKit, not iOS's.
- `(pointer: coarse)` and `(hover: none)` media queries report a Mac. Touch events are simulated, one finger at a time, and are not trusted events.
- The Device Posture and Viewport Segments APIs are absent. On the phone they are off by default.
- The four most recent tabs keep running. Older ones sleep to save memory and reload when you return, losing unsaved form text.
- Pages stop dead at the top and bottom instead of bouncing.
- The second window in Split is a placeholder.
- The status bar, the exact keyboard sizes and Safari's inner-display bar are drawn from reference images and may differ in detail.

## Test

`xcrun swift test` checks the viewports, touch mapping on bent glass, address handling, and the app end to end. It briefly opens windows behind your others.

The hinge geometry is adapted from [Doan Labs' Duo](https://github.com/doan-labs/duo) (MIT, see `vendor/`). The phone model belongs to Apple and is not redistributed.
