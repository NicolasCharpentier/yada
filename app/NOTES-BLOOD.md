# Notes on Blood (v0.0.23)

What to know before writing Blood here. Everything was run on an M4 Mac, unless marked "not tried".

## For designers: what is possible

`pkg/ui` alone falls short for an overlay: two-color gradients, 8 Metal materials **without a value per
rectangle**, no gradient or shadow on letters. **The canvas** (`src/canvas.blood`) lifts these limits: your
MSL, your parameters, on every frame.

| You want | Use | Cost |
|---|---|---|
| Liquid matter, glow, caustics, noise | a `CANVAS` shader, `t.layer` | low |
| Droplets that merge | `merge(d1, d2, k)` on distances | low |
| Glass that refracts **what the theme drew** | `t.layer_on_background`, read `background` | one copy of the area per call; one or two per frame |
| Letters with gradient, shadow, engraving, glow | `Ink` | one quad per line or word |
| Letters of metal or water, that melt | `t.text_with` and the distance to the outline | same |
| Dissolving or bending the whole panel | `t.group` … `t.finish_group_with` | one texture the size of the group, 4 levels at most |
| Scale, rotation, offset | `t.transform` | none |
| Spring | `yada.curves.spring(age, period, damped)` | none |

**Budget.** Stay under 4 ms of GPU per frame (8.3 ms are available at 120 Hz). A theme's shaders are compiled
at launch and when the theme changes (`yt_prepare`), not at the first droplet.

**Impossible or not done**
- Reading the pixels **of other apps** under the panel: no true refraction of the desktop (it would take the
  screen recording permission). `background` only holds what the theme drew.
- Blurring the desktop: given up, not tried on screen. It would take an `NSVisualEffectView` under Blood's
  Metal view, following the shape and the fade of the panel on every frame.
- `pkg/ui`'s `frost` only blurs the Blood interface under an `overlay: true` node. Not tried.
- Light beyond white (HDR), image textures: absent from the canvas.

### A shader

`src/themes/<id>/<id>.metal`, without any `#include`:

```metal
// p: 0-1 half size, 2 opacity
CANVAS(panel) {
    float2 c = in.pos - in.size * 0.5;                      // points; y goes down
    float d = continuous_rect(c, float2(p[0], p[1]), 20.0, 4.0);
    d += 2.0 * g.level * sin(c.x * 0.1 + g.time * 4.0);     // the voice ripples the edge
    float3 rgb = mix(float3(0.9, 0.1, 0.15), float3(0.35, 0.0, 0.05), in.uv.y);
    return color(rgb + grain(in.position.xy), edge(d, g)) * p[2];
}
```

```blood
let r = yada.canvas.Rect { x: 200.0, y: 300.0, l: 344.0, h: 80.0 }   // l: width
t.layer("mytheme.panel", r.margin(24.0), [172.0, 40.0, 1.0])         // margin: room for the halo
```

- `g`: `time, level, dark, phase, age, opening, editing, sending, finalizing, target`, plus `window` and
  `scale`. `g.dark` is continuous: use it in a `mix`, never in an `if`.
- Toolbox in `src/canvas.metal`: `color, on, edge, round_rect, continuous_rect, merge, rotate, noise,
  fractal_noise, grain, to_linear, to_srgb, text_at`.
- **Premultiplied output.** Finish with `color(rgb, a)` and multiply *everything* by the opacity. Forgetting
  it gives light edges.
- **Colors are encoded sRGB**, as in a color picker, and blended in that space. To add light, go through
  `to_linear` then `to_srgb`.
- Add `grain(in.position.xy)` to slow gradients, or bands show up in the dark.
- **Magenta checkerboard**: missing or failing shader. The compiler's message is on stderr.
- All the `.metal` files of a theme are compiled together, in alphabetical order; two themes share no name.
- 256 parameters at most per layer; the rest is ignored.

### Text

```blood
let gold = yada.canvas.Ink {
    top: yada.canvas.hex(0xFFF1C9)
    bottom: yada.canvas.hex(0xE0A43A)
    shadow: yada.canvas.Shadow { color: yada.canvas.hex(0x000000, 0.45), dy: 1.0, blur: 1.0 }
    shadow2: yada.canvas.Shadow { color: yada.canvas.hex(0xFFB030, 0.5), blur: 4.0 }
}
t.text("Bonjour", x, baseline, typeface, gold)
t.text("Bonjour", x, baseline, typeface, yada.canvas.Ink { revealed: 0.6, ..gold })
```

`y` is the **baseline**. The mask is computed on the CPU once per (text, typeface), then cached: draw **word
by word** rather than redoing a long changing line. Shadows reach 14 pt at most. For text that slides slowly,
`text_with(…, net: false)`, or it moves by whole pixels.

In a text shader, `tex.sample(linzero, in.uvtex)` returns: `.r` coverage, `.g` 1 pt blur, `.b` 4 pt blur, `.a`
distance to the outline (0.5 at the edge, 1 to 3 pt inside). Enough for a bevel and a rim.

### Staging traps

- The place of words (`Word.x`, `Word.line`) is measured in **bold**, on the wider of the raw and the final
  word: a validated word does not move. A much narrower `regular` leaves blanks: keep the widths close.
- The window is as large as the screen, captures are 768 × 432: place everything from `e.l`, `e.h`,
  `e.bottom_margin`, never hard-coded.
- Date things with `e.from(e.edited_at)` and `e.age()`. `from` is **negative** when the step has not happened.
- To switch to an error: `e.in_error(duration)`, from 0 to 1.
- **Nothing animated after the paste.** macOS leaves the keyboard to the panel as long as it is on screen:
  Cmd+V waits for its withdrawal. The whole sending animation must fit before `Cadence.sending`.
- `NSKernAttributeName` at 0 **disables** kerning: the canvas only sets it if the letter spacing is not zero.
- `zones()` must return the shape **of the moment**, or the mouse goes through or catches beside it.
- `e.target` is `.None` without a text field: plan for sending without a destination.
- The permissions screen stops moving after 1.5 s, otherwise 18% of CPU for a still panel. A theme that
  wants it alive sets `animated_permissions: true` in its `Cadence`.
- Blood widgets (`interface`) are drawn **under** the canvas, unless the theme calls `t.interface(r)` at the
  wanted place in the stack.

### A gesture that does not jump

- **Dates, not hidden state.** Editing and finalizing get interrupted: read `e.edit_eased`, `edit_spring`,
  `edit_held`, `finish_eased`, which stack entries and exits (`toggles`, `finishes`). Starting from
  `edited_at` alone would make a quick resume jump.
- **What leaves is still drawn**: `e.leaving` (words corrected or removed) and `e.messages` fade by their
  `presence(t)`. Draw `leaving` and `words` with the same function.
- **Text snaps to pixels only when still**: `net: yada.words.pose(x, y)`, and `yada.words.half(x)` for the
  place of a fixed text. Snapped while moving, it advances in notches.
- **A fixed-size array for a shader** (droplets, circles): fade out the old one before taking its place.
- **One gesture per syllable**: `e.onsets` dates each sudden rise of the mic (at least 3 s of memory).
- **A spring's speed is not a measure of the gesture**: it climbs in 4 ms on a long path.

## The language

`blood check` gives good messages: read them in full. Signatures: `blood map --sig 'std.f32*'`;
documentation: `blood show --docs std.text.trim`.

| Trap | Write |
|---|---|
| No named arguments for ordinary parameters | position, defaults at the end: `hex(0xFFFFFF, 0.5)` |
| `provide { A; B }` refused | `provide { A, B } { … }` |
| `needs` propagates | add it along the whole call chain; after `->`, before `fails` |
| Drawing inside `draw` of `Runner.next` | impossible (no `needs`): the canvas is filled before `r.next` |
| Borrow that escapes (`view_escapes`) | `.clone()`; for a returned slice, `s[a..b].clone()` |
| Modifying an argument | `mut` on both sides: `fn f(mut t: Canvas)` and `f(mut t)` |
| `priv` field | forbids the literal outside the namespace, even `T {}` |
| `@test fn` | `test "sentence" { assert … }` in a `*_tests.blood` file |
| `let x = f() else { … }` | only with a pattern: `let .Some(x) = f() else { return }` |
| `f64.total_cmp` | absent: compare with `<` |
| `Vec.remove(0)` | can fail: `drop_front(1)` |
| Index of a `str` | in **bytes**; snap with `floor_char_boundary` |
| Multi-line string | `"""`, text on the next line, indentation removed |
| Interpolation | `"$name ${e.phase}"`; an enum prints as `Phase.Editing` |
| `loop` is a keyword | another name |

Modified copy of a value: `Ink { opacity: 0.5, ..base }`.

Testing patterns: `if x is .Some(v) { … }`, `if e.phase is .Listening | .Dictation { … }`. With `!`, use
parentheses: `!(e.phase is .Idle)`.

### FFI

```blood
pub extern service Native {                      // main thread only
    fn read(mut o: [f32], ms: u32) -> i64 = "ym_mic_read"
}
```

```c
int64_t ym_mic_read(float *o, size_t n, uint32_t ms);     // a slice = pointer then length
```

- A `str` passes directly as `[u8]`; it is not zero-terminated.
- Output buffer: `let o: Vec<f32> = Vec.filled<f32>(n, 0.0)` then `mut o.items.slice_mut(0, n)`.
- `pub shareable extern service` to call from several threads.
- Prefixes allowed in `package.blood`: `yt_`, `yp_`, `ys_`, `ym_`, `yr_`. Any other refuses to link.
- No symbolic link in the package, `build/` included: Blood refuses to load.
- Objective-C with ARC. Do not name a function `pipe`, `read`…: conflict with `unistd.h`.

### Threads

The engine lives in a `fork`. It talks to the interface through the bridge, which drops into the channel
**and wakes the loop**; a `try_send` alone would wait for the next frame. On the C side, `yp_event` plays the
same role. When a channel closes, `recv` fails with `std.sync.ChannelClosed`.

## `pkg/ui` and macOS

- **`OverlayHud`, not `FloatingPanel`**: truly transparent, above everything, never the key window. Its
  `origin` is in **AppKit** coordinates (from the bottom of the screen), hence `Screen.y_appkit`.
- `pkg/ui` puts the app in the Dock at the first window; `yp_accessory` takes it out.
- **The window is born in `Runner.next`.** The handle is null on the first turn, then the loop sleeps until
  something wakes it: that is why `app.blood` wakes itself until then.
- **Keyboard**: `yp_keyboard` sets the panel's `allowsKey` to true, then `makeKeyWindow`. Blood reads keys from
  the app's queue, so a test must use `postEvent:`, not `sendEvent:`.
- **With the screen locked, no window can take the keyboard.** It is not a bug of the app.
- **Dead keys and IME**: Blood only composes in its own fields. `yp_keyboard` enables it through
  `blood_ui_set_ime_cursor`.
- The shortcut goes through Carbon in `shortcut.m`, to choose the combination.
- **A local event monitor sees no key**: `sendEvent:` calls them, and Blood bypasses it for a panel's keys. To
  read a combination, `shortcut.m` replaces `nextEventMatchingMask:…` and filters the queue itself.
- Menu bar icon: nothing in Blood (issue #169), hence `native/menu.m`.
- Blood reads some options itself (`--headless-render`, `--headless-daemon`): do not reuse these names.
- The canvas hooks into `blood_mac_set_post_pass`. It is not a stable public API: it is the first place to look
  if Blood changes version. The other dependencies on the insides of `pkg/ui`: `allowsKey`,
  `blood_ui_set_ime_cursor`, `blood_ui_watch_fd`, `blood_ui_rearm_fd` and `blood_mac_nswindow`.

## Smoothness

**One frame per refresh, drawn for the time it will be displayed** (`native/cadence.m`).

- **Do not let `Shell.frame()` set the pace.** It restarts the loop at once: only `nextDrawable` slows it
  down, three frames pile up and the time read on wakeup trembles. The screen does get 60 frames per second,
  but each one shows a badly placed instant.
- `cadence_wait` waits for the `CADisplayLink` of the window's screen and returns the target time. That time is
  `t` everywhere; it never goes back. When idle, the clock stops.
- **Any `Shell` message (`fd`, `at`, `every`) presents a frame**, even with the overlay hidden. So the wakeup
  pipe goes through `yt_stay_awake`, which wakes the loop without a message.
- **A window that was just shown drops its first 2 to 4 frames** (60 to 130 ms). The animation stays on its
  first frame, still empty, until the screen has shown it (`yt_surfaced`).
- On withdrawal, the last 2 or 3 queued frames are lost: the end of the sending, almost gone. Waiting for them
  would delay the paste by as much; left as is.
- Typefaces and fixed texts are prepared by painting eight scenes blank (at launch and when the theme changes).

Measured on screen, 5K at 60 Hz, M4, 20 s of demo: Gallium misses 0% of its frames, with 0 ms of jerk at the
95th percentile. Overlay hidden: 0 frame in 2 s.

## `transcribe.cpp`

- **Any other GPU work is expensive**: a latency is only measured with the GPU free.
- Static linking, Metal embedded in the library: no file to ship with the app.
- A model handle serves one thread at a time, except to cancel.
- **ggml's shaders compile from their source at the first use of the GPU**: 4 to 7 s the first time, 20 to
  60 ms later. macOS keeps the result per bundle identifier, so `--transcribe` and the installed app do not
  share a cache. A process already running does not see what another one adds: the preparation happens in the
  app itself.
- It starts at launch, once the interface is ready: earlier, it delayed the opening of the app by 4 to 6 s.
  `YADA_NO_PREWARM=1` skips it, to compare.
- **The weights are not preloaded**: mapped in memory (`mmap`), they open in 0.1 s, or 1 to 2 s when out of the
  disk cache. Keeping them would cost 3 GB on a 16 GB Mac.
- `ym_mic_start` returns -1 without permission and asks for nothing: the request belongs to the permissions
  screen, never to the engine.

From the shortcut to the first text, in the signed bundle, on `tests/audio/two-sentences-stop.wav` (which
starts with a silence): about 1.2 s with everything cached. To replay: `scripts/bundle-trial.sh`.

## Known limit: dictating within 5 s of a very first launch

After a build, macOS recompiles the engine's shaders (4 to 5 s, in the background). Meanwhile the loop can stay
silent for 100 to 300 ms at the start of a dictation. The trial's log dates each silence over 100 ms. Exact
cause unknown. With the shaders cached, the loop stays under 125 ms.
