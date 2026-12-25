---
name: voice-audio-ops
description: "Use when a voice/audio attachment arrives without a transcript."
version: 1.0.0
author: Valéria
license: MIT
platforms: [linux]
metadata:
  hermes:
    tags: [voice, audio, stt, whisper, transcribe, m4a, ogg, telegram, mobile-app]
triggers:
  - "voice message"
  - "audio attachment"
  - "could not be transcribed"
  - "transcribe"
  - "áudio"
  - "mensagem de voz"
---

# Voice and audio attachments

## When to Use

A turn arrives with an audio file on disk and no transcript — the mobile app
falling back to an attachment, a forwarded `.m4a`/`.ogg`, a recording the user
dropped in the chat. Also when the user asks "can you hear audio?" or complains
a voice note came back wrong.

A **voice note** (Telegram, WhatsApp, the gateway's own `MessageType.VOICE`)
is transcribed by the gateway before the turn starts: it arrives as text and
needs nothing from you. An **audio file attachment** is never auto-transcribed
upstream (`_event_media_is_stt_input` returns False for AUDIO/DOCUMENT) — that
is the case this skill covers.

## Transcribe it

```bash
hermes-transcribe /opt/data/attachments/voice-message-*.m4a
```

`hermes-transcribe` (shipped in this image, `/usr/local/bin`) runs the same
resolver the gateway uses for voice notes: the profile's `stt.*` config, the
PM dependency generation that carries `faster-whisper`. One transcript per
file, several files accepted, exit 1 when a clip cannot be transcribed (the
reason goes to stderr).

- **Never build a venv for this.** `uv venv` + `pip install faster-whisper`
  takes ~90 s of the user's turn and lands in a scratch venv with a different
  Python than the install's — the result is a slower, worse transcript.
- `import faster_whisper` from the install venv fails with "not running from
  the install's dependency environment": that is the PM guard talking, not a
  missing package. The helper activates the generation first.
- Cold start is ~15-20 s (model load); warm calls are seconds. Say nothing
  about it until the transcript is in hand.
- Then answer the content. Quote the transcript when it looks wrong instead of
  paraphrasing it into something confident.

## When the transcript is garbage

Model size decides Portuguese quality: `base` returns "oito da bem, cor vai"
for "Oi, tudo bem? Como vai?" — `small` returns it verbatim. The chart ships
`voice.sttModel: small` and the baked image seeds those weights in
`/opt/hermes/seed-hf` (the prepare init container copies them to
`$DATA/.cache/huggingface`). Check what is actually configured before blaming
the audio:

```bash
grep -A5 '^stt:' "$HERMES_HOME/config.yaml"   # model + language hint
ls "$HERMES_HOME/.cache/huggingface/hub"      # models--Systran--faster-whisper-<model>
```

- `stt.local.language` must be set (`pt`). Unset leaves upstream's `en`, and a
  Portuguese recording comes back translated into English.
- A model that is not in the cache downloads on the first transcription: a pod
  without egress to huggingface.co fails there, not at the config.
- If the clip has no speech at all, the STT answers "no speech detected" —
  ask the user to resend rather than guessing at the content.

## Speaking back

`tts.provider: edge` (free, no key) reads replies out loud in the app's voice
mode; `edge-tts` arrives through the same PM extras as `stt-whisper`. A
`GPT-Live: the ChatGPT sign-in is unavailable` warning in the log is just the
status probe of a paid engine — `voice.voice_chat_mode: chained` does not use
it and the free loop keeps working.
