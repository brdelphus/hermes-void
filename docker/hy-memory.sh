#!/bin/sh
# Hy-Memory recall service, as a sidecar of the gateway container.
#
# The service has no authentication, so it binds 127.0.0.1 and only shares the
# gateway's network namespace (compose `network_mode: service:hermes`): the port
# is never published. The venv is provisioned once on the data volume, so a
# restart costs nothing and the image stays small.
set -eu
DATA=/opt/data
PORT="${MEMORY_PORT:-19527}"
DATA_DIR="${MEMORY_DATA_DIR:-$DATA/.hy_memory}"
VENV="$DATA/.venvs/hy-memory"
PYTHON="${MEMORY_PYTHON:-3.12}"
PACKAGE="${MEMORY_PACKAGE:-hy-memory==2.0.17}"

mkdir -p "$DATA_DIR/logs"

cat > "$DATA/hy-memory.env" <<ENV
MEMORY_MODE=pro
MEMORY_LANGUAGE=${MEMORY_LANGUAGE:-pt}
MEMORY_DATA_DIR=$DATA_DIR
MEMORY_USER_ID=${MEMORY_USER_ID:-default}
MEMORY_AGENT_ID=${MEMORY_AGENT_ID:-hermes}
MEMORY_LLM_MODEL=${MEMORY_LLM_MODEL:-deepseek-chat}
MEMORY_LLM_BASE_URL=${MEMORY_LLM_BASE_URL:-https://api.deepseek.com}
MEMORY_LLM_TIMEOUT=${MEMORY_LLM_TIMEOUT:-180}
MEMORY_LLM_MAX_RETRIES=${MEMORY_LLM_MAX_RETRIES:-5}
MEMORY_EMBEDDER_MODEL=${MEMORY_EMBEDDER_MODEL:-bge-m3}
MEMORY_EMBEDDER_BASE_URL=${MEMORY_EMBEDDER_BASE_URL:-http://ollama:11434/v1}
MEMORY_EMBEDDER_API_KEY=${MEMORY_EMBEDDER_API_KEY:-ollama}
MEMORY_EMBEDDING_DIMS=${MEMORY_EMBEDDING_DIMS:-1024}
MEMORY_EMBEDDER_TIMEOUT=${MEMORY_EMBEDDER_TIMEOUT:-60}
MEMORY_VECTOR_STORE=chroma
MEMORY_COLLECTION_NAME=${MEMORY_COLLECTION_NAME:-agent_memories}
ENV

if [ ! -x "$VENV/bin/python" ]; then
    echo "hy-memory: building the venv in $VENV"
    uv venv --python "$PYTHON" "$VENV"
    uv pip install --python "$VENV/bin/python" "$PACKAGE"
fi

set -a
. "$DATA/hy-memory.env"
set +a

# hy_memory reads MEMORY_LLM_API_KEY; the credential comes from the container
# environment (the same .env the gateway uses), never from a file we write.
KEY_VAR="${MEMORY_LLM_API_KEY_ENV:-DEEPSEEK_API_KEY}"
MEMORY_LLM_API_KEY="$(printenv "$KEY_VAR" 2>/dev/null || true)"
if [ -z "${MEMORY_LLM_API_KEY:-}" ]; then
    echo "hy-memory: $KEY_VAR is empty — the recall LLM will fail" >&2
fi
export MEMORY_LLM_API_KEY

exec "$VENV/bin/python" -m hy_memory.server --host 127.0.0.1 --port "$PORT"
