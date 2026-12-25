# Hermes Agent on Void Linux (multi-arch) — image used by the hermes-void chart.
#
# There is no official multi-arch Void image on Docker Hub (voidlinux/voidlinux
# is amd64 only), so the image is built from the official ROOTFS tarballs
# (aarch64 and x86_64). scripts/prepare-rootfs.sh downloads them and repacks
# them without /proc, /sys, /dev and /run: the container runtime provides those
# at run time anyway, and some builders refuse to chown them.
#
# Every downloaded binary is version-pinned and sha256-verified, per
# architecture. What lands in the image is a build profile: BAKE_DEPS (is Hermes
# itself inside the image, or installed onto the volume by the chart's init
# container) and TOOLBOX (operator tooling on top of the runtime).
#
# Build for one architecture with --platform linux/arm64 or linux/amd64; the
# ROOTFS in the build context is named void-<TARGETARCH>-ROOTFS.tar.gz.

ARG TARGETARCH=arm64

FROM scratch

ARG TARGETARCH

# Build profiles.
#
# BAKE_DEPS=false (default) — the image is the runtime only: Void + python3 + uv
# + git + kubectl/helm. The chart's `prepare` initContainer clones Hermes onto the
# volume and runs `uv sync` + `hermes pm install` there, so the image stays small
# and the dependency store matches the node that runs the pod.
# BAKE_DEPS=true — checkout, PM stores and the Webapp build are baked into the
# image (the multi-GB image) for clusters whose pods have no egress.
#
# TOOLBOX=full adds the operator toolbox (cloud CLIs, IaC, k8s utilities) on top
# of the runtime; TOOLBOX=slim (default) keeps kubectl and helm only.
ARG BAKE_DEPS=false
ARG TOOLBOX=slim

# Repacked ROOTFS, named by build platform (arm64 | amd64).
ADD void-${TARGETARCH}-ROOTFS.tar.gz /

# The ROOTFS that just landed must match the architecture being built. Without
# this the image silently ships the wrong binaries whenever TARGETARCH falls
# back to its default (that is how the linux/amd64 manifest once ended up with
# the aarch64 rootfs): the loader only exists for its own architecture.
RUN set -eux; \
    case "${TARGETARCH}" in \
      amd64) test -e /lib/ld-linux-x86-64.so.2 ;; \
      arm64) test -e /lib/ld-linux-aarch64.so.1 ;; \
      *) echo "unsupported TARGETARCH=${TARGETARCH}" >&2; exit 1 ;; \
    esac

ENV PATH=/opt/hermes/bin:/opt/data/hermes/.venv/bin:/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
    LANG=C.UTF-8 \
    PYTHONUNBUFFERED=1 \
    PYTHONDONTWRITEBYTECODE=1 \
    UV_PROJECT_ENVIRONMENT=/opt/data/hermes/.venv \
    UV_PYTHON=/usr/bin/python3 \
    UV_CACHE_DIR=/opt/uv-cache

# base-devel and the -devel headers stay: a few locked dependencies
# (ruamel.yaml.clib, pynacl) still compile from source on arm64.
# The ROOTFS snapshot in live/current is old (2025-02-02) while xbps and its
# libraries in the repos are current: updating only xbps leaves a transaction
# that breaks the installed util-linux, so the whole base is upgraded first.
RUN xbps-install -Syu xbps && \
    xbps-install -Syu && \
    xbps-install -Sy \
        base-devel \
        python3 python3-pip python3-devel uv \
        bash sudo git curl wget ca-certificates openssh rsync \
        unzip zip xz less file which procps-ng psmisc lsof \
        jq yq ripgrep fd sqlite tzdata tini \
        libffi-devel openssl-devel sqlite-devel libxml2-devel libxslt-devel libyaml-devel \
        libX11 libxcb libXau libXdmcp libXext libXrender libXi libXtst libxkbcommon && \
    rm -rf /var/cache/xbps

# Operator toolbox: the shell/CLI inventory a Hermes agent uses on the machine it
# runs in (editors, secrets, snapshots, cloud and k8s utilities). Optional — it
# is the bulk of the non-Hermes layers, and the gateway runs fine without it.
RUN if [ "${TOOLBOX}" = "full" ]; then \
      xbps-install -Sy \
        vim nano tmux tree strace tcpdump netcat socat iproute2 bind-utils \
        whois mtr iperf3 htop ncdu dust parallel \
        fzf bat delta jless httpie gnupg age sops restic skopeo k9s kustomize doctl \
      && rm -rf /var/cache/xbps; \
    fi

# The X11 client libraries are not for a desktop session: `hermes pm install`
# ships cua-driver and chromium, and both refuse to start without libX11.so.6
# (cua-driver: "error while loading shared libraries: libX11.so.6"). Keeping the
# libraries in the image means the PM-installed tools survive a pod restart.
#
# Upstream binaries Void does not package. Per-arch URLs use ${TARGETARCH};
# the pinned checksums for both architectures live in the case block below.
ARG KUBECTL_VERSION=v1.37.3
ARG HELM_VERSION=v4.3.2
ARG TERRAFORM_VERSION=1.17.2
ARG PACKER_VERSION=1.16.3

RUN set -eux; \
    case "${TARGETARCH}" in \
      arm64) \
        kubectl_sha=da160b41491cc5c5e575d78bb665810fb900f70fad666d834094b24ec56d304f; \
        helm_sha=df31cb61680ef728f82c770e5280dd565617bee6b039d37e85c677288be4bbb0; \
        terraform_sha=858e08c181a76b6b223e8c767a8e983922eebe2d062db949a2de66ce040c368c; \
        packer_sha=47f27ba2f2b313fc259e549d6bf9512b8f2a10fda9fdf4abd6aff8f267e7a032;; \
      amd64) \
        kubectl_sha=9a1b55af2795b25dd288dbef62387db9b5530087ab918d28c6ad067f2e3cb07c; \
        helm_sha=d1c0278d46beab79582d7e50f5b3dc206944ba8e577cde618513fd07daa53983; \
        terraform_sha=e6f16b2f0b137ee5729caa8c4e79a3bae4ee261acd198a1fcfa8584a6296605b; \
        packer_sha=9d625866a239583652e6ea210234abfd6416a27459cd482e5a03a845b9726d6c;; \
      *) echo "unsupported TARGETARCH=${TARGETARCH}" >&2; exit 1;; \
    esac; \
    cd /tmp; \
    curl -fsSL --retry 3 -o kubectl "https://dl.k8s.io/release/${KUBECTL_VERSION}/bin/linux/${TARGETARCH}/kubectl"; \
    echo "${kubectl_sha}  kubectl" | sha256sum -c -; \
    install -m 0755 kubectl /usr/local/bin/kubectl; \
    curl -fsSL --retry 3 -o helm.tgz "https://get.helm.sh/helm-${HELM_VERSION}-linux-${TARGETARCH}.tar.gz"; \
    echo "${helm_sha}  helm.tgz" | sha256sum -c -; \
    tar -xzf helm.tgz; \
    install -m 0755 "linux-${TARGETARCH}/helm" /usr/local/bin/helm; \
    rm -rf /tmp/kubectl /tmp/helm.tgz "/tmp/linux-${TARGETARCH}"; \
    if [ "${TOOLBOX}" = "full" ]; then \
      cd /tmp; \
      curl -fsSL --retry 3 -o terraform.zip "https://releases.hashicorp.com/terraform/${TERRAFORM_VERSION}/terraform_${TERRAFORM_VERSION}_linux_${TARGETARCH}.zip"; \
      echo "${terraform_sha}  terraform.zip" | sha256sum -c -; \
      unzip -q terraform.zip -d /usr/local/bin terraform; \
      curl -fsSL --retry 3 -o packer.zip "https://releases.hashicorp.com/packer/${PACKER_VERSION}/packer_${PACKER_VERSION}_linux_${TARGETARCH}.zip"; \
      echo "${packer_sha}  packer.zip" | sha256sum -c -; \
      unzip -q packer.zip -d /usr/local/bin packer; \
      chmod 0755 /usr/local/bin/terraform /usr/local/bin/packer; \
      rm -f /tmp/terraform.zip /tmp/packer.zip; \
    fi

# Headless browsers. Neither is packaged by Void and both ship glibc binaries
# (they need only libc/libm/libgcc_s, all present above):
#   lightpanda — Zig browser, a cheap CDP server and a fast single-page renderer
#   obscura    — Rust stealth headless, the one that walks through WAFs
# They are runtime *tools*, not Python deps: the chart's prepare step does not
# install them, so a slim image without them ships no browser at all.
ARG LIGHTPANDA_VERSION=1.0.9
ARG OBSCURA_VERSION=v0.2.9

RUN set -eux; \
    case "${TARGETARCH}" in \
      arm64) \
        lp_asset=lightpanda-aarch64-linux; \
        lp_sha=af6c0a208abc64420b9d328e7eda5cf5da8e46d61862a74a4358b2368859a6b5; \
        obs_asset=obscura-aarch64-linux-stealth.tar.gz; \
        obs_sha=9095f97a6d6c6dfed88a95bc8ee2eb91d2a7d002dbe9f25d64d511a7cc7657ea;; \
      amd64) \
        lp_asset=lightpanda-x86_64-linux; \
        lp_sha=539417b087307056f3291b0792bfc4e50bec3cb408415b1fbc9af8ad66d58b06; \
        obs_asset=obscura-x86_64-linux-stealth.tar.gz; \
        obs_sha=4404ed0ca6f96152a1f57aae2dc3dd41e138da16ac5182d03cdec97a2de28d2f;; \
      *) echo "unsupported TARGETARCH=${TARGETARCH}" >&2; exit 1;; \
    esac; \
    cd /tmp; \
    curl -fsSL --retry 3 -o lightpanda \
      "https://github.com/lightpanda-io/browser/releases/download/${LIGHTPANDA_VERSION}/${lp_asset}"; \
    echo "${lp_sha}  lightpanda" | sha256sum -c -; \
    install -m 0755 lightpanda /usr/local/bin/lightpanda; \
    curl -fsSL --retry 3 -o obscura.tgz \
      "https://github.com/h4ckf0r0day/obscura/releases/download/${OBSCURA_VERSION}/${obs_asset}"; \
    echo "${obs_sha}  obscura.tgz" | sha256sum -c -; \
    mkdir -p /tmp/obscura-src; \
    tar -xzf obscura.tgz -C /tmp/obscura-src; \
    install -m 0755 /tmp/obscura-src/obscura /usr/local/bin/obscura; \
    install -m 0755 /tmp/obscura-src/obscura-worker /usr/local/bin/obscura-worker; \
    rm -rf /tmp/lightpanda /tmp/obscura.tgz /tmp/obscura-src; \
    ls -l /usr/local/bin/lightpanda /usr/local/bin/obscura /usr/local/bin/obscura-worker

# Skills shipped with the image. Every architecture carries them: the chart's
# prepare init container copies this directory into each profile's skills
# volume, so an install starts with these skills and never has to fetch them.
COPY skills/ /opt/hermes/skills-seed/
RUN set -eux; \
    test -d /opt/hermes/skills-seed; \
    find /opt/hermes/skills-seed -name SKILL.md | sort; \
    test -n "$(find /opt/hermes/skills-seed -name SKILL.md)"

# Hermes itself, when BAKE_DEPS=true (baked profile). With the default
# BAKE_DEPS=false the chart's init container does exactly this on the volume:
# `git clone` the pinned ref, `uv sync`, `hermes pm install`, and builds the
# Webapp with the PM-managed node. What follows only runs in the baked build.
#
# Pinned uv sync against the repo's uv.lock. Plain pip cannot
# build this graph — browser-harness pins pillow==12.3.0 while the project
# overrides it to 13.0.0 through [tool.uv] override-dependencies.
# The package refuses to build a wheel or sdist on purpose (setup.py guard:
# "Building wheels or sdists for hermes-agent is not supported"), so the venv is
# linked to the source tree — the editable install is the only supported layout
# inside an image.
# Extras are opt-in only (the [all] profile dropped them in favour of lazy
# installs), so everything the running gateway needs is baked in here:
#   firecrawl  — web search/extract against a self-hosted Firecrawl API
#   messaging  — aiohttp (the api_server platform) + python-telegram-bot
#   uvloop     — libuv event loop
#   mcp        — MCP client SDK: lightpanda/obscura expose MCP servers, and the
#                 gateway connects them as plain MCP servers from `mcp_servers`
# Without `messaging` the gateway boots and then logs "API Server: aiohttp not
# installed", no adapter starts and the readiness probe never passes.
#
# The PM closure (pm install) is baked here, while the checkout still sits on the
# runtime path (/opt/data/hermes/src) so the install key matches: the tool
# closure (ffmpeg, node, pnpm, ripgrep, chromium, cua-driver) and the isolated
# venv for the `web` extra the HTTP stack (webapp, API) needs. They land in two
# different stores
# on HERMES_HOME — the tool closure in `tools/` (1.5 GB), the venv in
# `installs/<key>/` (325 MB) — so both are moved out and seeded. Without it a pod start built that
# environment itself — a download and a compile in the middle of boot, in whatever
# architecture the pod happened to run. `--extra` alone does not install the tool
# closure and then refuses to sync ("tools not on PATH before venv sync"), so
# `--tools-only` runs first. The tree is parked in /opt/hermes/seed-installs and
# the init container copies it onto an empty volume.
#
# Hermes comes from the upstream git repository instead of a source snapshot:
# the tree keeps its .git, so the install reports `Install method: git` and
# `hermes update` runs inside the pod. The build happens on the path the volume
# uses at run time (/opt/data/hermes) — the editable link and the venv shebangs
# are absolute, so they must match; the finished tree is parked in
# /opt/hermes/seed and the chart's initContainer copies it onto an empty volume.
ARG HERMES_REPO=https://github.com/NousResearch/hermes-agent.git
ARG HERMES_REF=v1.0.6
RUN set -eux; \
    if [ "${BAKE_DEPS}" = "true" ]; then \
    mkdir -p /opt/data/hermes; \
    git clone --depth 1 --branch "${HERMES_REF}" "${HERMES_REPO}" /opt/data/hermes/src; \
    cd /opt/data/hermes/src; \
    uv sync --frozen --no-dev --link-mode=copy --extra firecrawl --extra messaging --extra uvloop --extra mcp --extra stt-whisper; \
    rm -rf /opt/uv-cache; \
    HERMES_HOME=/opt/data PATH=/opt/data/hermes/.venv/bin:${PATH} hermes pm install --tools-only; \
    HERMES_HOME=/opt/data PATH=/opt/data/hermes/.venv/bin:${PATH} hermes pm install --extra web --extra mcp --extra stt-whisper --extra edge-tts; \
    mkdir -p /opt/hermes; \
    mv /opt/data/hermes /opt/hermes/seed; \
    uname -m > /opt/hermes/seed/ARCH; \
    mv /opt/data/installs /opt/hermes/seed-installs; \
    uname -m > /opt/hermes/seed-installs/ARCH; \
    mv /opt/data/tools /opt/hermes/seed-tools; \
    uname -m > /opt/hermes/seed-tools/ARCH; \
    rm -rf /opt/data; \
    fi; \
    mkdir -p /opt/data /opt/hermes/bin

# Webapp renderer (the gateway's browser workspace) compiled into the image so
# the pod serves it as-is: at run time nothing may need node or pnpm. Without
# this layer the renderer is rebuilt from source on first start, and Hermes only
# treats a build as current when it was made by its own PM-managed node — a
# distro node does not count, so the build would always be attempted.
#
# `hermes dashboard` (the standalone SPA) is deprecated upstream and replaces
# nothing here: this chart serves the Webapp on the gateway's own listener. Node
# 26.12.1 and pnpm 12.15.0 are the exact pins from the checkout's pm/lock.json
# (the renderer refuses node < 26; Void ships 24). Both, the node_modules tree
# and the build workspace are deleted in the same layer: they exist only during
# the build.
ARG NODE_VERSION=26.12.1
ARG PNPM_VERSION=12.15.0
RUN set -eux; \
    test -d /opt/hermes/seed/src || exit 0; \
    case "${TARGETARCH}" in \
      arm64) node_sha=42aa04922591ee5d4dbc7740d452621acf28508239daa512f5ee8c47ee224fdb; node_arch=linux-arm64;; \
      amd64) node_sha=6170b2d474e1c626f43cff3adc118df9fe3b573258a4fc3d850c8dbc6b079bbd; node_arch=linux-x64;; \
      *) echo "unsupported TARGETARCH=${TARGETARCH}" >&2; exit 1;; \
    esac; \
    cd /tmp; \
    curl -fsSL --retry 3 -o node.tar.xz "https://nodejs.org/dist/v${NODE_VERSION}/node-v${NODE_VERSION}-${node_arch}.tar.xz"; \
    echo "${node_sha}  node.tar.xz" | sha256sum -c -; \
    mkdir -p /opt/node; \
    tar -xJf node.tar.xz -C /opt/node --strip-components=1; \
    rm -f node.tar.xz; \
    export PATH=/opt/node/bin:${PATH}; \
    npm install -g --prefix /opt/node "pnpm@${PNPM_VERSION}"; \
    cd /opt/hermes/seed/src; \
    node apps/desktop/scripts/build-webapp.mjs >/tmp/webapp.log 2>&1 || { tail -30 /tmp/webapp.log; exit 1; }; \
    test -s apps/desktop/dist-webapp/index.html; \
    rm -rf /tmp/webapp.log /opt/node /opt/hermes/seed/src/.build \
        /opt/hermes/seed/src/node_modules /opt/hermes/seed/src/web/node_modules \
        /opt/hermes/seed/src/ui-tui/node_modules /opt/hermes/seed/src/apps/*/node_modules \
        /root/.local/share/pnpm /root/.cache /root/.npm;

# Whisper weights for the free voice loop (local STT on the chained mode). The
# model is fetched once here into /opt/hermes/seed-hf, which the init container
# copies to <data>/.cache/huggingface: without it the first spoken sentence in
# the app would stall on a Hugging Face Hub download inside the pod. A slim
# image has no seed and downloads on the first transcription instead.
#
# `small` (461 MB) and not `base`: base turns Portuguese into gibberish — "Oi,
# tudo bem? Como vai?" came back as "oito da bem, cor vai" — while small
# transcribes it verbatim. Bump to `medium` only if the node has the CPU to
# spare; the model loads in RAM per process.
ARG WHISPER_MODEL=small
RUN set -eux; \
    test -d /opt/hermes/seed/src || exit 0; \
    mkdir -p /opt/hermes/seed-hf; \
    HF_HOME=/opt/hermes/seed-hf /opt/hermes/seed/.venv/bin/python -c \
      "from faster_whisper import WhisperModel; WhisperModel('${WHISPER_MODEL}')"; \
    du -sh /opt/hermes/seed-hf;

COPY entrypoint.sh /usr/local/bin/hermes-entrypoint
COPY hermes-run.sh /usr/local/bin/hermes-run
COPY hermes-transcribe.sh /usr/local/bin/hermes-transcribe
RUN chmod 0755 /usr/local/bin/hermes-entrypoint /usr/local/bin/hermes-run \
        /usr/local/bin/hermes-transcribe && mkdir -p /opt/data

ARG AWSCLI_VERSION=2.44.2
RUN set -eux; \
    if [ "${TOOLBOX}" != "full" ]; then exit 0; fi; \
    cd /tmp; \
    case "${TARGETARCH}" in \
      arm64) aws_arch=aarch64; aws_sha=cdd0573ef9b806a0509739f8bf4a500c6b754bfcebe72e3fe96c504e4634d56e;; \
      amd64) aws_arch=x86_64; aws_sha=42d4fca8d3bbab5de734bab00318ddda03d61a7f7dac6dfda7b683b704c1001d;; \
      *) echo "unsupported TARGETARCH=${TARGETARCH}" >&2; exit 1;; \
    esac; \
    curl -fsSL --retry 3 -o awscli.zip "https://awscli.amazonaws.com/awscli-exe-linux-${aws_arch}-${AWSCLI_VERSION}.zip"; \
    echo "${aws_sha}  awscli.zip" | sha256sum -c -; \
    unzip -q awscli.zip; \
    ./aws/install --install-dir /opt/aws-cli --bin-dir /usr/local/bin; \
    rm -rf awscli.zip aws

# Python-based CLIs get their own venv on a uv-managed Python 3.12 (the system
# Python is 3.14 and azure-cli does not support it). UV_PYTHON_INSTALL_DIR is
# overridden only for the build: at runtime uv must keep its default so it
# resolves into the user's HOME (on the volume), not the container layer.
ARG AZURE_CLI_VERSION=2.94.1
ARG OCI_CLI_VERSION=3.99.0
RUN set -eux; \
    if [ "${TOOLBOX}" != "full" ]; then exit 0; fi; \
    UV_PYTHON=3.12 UV_PYTHON_INSTALL_DIR=/opt/uv-python uv venv --python 3.12 /opt/azure-cli; \
    uv pip install --python /opt/azure-cli/bin/python --no-cache "azure-cli==${AZURE_CLI_VERSION}"; \
    ln -sf /opt/azure-cli/bin/az /usr/local/bin/az; \
    UV_PYTHON=3.12 UV_PYTHON_INSTALL_DIR=/opt/uv-python uv venv --python 3.12 /opt/oci-cli; \
    uv pip install --python /opt/oci-cli/bin/python --no-cache "oci-cli==${OCI_CLI_VERSION}"; \
    ln -sf /opt/oci-cli/bin/oci /usr/local/bin/oci; \
    rm -rf /opt/uv-cache /root/.cache/uv

ENV HERMES_HOME=/opt/data \
    HERMES_WRITE_SAFE_ROOT=/opt/data \
    HERMES_PYTHON=/opt/data/hermes/.venv/bin/python \
    HERMES_WEBAPP_DIST=/opt/data/hermes/src/apps/desktop/dist-webapp

WORKDIR /opt/hermes
VOLUME ["/opt/data"]
EXPOSE 8642

ENTRYPOINT ["/usr/local/bin/hermes-entrypoint"]
CMD ["gateway", "run"]
