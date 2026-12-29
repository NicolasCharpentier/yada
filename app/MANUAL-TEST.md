# Manual test

What only a human can prove: the microphone, Accessibility, a real key. Ten minutes, screen unlocked, in
order. Two terminals in `app/`:

```sh
./run-app.sh                        # terminal 1
tail -f ~/Library/Logs/yada.log     # terminal 2; no dictated text is written there
```

| | Do | You should see |
|---|---|---|
| 1 | Launch the app (`./install.sh`, or Spotlight → Yada) | The setup page; the Gallium icon in `/Applications` and Spotlight; the theme's icon in the menu bar |
| 1b | Without the models (quit, move `~/Library/Application Support/yada/modeles` aside, and any copy in `~/Library/Caches/yada/modeles`, relaunch) | The download starts by itself. Wi-Fi off: the page says so; on: it goes on. Quit and relaunch: it resumes. "Later" closes the page, the menu still shows the progress |
| 2 | Enter on "Allow", accept the microphone | Its ring turns into a green tick, and the metal button slides to Accessibility |
| 3 | Enter, enable Yada in System Settings | The page steps aside, then a tick within a second, without relaunching. It says "Yada is ready" and stays open |
| 3b | Still on the page: Option+Space, a sentence, Option+Space, Enter | The drop flies into the field of the page, and your sentence is there. Nothing reaches the other apps nor "Last dictations". Escape closes the page |
| 3c | Turn the microphone off for Yada in System Settings (macOS may relaunch it), then Option+Space | The page is back: "Yada can’t hear you", with a button to System Settings |
| 4 | Copy an image. Cursor in an empty TextEdit document, Option+Space, speak | The droplet appears at once. At most "Loading…" for a second or two, then your words, including those said while loading |
| 5 | Quit, relaunch and dictate within the second. During "Loading…", Escape | The overlay closes, nothing is pasted, and Escape works again in the target app |
| 6 | Option+Space, type a word with **ê** (dead key ^ then e), then Enter | The text can be edited, then lands in TextEdit. Cmd+V then pastes **your image** |
| 7 | Option+Space, a sentence ending with "stop", a pause, Option+Space, Enter | Nothing ends by itself: "stop" is in the text, which lands in TextEdit |
| 8 | Option+Space, a sentence, Option+Space, Option+Space, another sentence, Option+Space, Enter | Both sentences land together in TextEdit |
| 9 | Option+Space, a sentence, Option+Space, Escape | Nothing is pasted |
| 10 | Finder in front, Option+Space, a sentence, Option+Space, Enter | "Text copied"; Cmd+V pastes the sentence |
| 11 | Repeat 7 in your browser and in an Electron app | The text lands at the cursor |
| 12 | Open the menu, click a recent dictation | It is copied |
| 13 | Menu, "Settings…", Enter, hold Ctrl+Option+D, release | The keys show up as you hold them, then stay as the new shortcut |
| 14 | Ctrl+Option+D, a sentence, Ctrl+Option+D, Enter | The settings close, the sentence lands in the app you were in. Option+Space does nothing any more |
| 15 | Quit, relaunch, Ctrl+Option+D | It dictates: the choice was kept |
| 16 | "Settings…", Enter, Cmd+C | The reason takes the place of the shortcut; it still waits. Escape keeps the shortcut in place |
| 17 | ⌫, then Escape | Back to Option+Space |
| 18 | "Settings…", with the mouse: the arrows of "Appearance", then "Close" | The window changes at once; "Auto" goes back to the appearance of macOS, and says which. It follows if macOS changes meanwhile |
| 19 | "Settings…", ↓, then ← → with a second microphone plugged in (AirPods, headset). Escape, dictate into it | It is in the list by its name, and it is the one that listens |
| 20 | Unplug it, "Settings…", dictate; plug it back, dictate | "(unplugged)" next to its name, and the default microphone listens; then it is used again |
| 21 | "Settings…", ↓ to "Theme", → until the red light, then Option+Space and a sentence; quit and relaunch | The drop under the panel turns into the light at once, and the menu bar icon switches from the Gallium drop (grey → bright while listening) to the Reflet light (grey → red while listening). The choice survives a relaunch |
| 21b | "Settings…", Escape, and type at once in the app behind; again with the other theme; again with Option+Space right after Escape | The drop swallows the window, or the light burns it away. No key is lost. The dictation starts without waiting |
| 22 | "Settings…", "Open at login" → Yes, log out and in; then No | Yada is there after login, and in System Settings > General > Login Items. With No, it leaves the list |
| 23 | "Dictation history" → "Not kept", Escape, dictate, open the menu, quit and relaunch | The text is in the menu until Yada quits, then nowhere |
| 24 | "Speech models", Enter; then "Show in Finder" | It unfolds; the settings close and the Finder shows the folder |
| 25 | "Uninstall Yada", Enter, Enter | Nothing but the fold closing: "Cancel" is chosen first. "Uninstall" for real: the window leaves, the icon too, the data folder is removed and `/Applications/Yada.app` moves to the Trash |

Cmd+V is sent with the physical V key: right on AZERTY and QWERTY, wrong on Dvorak and Bépo.

If a step fails, `tail -60 ~/Library/Logs/yada.log` says why. A lost text can be found in the menu, under
"Last dictations".

The trials that need no permission are automatic: `blood test`, `scripts/bundle-trial.sh` (nothing shows),
`src/system/trials/run.sh` and `./build/yada --checks`. Hands off the Mac during `--checks`
(15 s): a click or a key elsewhere takes the keyboard back and makes it fail.
