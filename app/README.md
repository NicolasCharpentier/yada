# The Yada app

Written in [Blood](https://github.com/anomalyco/blood) **v0.0.23** (pre-alpha). Identifier `dev.yada.app`,
shortcut Option+Space by default, data in `~/Library/Application Support/yada/`, log in `~/Library/Logs/yada.log`.

- Dictate from another app of this Mac, or simulate a dictation: [OUTLET.md](OUTLET.md).
- Traps of the language, drawing, performance: [NOTES-BLOOD.md](NOTES-BLOOD.md).
- What only a human can check: [MANUAL-TEST.md](MANUAL-TEST.md).

## Running and installing

```sh
cd app                              # or ./install.sh / ./run-app.sh from the root
./install.sh                        # builds, signs, installs to /Applications/Yada.app and launches
./run-app.sh                        # dev: builds, signs, replaces the running instance, launches build/Yada.app
./run-app.sh --shortcut cmd+shift+e # options go to the app; this one lasts until it quits
YADA_NO_LAUNCH=1 ./run-app.sh       # builds and signs, stops and launches nothing
```

The first build takes about 30 s for `transcribe.cpp`; later ones about 3 s. Permissions follow the
identifier and the "Yada Dev" certificate (`scripts/setup-signing.sh`, called automatically by `install.sh`),
so they survive rebuilds and updates. When launched from Spotlight, Finder or Open at login, Yada redirects
its own log to `~/Library/Logs/yada.log` (`native/bridge.m`). The app icon (`resources/AppIcon.icns`) is
regenerated with `scripts/make-icon.sh`.

### Install Blood

```sh
git clone --depth 1 --branch v0.0.23 https://github.com/anomalyco/blood.git
less blood/tools/install/install.sh   # installs into ~/.blood; do not let it touch your shell
export PATH="$HOME/.blood/bin:$PATH"  # run-app.sh does it by itself
```

`package.blood` pins `toolchain: "0.0.23"`, and `package.lock` the commits of `pkg/ui`.

## Working

All these commands start from `app/`, with Blood in the `PATH`.

| What | Command |
|---|---|
| Check types | `blood check` |
| Build | `blood build -o build/yada` |
| Test | `blood test` |
| Capture one state | `./build/yada --capture --theme gallium --state editing --output captures` |
| Capture a whole theme, light and dark | `./build/yada --capture --theme gallium` |
| Look for animation jumps (numbers) | `./build/yada --capture --numbers --state all,proofs` |
| Look for animation jumps (pixels) | `./build/yada --capture --continuity --light --theme gallium --state corrections` |
| Film (frames from 1 s) | `… --state sending --at 1 --frames 30 --interval 0.033` |
| **Showcase**: every window of a theme, live | `./build/yada --showcase` (or `../showcase.sh`, which builds first) |
| Showcase as one image, no window | `./build/yada --showcase --output showcase.png` |
| Contact sheet | `COLS=4 WIDTH=420 python3 scripts/contact-sheet.py sheet.png captures/*.png` |
| Checks in a real window | `./build/yada --checks` |
| **Film the first launch**, light and dark, macOS and the download simulated | `scripts/film.sh` (→ `build/films/`; needs ffmpeg) |
| Smoothness, without a window | `scripts/smoothness.sh` |
| Smoothness on screen | `scripts/smoothness.sh --screen` |
| Transcribe a WAV | `./build/yada --transcribe tests/audio/two-sentences-stop.wav` |
| Download the missing models without a window | `./build/yada --fetch-models` |
| Model download, against a local server that misbehaves | `src/engine/trials/run.sh` |
| Outlet, end to end, on a WAV | `node scripts/outlet-trial.mjs` |
| Dictation, end to end, in the signed bundle, nothing displayed | `scripts/bundle-trial.sh` |
| Caret, paste, menu, permissions and shortcut capture, simulated | `src/system/trials/run.sh` |

- **`proofs`** stands for the scenes where gestures interrupt each other (a burst of corrections, resuming
  right after editing, an early cancellation…). Each one can be captured by name.
- **`blood test` checks the animations** (`src/core/continuity_tests.blood`): no jump of place (1.5 pt) or
  opacity (12%) at 60 and 120 frames/s, and the same frame whatever the rate. It does not compile the
  shaders: `--capture` does, and returns 1 if one fails or if a state is missing.
- `--states` lists the states; `--transparent` removes the fake desktop.
- `--demo` plays every state in the real window; `--fake` is the real app with a fake engine and a fake
  system: nothing is listened to or pasted.
- `--reload` recompiles a shader as soon as its `.metal` is saved. From `app/`, the binary in `build/`
  reads `src/` directly.
- `YADA_GPU=1` prints the GPU time of each frame, with the phase and its age.
- `--checks` returns 0 (all proven), 1 (failure) or 2 (screen locked: keyboard not verifiable). It takes
  the keyboard for a second and a half; its text stays in our app.

## Architecture

```
 shortcut, menu, permissions ──┐                      ┌─> system: copy, paste, history
 (native/*.m)                  │                      │
 engine (its own thread) ──────┼─> session.blood ─────┼─> engine: start, stop, cancel
 (channel + wakeup pipe)       │   (pure, tested)     │
 keys, mouse (Blood) ──────────┘        │             └─> panel: take or give back the keyboard
                                        v
                          State ─> theme ─> Canvas ─> native/canvas.m (Metal) ─> window or PNG
```

- **A single loop** (`src/app.blood`), on the main thread. Nothing blocks there.
- **`Session` is pure**: it receives dated events and returns `Order`s. Every behavior (Enter, Escape,
  resuming, pasting on impact) is tested there without a window.
- **A theme is a function of `State`**: same state, same frame. No hidden memory in a theme; springs are
  computed from the dates in `State`. That is what makes captures faithful.
- **The canvas** bypasses `pkg/ui` for drawing: a list of operations, replayed in Metal after Blood's
  render. The window covers the screen, but only the drawn area costs anything.
- An `OverlayHud` window, transparent and without focus. The same panel gets the keyboard for editing,
  without activating the app. The mouse goes through everywhere outside `Zones.panel`.

### Loading

The engine's shaders are prepared at launch; the models load at the first shortcut and unload after
5 minutes. The log dates each step (mic, shaders, models, first text), without any dictated text. Nothing
waits in silence:

- a model file is missing: its download starts with the app and goes on when the setup page is closed. It
  resumes after a cut or a quit, and waits for the network or disk space by itself. Revision, size and
  SHA-256 are pinned in `src/engine/download.blood`; until the check, the file is called `.part`;
- over 0.25 s: "Chargement… tu peux déjà parler", until the preview is ready;
- preview ready: dictation works, without waiting for the final model;
- 5 s without sound from the mic, or 15 s without a preview: an error says so, and goes away if everything
  ends up arriving;
- voice heard (0.12 s): the panel opens, so the first word finds it ready;
- dictation stopped and final model still missing after 8 s: the preview's text is enough;
- Escape cancels during a load or an error. It is then a global shortcut, given back right after.

## Where things are

| Folder | Content |
|---|---|
| `src/core/` | `session` (behaviors), `state` (what a theme sees), `words` (layout), `contracts`, `scenes` (capture states) |
| `src/engine/` | mic, preview, segments, speculation, end words, numbers; `native/{engine.c,mic.m}` |
| `src/outlet/` | the dictation offered to other apps; `native/outlet.m` |
| `src/system/` | menu, permissions, caret, paste, history; `native/{menu,permissions,insertion,caret}.m` |
| `src/themes/` | one folder per theme: `gallium` and `reflet` (Gallium with a recording light and a laser shot), both in the showcase, and `base`, the minimal example |
| `src/canvas.*`, `native/canvas.m` | the drawing engine |

Each dictation has a number: a late reply from the engine to a cancelled dictation is ignored.
A new `.m` file must be declared in `package.blood`.

## Showcase

`src/showcase.blood`. ← → changes theme, ↑ ↓ or the wheel scrolls, Space replays everything, N toggles light
and dark, Escape closes. A saved shader recompiles without closing it; Blood code needs a relaunch. A theme
listed in `selectable()` appears there by itself. Each scene is placed by `Canvas.framing`, which gives it its
own coordinates: the theme believes it draws on a small screen.

## Settings

“Settings…” in the menu, then ↑ ↓ to move, ← → or Enter to change, ⌫ to put the default shortcut back, Escape
to close; a click does the same. The shortcut, the microphone, the theme, the appearance (like macOS, light, dark),
opening at login, and how long dictations are kept (30 days, forever, not at all). Choices take effect at once and are
kept in `settings.json`, in the data folder (`src/core/preferences.blood`); an empty value means "the default".

- **Open at login** is not in that file: macOS holds it (`SMAppService`, `native/life.m`), and the user can change
  it in System Settings.
- **History**: old dictations are deleted at launch, at each dictation, and when the settings close; not at each
  arrow, which may pass over "Not kept". Then nothing is written, and the menu keeps the texts of the session.
- **Speech models** and **Uninstall Yada** unfold (`State.Fold`): explanations, then buttons, the first of which only
  folds back. Models cannot be chosen, on purpose.
- **Uninstalling** (`native/life.m`): a small shell helper waits for Yada to quit, then deletes what `belongings`
  lists, resets the permissions, and moves the app to the Trash when installed in `/Applications` (or removes it
  otherwise). Anything new that Yada writes elsewhere goes in that list. It refuses to run outside a `.app`.

End words ("stop", "valide") still exist in the engine, off and undocumented for users: `EndRule.words`.

Closed, the window leaves the way its theme wants (`leave`, for `Cadence.settings_out` seconds): Gallium's drop
swallows it, Reflet's light burns it away. The keyboard and the clicks go back to the other app at once, and a
dictation does not wait for it.

Behavior and drawing are apart: `Session` fills `State.settings` (lines, values or options), and a theme only draws
that and says where things are (`settings_zones`). To add a setting: a field in `Preferences`, a line in `Session.show_settings` and what it does in `Session.choose`, an `Order` that `app.blood`
carries out. Themes have nothing to change.

- A shortcut is stored by the place of its key ("ctrl+alt+k2"), so it survives a change of keyboard layout. On
  the command line, letters work too: `--shortcut ctrl+alt+d`.
- While a combination is typed, the current shortcut is withdrawn, and the new one is set when the keys are
  released (`native/shortcut.m`).
- Refused: keys that write (no Cmd, Ctrl or Option), and Cmd+A, C, V, X, Z, S, Q, W (`src/core/shortcut.blood`).
- macOS does not say that another app uses a combination. If that app takes the keyboard, the window says so.
- What the window has to say (a refused shortcut, a lost keyboard) takes the place of the value. No legend.
- "Auto (…)" follows macOS and says what that gives now: "Auto (sombre)", "Auto (AirPods)".
- For the microphone, it follows the default microphone of macOS. A chosen one is kept by its permanent identifier: while
  it is unplugged Yada uses the default one, and comes back to it by itself, even in the middle of a dictation
  (`native/mic.m`). The outlet uses it too.
- A line with options shows only the chosen one, between two arrows, and goes around.
- The theme is chosen by its icon, without a name (`Line.icons`, `Theme.icon`): the
  others are a surprise. It also shows under the panel, and changes at once — including the menu bar icon
  (Gallium's organic drop, grey at rest and bright while listening; Reflet's grey recording light, turning red
  while listening).

## Writing a theme

```blood
pub fn layout() -> yada.contracts.Layout                        // typefaces, column, line spacing
pub fn cadence() -> yada.contracts.Cadence                      // durations of sending, copying…
pub fn draw(e: yada.state.State, mut t: yada.canvas.Canvas)     // the overlay, every state
pub fn zones(e: yada.state.State) -> yada.contracts.Zones       // what catches the mouse
pub fn draw_permissions(e, mut t)                               // setup page
pub fn permissions_zones(e) -> yada.contracts.PermissionsZones
pub fn draw_settings(e, mut t)                                  // the settings window
pub fn settings_zones(e) -> yada.contracts.SettingsZones        // what can be clicked in it
pub fn icon(x, y, size, k, time, night, mut t)                  // what stands for it in the settings
pub fn leave(u, group, card, x, y, …, mut t)                    // how the settings close, `u` seconds in
pub fn interface(e, mut v: ui.View<yada.Msg>)                   // Blood widgets, optional
```

Copy `src/themes/base/` (200 lines and one shader) to `src/themes/<id>/`, then add one line per function in
`registry.blood`. `--theme`, the captures and the tests see it by themselves; the showcase does if
it is in `selectable()`. To have its animations checked for jumps, add what matters in its shaders to
`magnitudes()` in `src/core/continuity.blood`. `src/core/drawing.blood` provides the dictation and the
editing field ready to use; nothing forces you to.

## Measuring

Quiet machine, screen unlocked, nothing else on the GPU.

`scripts/smoothness.sh --screen` plays the demo and records when each frame reaches the screen, without
taking the keyboard. Target: 95% of the intervals under 1.2 periods, less than 1% of missed frames, no frame
when idle. Returns 0 (met) or 1 (missed, or screen off or locked: the report says so). Without `--screen`,
only the computation of the frames is measured.

- `DURATION=8` shortens it; `YADA_SMOOTHNESS_DETAIL=1` lists the late frames; `YADA_SMOOTHNESS_CSV=f.csv`
  keeps everything, to be read with `python3 scripts/smoothness-csv.py f.csv`.
- `YADA_SMOOTHNESS=1` reports on each dictation in the normal app.

A GPU spike belongs to the theme only if it comes back at the same instant of the same phase, every time.

Not measured: a 120 Hz screen, and a dictation from the microphone in the app itself.
