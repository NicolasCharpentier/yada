# The outlet: dictating from another app

Yada lends its microphone and its transcription to the other programs of this Mac, through a WebSocket on
`127.0.0.1:9232`. Yada must be running. It listens and transcribes, nothing more: no overlay, no paste, no
history. Displaying and using the text is up to the client.

Try it with the microphone: `node scripts/outlet.mjs`. It is also the example client.
Nobody to speak (agent, automated test)? See [Testing without a microphone](#testing-without-a-microphone).

## Connecting

The address and the token are in `~/Library/Application Support/yada/outlet.json` (readable by this account
only):

```json
{ "token": "…", "url": "ws://127.0.0.1:9232" }
```

The token stays the same from one launch to the next; delete the file and relaunch Yada to get a new one. It goes with the first message of each connection. Keep the connection open between two
dictations; reopen it if it drops (Yada was relaunched).

## Asking

```json
{ "type": "start", "token": "…", "end_silence_ms": 1200, "wait_ms": 8000 }
{ "type": "stop" }
{ "type": "cancel" }
```

- `start` begins a dictation. `end_silence_ms` (1200): silence after words that ends the dictation; 0: never.
- `wait_ms` (8000): without any word, the dictation ends after this time, 2 s later if a voice or a noise
  was heard; 0: never.
- `stop`: finish now and receive `final`. `cancel`: forget everything. Closing the connection cancels.
- With continuous background sound, silence never comes: the dictation ends once the text has not moved for
  twice `end_silence_ms`.
- "stop" and "valide" are ordinary words here.

## Listening again

On the client's explicit request, add `"record": true` to `start`. By default, no file.
When the dictation reaches `final`, even without text, Yada keeps the sound in
`~/Library/Application Support/yada/outlet-audio/`, next to `outlet.json`. The WAV is dated at the end of the
dictation, in local time. 16-bit mono PCM at 16 kHz, not normalized, silences included, within the last
120 seconds of the buffer. The folder is private (700), the files are 600.
Each new recording replaces the oldest one if needed, to keep only 30, all clients together. They can be
trashed in the Finder.

No sound goes through the WebSocket. Writing happens in the background and its failure does not block the
dictation. No file for Cmd+D, a simulation, a cancellation, or a disconnection noticed before the end.

## Receiving

| Message | Meaning |
|---|---|
| `{"type":"listening","ready":true}` | Sound is coming in. `ready` false: the model is still loading, you can already speak |
| `{"type":"level","v":0.42}` | Perceived volume, 0 to 1, every 40 ms |
| `{"type":"speech"}` | A voice is heard, before the first word |
| `{"type":"text","stable":"Mets le","tentative":" dernier"}` | **All** the text right now: replace the display with `stable + tentative` |
| `{"type":"finalizing"}` | Microphone closed, the last words are being corrected |
| `{"type":"final","text":"…","duration_s":3.1}` | End. Empty `text`: nothing was said |
| `{"type":"cancelled"}` | Reply to `cancel` |
| `{"type":"error","code":"…","message":"…","end":true}` | `end` true: no dictation, or no longer; false: it goes on |

Error codes: `token` (bad token, the connection closes), `busy` (another dictation is running), `request`
(invalid message), `engine` (microphone or model; `message` can be shown as is, in French).

`stable` comes from the final model, `tentative` from the preview. At each pause, the final model rereads
the current sentence, so `stable` can still change a little. To trigger an action, wait for `final`.

One dictation at a time, Cmd+D included. During an outlet dictation, Cmd+D beeps.
No `listening` after 5 s: the microphone is not answering, send `cancel`.

## Testing without a microphone

Add `simulate` to `start`: Yada "says" this text instead of listening. Nothing else changes for the
client, which receives the same messages, in the same order, at the pace of a voice.

```json
{ "type": "start", "token": "…", "simulate": "Mets le dernier épisode de Fargo, puis baisse le son." }
```

In a terminal: `node scripts/outlet.mjs "Mets le dernier épisode de Fargo."`

- Words arrive one by one in `tentative`, without capitals or punctuation. After a punctuation mark or the
  last word, they move to `stable`, as written. `final` returns the requested text, with runs of spaces
  reduced to one.
- `end_silence_ms`, `wait_ms`, `stop` and `cancel` keep their meaning. `stop` midway returns the
  words already said.
- `"simulate": ""`: nobody speaks. An empty `final` arrives after `wait_ms`.
- `"simulate_error": "busy"`: immediate refusal, as if another dictation were running.
- `"simulate_error": "engine"`: the dictation fails (`end` true), after the text of `simulate` if there is
  one, otherwise right away, without `listening`.

No microphone, no model: the simulation works during a real dictation, Cmd+D included, without disturbing
it. Each connection has its own. A message is 4 KB at most.

What the simulation does not show: transcription errors (write them yourself in `simulate`), a `stable` that
changes afterwards, `ready` false, the real delay. Finish with a trial by voice.

## Where it is

`src/outlet/outlet.blood` (rules, pure and tested), `src/outlet/simulation.blood` (simulated dictation),
`native/outlet.m` (server, JSON), `EndRule` in `src/engine/end_words.blood` (end by silence).
`--outlet PORT` changes the port, 0 closes it. Full trial without a microphone, under a minute:
`node scripts/outlet-trial.mjs`. It also checks the fields and types of every message received: a new or
changed message goes into its `CONTRACT`.
