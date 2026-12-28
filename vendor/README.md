# vendor/

## transcribe-cpp-sys 0.6.0, patched

Yada runs its models with [transcribe.cpp](https://github.com/handy-computer/transcribe.cpp) (MIT). The
Rust crate `transcribe-cpp-sys` ships the C++ sources; this is a patched copy of it, compiled by
`app/scripts/build-engine.sh`.

- `transcribe-cpp-sys.patch`: the only difference with upstream (two files of
  `src/arch/voxtral_realtime/`, four of `src/arch/qwen3_asr/`, and the prefix gate in
  `src/transcribe-asr.cpp`). Everything of ours is marked `[yada]`.
- `transcribe-cpp-sys.sh`: regenerates the folder from the cargo registry, applies the patch and removes
  the ggml backends that are useless on macOS. Run it at each upgrade (change `VERSION`, check that the
  patch still applies).
- `transcribe-cpp-sys/`: the result, committed so that any checkout builds without a manual step.

The two models Yada uses today (Nemotron and Cohere) do not go through the patch. It serves the two
others below, kept for comparisons.

### Nudging the Voxtral Realtime decoder

With a short transcription delay (under 2.4 s), Voxtral Realtime can stay stuck on `[STREAMING_PAD]` while
speech goes on: after a pause, whole sentences disappear. It is neither an EOS, nor the quantization, nor
Metal, nor the KV cache.

The logits show a trap: in silence, PAD wins by 8 to 14 logits; while stuck, `[STREAMING_WORD]` is second,
2 to 5 logits behind on every syllable, without ever getting ahead. One push is enough.

The rule (`nudge_pad`): PAD winning with `[STREAMING_WORD]` second by less than 3 logits is a near miss. On
the second near miss since the last non-PAD token, and only after the first word of the stream, we emit
`[STREAMING_WORD]`. `YADA_VOXTRAL_NUDGE=0` disables it, `YADA_VOXTRAL_NUDGE=margin,n` changes the thresholds.

### Speculative decoding of Qwen3-ASR from a draft

Qwen3-ASR spends about 75% of its time in the decoding loop, one forward pass per token (~22 ms on an M4).
Yada already has a free draft of the same audio: the preview. With `spec_k_drafts > 0`, the `prefix` field
carries that draft (it is **not** a forced prefix):

- each pass proposes up to K tokens of the draft and checks them in a single forward pass;
- a proposed token is kept only if it equals the argmax; at the first difference, the argmax replaces it.
  The output is therefore the model's greedy decoding;
- the draft differs from Qwen3 in case, punctuation and words: it is followed in a normalized space and
  re-anchored after each pass. Repeated failures fall back to simple steps.

`spec_k_drafts` ≤ 0 (default -1) leaves the original path untouched. K is bounded to [2, 16]; 10 to 12 is
right on an M4. On our 25-clip corpus, total time was halved with outputs identical to greedy decoding.
A pass over several tokens does not use the same matmul kernel as a single step, so a near tie can flip.

`TRANSCRIBE_PERF_DEBUG=1` adds statistics; `TRANSCRIBE_QWEN3_SPEC_TRACE=1` logs each pass.
