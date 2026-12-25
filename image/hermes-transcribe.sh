#!/bin/sh
# hermes-transcribe — print the transcript of an audio file with the profile's
# configured STT, i.e. the same resolver the gateway uses for voice notes.
#
#   hermes-transcribe /opt/data/attachments/voice-message-*.m4a
#
# The model, language and provider come from the profile's config.yaml
# (`stt.*`), and the dependency generation is the one PM selected for the
# install, so this works from a plain agent shell without touching the venv or
# building another one. Prints one transcript per file; exits non-zero when a
# clip could not be transcribed (the STT error goes to stderr).
set -eu

HERMES_HOME="${HERMES_HOME:-/opt/data}"
PY="${HERMES_PYTHON:-$HERMES_HOME/hermes/.venv/bin/python}"
SRC="${HERMES_SRC:-$HERMES_HOME/hermes/src}"

if [ "$#" -lt 1 ]; then
    echo "usage: hermes-transcribe <audio-file> [...]" >&2
    exit 2
fi

exec env HERMES_HOME="$HERMES_HOME" HOME="$HERMES_HOME" "$PY" -c '
import sys
from pathlib import Path

src = sys.argv[1]
sys.path.insert(0, src)
try:  # the extras (faster-whisper, edge-tts) live in the PM generation
    from pm.environments import activate_dependencies
    activate_dependencies(Path(src))
except Exception:
    pass

from speech.transcription.transcriber import transcribe_audio

status = 0
for path in sys.argv[2:]:
    result = transcribe_audio(path, None, "gateway")
    text = (result.get("transcript") or "").strip()
    if result.get("success") and text:
        print(text)
        continue
    reason = result.get("error") or "no speech detected"
    print("%s: %s" % (path, reason), file=sys.stderr)
    status = 1
sys.exit(status)
' "$SRC" "$@"
