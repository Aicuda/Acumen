#!/usr/bin/env sh

set -e

MS_YAML=compose.ms.yaml
AS_YAML=compose.as.yaml
SS_YAML=compose.ss.yaml
LS_YAML=compose.ls.yaml
LS_LOCAL_YAML=compose.ls-local-model.yaml
DEPS_YAML=compose.deps.yaml

cleanup() {
    rm -f "$MS_YAML" "$AS_YAML" "$SS_YAML" "$LS_YAML" "$LS_LOCAL_YAML" "$DEPS_YAML" compose.yaml.new
}

trap cleanup EXIT

export PRODUCT_HOME="${PRODUCT_HOME:-/opt/aicuda/acumen}"
export PRODUCT_NAME="${PRODUCT_NAME:-acumen}"
IMAGE_TAG="${IMAGE_TAG:-latest}"
IMAGE_PREFIX="${IMAGE_PREFIX:-quay.io/aicuda}"

# Only acumen-ms has OEM images (acumen-ms-<oem>); acumen-as, acumen-ss and acumen-ls are the same for every OEM.
MS_IMAGE_TAG="${MS_IMAGE_TAG:-${IMAGE_TAG}}"
AS_IMAGE_TAG="${AS_IMAGE_TAG:-${IMAGE_TAG}}"
SS_IMAGE_TAG="${SS_IMAGE_TAG:-${IMAGE_TAG}}"
LS_IMAGE_TAG="${LS_IMAGE_TAG:-${IMAGE_TAG}}"

if [ -n "$MS_IMAGE" ]; then
    export MS_IMAGE=${MS_IMAGE}
else
    export MS_IMAGE="${IMAGE_PREFIX}/${PRODUCT_NAME}-ms${OEM:+-${OEM}}:${MS_IMAGE_TAG}"
fi
if [ -n "$AS_IMAGE" ]; then
    export AS_IMAGE=${AS_IMAGE}
else
    export AS_IMAGE="${IMAGE_PREFIX}/${PRODUCT_NAME}-as:${AS_IMAGE_TAG}"
fi
if [ -n "$SS_IMAGE" ]; then
    export SS_IMAGE=${SS_IMAGE}
else
    export SS_IMAGE="${IMAGE_PREFIX}/${PRODUCT_NAME}-ss:${SS_IMAGE_TAG}"
fi
if [ -n "$LS_IMAGE" ]; then
    export LS_IMAGE=${LS_IMAGE}
else
    export LS_IMAGE="${IMAGE_PREFIX}/${PRODUCT_NAME}-ls:${LS_IMAGE_TAG}"
fi
# acumen-ls reads the pictures acumen-as writes under ${MEDIA_ROOT}/metadata/media.
export MEDIA_ROOT="$PRODUCT_HOME"

if [ -n "$MS_HOST" ] && [ "$MS_HOST" != "127.0.0.1" ] && [ "$MS_HOST" != "host-gateway" ]; then
    export MS_HOST="$MS_HOST"
fi
if [ -n "$AS_HOST" ] && [ "$AS_HOST" != "127.0.0.1" ] && [ "$AS_HOST" != "host-gateway" ]; then
    export AS_HOST="$AS_HOST"
fi
if [ -n "$SS_HOST" ] && [ "$SS_HOST" != "127.0.0.1" ] && [ "$SS_HOST" != "host-gateway" ]; then
    export SS_HOST="$SS_HOST"
fi

if [ -n "$TIMESCALEDB_IMAGE" ]; then
    export TIMESCALEDB_IMAGE="$TIMESCALEDB_IMAGE"
fi


MODELS_DIR="${PRODUCT_HOME}/models"
LOG_DIR="${PRODUCT_HOME}/logs"
SSL_DIR="${PRODUCT_HOME}/etc/ssl"
VIDEOS_METADATA_DIR="${PRODUCT_HOME}/metadata/videos"
TIMESCALEDB_METADATA_DIR="${PRODUCT_HOME}/metadata/pgdata"
RECORDINGS_METADATA_DIR="${PRODUCT_HOME}/metadata/recordings"
SNAPSHOTS_METADATA_DIR="${PRODUCT_HOME}/metadata/snapshots"

if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo -E"

    case "$(sudo --version 2>/dev/null | head -n 1 || true)" in
        sudo-rs*)
            SUDO="sudo --preserve-env=PRODUCT_HOME,PRODUCT_NAME,MS_IMAGE,AS_IMAGE,SS_IMAGE,MS_HOST,AS_HOST,SS_HOST,TIMESCALEDB_IMAGE"
            ;;
        "Sudo version"*)
            SUDO="sudo -E"
            ;;
    esac
else
    SUDO=""
fi
if docker compose version >/dev/null 2>&1; then
    COMPOSE="docker compose"
elif command -v docker-compose >/dev/null 2>&1; then
    COMPOSE="docker-compose"
else
    echo "Docker Compose is not installed." >&2
    exit 1
fi

# The LLM service (acumen-ls) is optional. INSTALL_LS=yes or no chooses; when it is not set,
# the installer asks, offering to keep what is installed now. It asks on the terminal, not on
# the standard input: with `curl ... | sh` the standard input is this script itself. With no
# terminal to ask on (cron, CI, `ssh host 'curl ... | sh'`) it keeps what is installed now.
yes_or_no() {
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        yes|y|true|1) echo yes ;;
        no|n|false|0) echo no ;;
    esac
}

# START_CONTAINERS=no pulls the images and writes compose.yaml, but stops and starts no
# container: the running installation, if any, runs on as it is until it is started by hand.
if [ -n "$START_CONTAINERS" ]; then
    START_ANSWER=$(yes_or_no "$START_CONTAINERS")
    if [ -z "$START_ANSWER" ]; then
        echo "START_CONTAINERS must be yes or no, not '${START_CONTAINERS}'." >&2
        exit 1
    fi
    START_CONTAINERS=$START_ANSWER
else
    START_CONTAINERS=yes
fi

# Installed now: the compose.yaml the last run wrote lists its service, "assistant".
if grep -qx '  assistant:' "$PRODUCT_HOME/compose.yaml" 2>/dev/null; then
    LS_INSTALLED=yes
else
    LS_INSTALLED=no
fi

if [ -n "$INSTALL_LS" ]; then
    LS_ANSWER=$(yes_or_no "$INSTALL_LS")
    if [ -z "$LS_ANSWER" ]; then
        echo "INSTALL_LS must be yes or no, not '${INSTALL_LS}'." >&2
        exit 1
    fi
    INSTALL_LS=$LS_ANSWER
elif ( : </dev/tty ) 2>/dev/null; then
    if [ "$LS_INSTALLED" = yes ]; then
        LS_QUESTION="The LLM service (acumen-ls) is installed. Keep it? Answer no to remove it. [Y/n] "
    else
        printf '%s\n' \
            "The LLM service (acumen-ls) lets the Review page search in plain language, such as" \
            "\"a white van at the gate yesterday evening\", and by how objects look. It takes about" \
            "3 GB of GPU memory besides analytics, and its image is about a 2.5 GB download. Its" \
            "language model, chosen next, may run on this box or elsewhere." >/dev/tty
        LS_QUESTION="Install the LLM service? [y/N] "
    fi
    INSTALL_LS=
    while [ -z "$INSTALL_LS" ]; do
        printf '%s' "$LS_QUESTION" >/dev/tty
        LS_ANSWER=
        read -r LS_ANSWER </dev/tty || true
        if [ -z "$LS_ANSWER" ]; then
            INSTALL_LS=$LS_INSTALLED
        else
            INSTALL_LS=$(yes_or_no "$LS_ANSWER")
            [ -n "$INSTALL_LS" ] || echo "Please answer yes or no." >/dev/tty
        fi
    done
else
    INSTALL_LS=$LS_INSTALLED
    if [ "$LS_INSTALLED" = yes ]; then
        echo "INSTALL_LS is not set and there is no terminal to ask on: keeping the LLM service (acumen-ls)."
    else
        echo "INSTALL_LS is not set and there is no terminal to ask on: installing without the LLM service (acumen-ls)."
    fi
fi
if [ "$INSTALL_LS" = no ] && [ "$LS_INSTALLED" = yes ]; then
    echo "Removing the LLM service (acumen-ls)."
fi

# The LLM service's language model, which reads plain-language searches and checks results.
# LS_LANGUAGE_MODEL chooses:
#   ollama  an Ollama server. LS_OLLAMA_URL is its address: local (or empty) for this box, where
#           the installer runs a stock Ollama (compose.local-model.yaml in the acumen-ls image)
#           and pulls the model into it; or another machine's, http://<host>:<port> (an address
#           alone means http://<address>:11434, Ollama's port), where the site pulls the model
#           itself and the installer only checks that it is there. The search text and the
#           pictures stay on the site, but cross the network in clear to a server elsewhere over
#           http://. On this box the model takes up to about 8 GB of GPU memory while in use.
#   claude  the Claude API, with the API key LS_CLAUDE_API_KEY. The search text, the user's
#           camera names and the pictures of checked results go to Anthropic; no GPU memory is
#           needed for it here. LS_CLAUDE_MODEL names another model than the LLM service's default.
#   none    no language model: search by look only.
# local and remote, their names on 2026-11-29 and 2026-11-30, still mean ollama and claude.
# When it is not set, the installer asks, offering what is installed now (Ollama on this box for
# a new installation); with no terminal to ask on, it keeps what is installed now. The
# compose.yaml the last run wrote holds the choice, the address, the model and the API key.

# A value of the compose.yaml the last run wrote ("" when it has none).
installed_value() {
    sed -n "s/^ *$1: *[\"']\{0,1\}\([^\"']*\)[\"']\{0,1\} *\$/\1/p" "$PRODUCT_HOME/compose.yaml" 2>/dev/null | head -n 1
}

# One answer read from the terminal; with "hidden", without showing it.
ask() {
    printf '%s' "$1" >/dev/tty
    [ "$2" = hidden ] && stty -echo </dev/tty 2>/dev/null
    ASKED=
    read -r ASKED </dev/tty || true
    if [ "$2" = hidden ]; then
        stty echo </dev/tty 2>/dev/null
        printf '\n' >/dev/tty
    fi
}

# A language model choice under its name (local and remote under their new ones); empty for none of them.
language_model_choice() {
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        ollama|local) echo ollama ;;
        claude|remote) echo claude ;;
        none) echo none ;;
    esac
}

# An Ollama server's address as the LLM service takes it, http(s)://<host>:<port>, or empty for
# this box; fails for anything else. An address without http:// is on Ollama's port.
ollama_address() {
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        ""|local|"this box") return 0 ;;
        http://?*|https://?*) printf '%s' "${1%/}" ;;
        *://*|*/*|*" "*|*:) return 1 ;;
        *]) printf 'http://%s:11434' "$1" ;;
        *:*) printf 'http://%s' "$1" ;;
        *) printf 'http://%s:11434' "$1" ;;
    esac
}

LM_INSTALLED=
LM_URL_INSTALLED=
if [ "$LS_INSTALLED" = yes ]; then
    case "$(installed_value ACUMEN_LS_LANGUAGE_MODEL)" in
        ollama)
            LM_INSTALLED=ollama
            LM_URL_INSTALLED=$(installed_value ACUMEN_LS_OLLAMA_URL) ;;
        claude) LM_INSTALLED=claude ;;
        *)
            if grep -qx '  language-model:' "$PRODUCT_HOME/compose.yaml" 2>/dev/null \
                    || [ "$(installed_value ACUMEN_LS_OLLAMA_SERVE)" = on ]; then
                # An older LLM service, with Ollama behind a language model service or in its own container.
                LM_INSTALLED=ollama
            else
                LM_INSTALLED=none
            fi ;;
    esac
fi

if [ "$INSTALL_LS" = yes ]; then
    LM_OFFERED=${LM_INSTALLED:-ollama}
    if [ -n "$LS_LANGUAGE_MODEL" ]; then
        LM_CHOICE=$(language_model_choice "$LS_LANGUAGE_MODEL")
        if [ -z "$LM_CHOICE" ]; then
            echo "LS_LANGUAGE_MODEL must be ollama, claude or none, not '${LS_LANGUAGE_MODEL}'." >&2
            exit 1
        fi
        LS_LANGUAGE_MODEL=$LM_CHOICE
    elif ( : </dev/tty ) 2>/dev/null; then
        printf '%s\n' \
            "The LLM service's language model reads plain-language searches and checks results:" \
            "  ollama  an Ollama server, on this box or another machine on your network. The search" \
            "          text and the pictures stay on your network. On this box it takes up to 8 GB of" \
            "          GPU memory while in use, and about 9 GB to download (Ollama, the model)." \
            "  claude  the Claude API, with an Anthropic API key. The search text, the camera names" \
            "          and the pictures of checked results go to Anthropic." \
            "  none    none: the Review page searches by how objects look only." >/dev/tty
        LS_LANGUAGE_MODEL=
        while [ -z "$LS_LANGUAGE_MODEL" ]; do
            ask "Language model: ollama, claude or none? [${LM_OFFERED}] "
            LS_LANGUAGE_MODEL=$(language_model_choice "${ASKED:-$LM_OFFERED}")
            [ -n "$LS_LANGUAGE_MODEL" ] || echo "Please answer ollama, claude or none." >/dev/tty
        done
    else
        LS_LANGUAGE_MODEL=$LM_OFFERED
        echo "LS_LANGUAGE_MODEL is not set and there is no terminal to ask on: language model ${LS_LANGUAGE_MODEL}."
    fi
fi

# Ollama: the server's address (LM_URL, empty for this box), as given, else as installed.
LM_URL=
if [ "$INSTALL_LS" = yes ] && [ "$LS_LANGUAGE_MODEL" = ollama ]; then
    [ "$LM_INSTALLED" = ollama ] || LM_URL_INSTALLED=
    if [ "${LS_OLLAMA_URL+set}" = set ]; then
        if ! LM_URL=$(ollama_address "$LS_OLLAMA_URL"); then
            echo "LS_OLLAMA_URL must be local, for this box, or an Ollama server's address such as" \
                 "http://192.168.1.20:11434, not '${LS_OLLAMA_URL}'." >&2
            exit 1
        fi
    elif ( : </dev/tty ) 2>/dev/null; then
        while :; do
            ask "Ollama server: local for this box, or another machine's address, http://<host>:<port> [${LM_URL_INSTALLED:-local}]: "
            LM_URL=$(ollama_address "${ASKED:-$LM_URL_INSTALLED}") && break
            echo "Please answer local, or an address such as http://192.168.1.20:11434." >/dev/tty
        done
    else
        LM_URL=$LM_URL_INSTALLED
    fi
fi

# The Claude API: the key (LM_KEY) and the model, each as given, else as installed. An
# installation of 2026-11-30 kept the key in a file of its own, secrets/ls/claude-api-key.
LM_KEY=
if [ "$INSTALL_LS" = yes ] && [ "$LS_LANGUAGE_MODEL" = claude ]; then
    LM_KEY_INSTALLED=$(installed_value ACUMEN_LS_CLAUDE_API_KEY)
    if [ -z "$LM_KEY_INSTALLED" ] && [ "$LM_INSTALLED" = claude ]; then
        LM_KEY_INSTALLED=$($SUDO cat "$PRODUCT_HOME/secrets/ls/claude-api-key" 2>/dev/null || true)
    fi
    LM_KEY=$LS_CLAUDE_API_KEY
    if [ -z "$LM_KEY" ] && ( : </dev/tty ) 2>/dev/null; then
        if [ -n "$LM_KEY_INSTALLED" ]; then
            ask "Anthropic API key for the Claude API [Enter keeps the installed one]: " hidden
        else
            ASKED=
            while [ -z "$ASKED" ]; do
                ask "Anthropic API key for the Claude API: " hidden
            done
        fi
        LM_KEY=$ASKED
    fi
    LM_KEY=${LM_KEY:-$LM_KEY_INSTALLED}
    if [ -z "$LM_KEY" ]; then
        echo "The Claude API needs LS_CLAUDE_API_KEY, an Anthropic API key." >&2
        exit 1
    fi
    LS_CLAUDE_MODEL=${LS_CLAUDE_MODEL-$(installed_value ACUMEN_LS_CLAUDE_MODEL)}
    export LS_CLAUDE_MODEL
fi

$SUDO mkdir -p "$VIDEOS_METADATA_DIR" "$TIMESCALEDB_METADATA_DIR" \
   "$MODELS_DIR" "$LOG_DIR" "$SSL_DIR" "$RECORDINGS_METADATA_DIR" \
   "$SNAPSHOTS_METADATA_DIR"
$SUDO touch "$LOG_DIR/supervisord.log"

$SUDO chown -R 1000 "$TIMESCALEDB_METADATA_DIR"
# Everything but an older installation's secrets/ (below). The services may be running: a file
# they remove meanwhile (a picture written under a .part name, a recycled WAL segment) is skipped,
# any other failure stops the installation. Links are left alone, as chmod -R leaves them.
$SUDO find "$PRODUCT_HOME" -ignore_readdir_race -path "$PRODUCT_HOME/secrets" -prune \
    -o ! -type l ! -perm 0777 -exec sh -c '
        chmod 777 "$@" 2>/dev/null && exit 0
        for f; do
            chmod 777 "$f" 2>/dev/null || [ ! -e "$f" ] || chmod 777 "$f" || exit 1
        done' sh {} +

cd "$PRODUCT_HOME"

# Each product's services, from the compose.yaml its image carries.
echo "Start to pull the image ${MS_IMAGE}"
$SUDO docker pull $MS_IMAGE \
    || echo "Unable to pull the image ${MS_IMAGE}. Falling back to the local image."
$SUDO docker run --rm $MS_IMAGE cat /opt/aicuda/acumen-ms/compose.yaml > "$MS_YAML"
echo "Start to pull the image ${AS_IMAGE}"
$SUDO docker pull $AS_IMAGE \
    || echo "Unable to pull the image ${AS_IMAGE}. Falling back to the local image."
$SUDO docker run --rm --entrypoint=cat $AS_IMAGE /opt/aicuda/acumen-as/compose.yaml > "$AS_YAML"
echo "Start to pull the image ${SS_IMAGE}"
$SUDO docker pull $SS_IMAGE \
    || echo "Unable to pull the image ${SS_IMAGE}. Falling back to the local image."
$SUDO docker run --rm --entrypoint=cat $SS_IMAGE /opt/aicuda/acumen-ss/compose.yaml > "$SS_YAML"
COMPOSE_FILES="-f $MS_YAML -f $AS_YAML -f $SS_YAML"
if [ "$INSTALL_LS" = yes ]; then
    echo "Start to pull the image ${LS_IMAGE}"
    $SUDO docker pull $LS_IMAGE \
        || echo "Unable to pull the image ${LS_IMAGE}. Falling back to the local image."
    $SUDO docker run --rm --entrypoint=cat $LS_IMAGE /opt/aicuda/acumen-ls/compose.yaml > "$LS_YAML"
    # Its file names the project ("name: acumen"); the project keeps the name of the
    # PRODUCT_HOME folder, as without the LLM service.
    sed -i '/^name:/d' "$LS_YAML"
    COMPOSE_FILES="$COMPOSE_FILES -f $LS_YAML"
    # The LLM service's language model. Ollama on this box: Ollama's service, from the image's
    # compose.local-model.yaml, joins compose.yaml. Ollama on another machine, or the Claude API:
    # its address, or its key, goes to the LLM service through its compose.yaml, for an image
    # that takes them there (LS_OLLAMA_URL and LS_CLAUDE_API_KEY in that file). The image decides
    # how the LLM service reaches the model: since 2026-11-30 through its connector (LS_LM in its
    # compose.yaml); an image of 2026-11-29 through a language model service in front of Ollama
    # (LS_LM_URL), which that same file adds, and with no Claude connector; an older one runs
    # Ollama itself.
    if grep -q 'ACUMEN_LS_LANGUAGE_MODEL' "$LS_YAML"; then
        LS_CONNECTORS=yes
    else
        LS_CONNECTORS=no
    fi
    if grep -q 'LS_CLAUDE_API_KEY' "$LS_YAML"; then
        LS_TAKES_ADDRESS_AND_KEY=yes
    else
        LS_TAKES_ADDRESS_AND_KEY=no
    fi
    export LS_OLLAMA_URL= LS_CLAUDE_API_KEY=
    if [ "$LS_LANGUAGE_MODEL" = ollama ] && [ -n "$LM_URL" ]; then
        if [ "$LS_TAKES_ADDRESS_AND_KEY" = yes ]; then
            export LS_LM=ollama LS_OLLAMA_URL="$LM_URL"
        else
            echo "Warning: this acumen-ls image takes Ollama on this box only: it runs without a language model." >&2
            echo "Install a newer acumen-ls image for the Ollama server at ${LM_URL}." >&2
            LS_LANGUAGE_MODEL=none
            export LS_LM=none LS_LM_URL=
        fi
    elif [ "$LS_LANGUAGE_MODEL" = ollama ]; then
        if ! $SUDO docker run --rm --entrypoint=cat $LS_IMAGE /opt/aicuda/acumen-ls/compose.local-model.yaml > "$LS_LOCAL_YAML" 2>/dev/null; then
            echo "This acumen-ls image runs its language model itself: LS_LANGUAGE_MODEL does not apply to it."
            LS_LANGUAGE_MODEL=
        else
            COMPOSE_FILES="$COMPOSE_FILES -f $LS_LOCAL_YAML"
            if [ "$LS_CONNECTORS" = yes ]; then
                export LS_LM=ollama
            else
                export LS_LM_URL=http://127.0.0.1:8771/mcp
            fi
        fi
    elif [ "$LS_LANGUAGE_MODEL" = claude ] && [ "$LS_TAKES_ADDRESS_AND_KEY" = no ]; then
        echo "Warning: this acumen-ls image cannot take the Claude API key from compose.yaml: it runs without a language model." >&2
        echo "Install a newer acumen-ls image for LS_LANGUAGE_MODEL=claude." >&2
        LS_LANGUAGE_MODEL=none
        export LS_LM=none LS_LM_URL=
    elif [ "$LS_LANGUAGE_MODEL" = claude ]; then
        export LS_LM=claude LS_CLAUDE_API_KEY="$LM_KEY"
    else
        export LS_LM=none LS_LM_URL=
    fi
fi

# Dependencies between the products, merged last. Each image's compose.yaml names only its
# own services, so each stays runnable on its own; what one product needs from another is
# described here, and declared below where the product could not start without it:
#
#   product    service     needs
#   acumen-ms  management  timescaledb, healthy, before it starts: declared in its own file,
#                          which holds timescaledb. The LLM service, at ACUMEN_LS_URL: empty
#                          when it is not installed, which turns natural-language search off.
#   acumen-as  analytics   timescaledb, healthy, before it starts, and it restarts with it: it
#                          migrates the results schema on start. acumen-ms's license service
#                          and acumen-ss's streams: it retries until they answer.
#   acumen-ss  streaming   timescaledb, for the cameras: it retries until it answers.
#   acumen-ls  assistant   timescaledb, healthy, before it starts: it searches the results.
#                          The pictures acumen-as writes (MEDIA_ROOT, above) and the table
#                          acumen-as's migration makes: it retries until the table is there.
#                          Its language model (LS_LM): Ollama, on this box or another machine,
#                          or the Claude API, asked again on each call, so Ollama may start later.
#              ollama      (Ollama on this box): nothing from the others.
if [ "$INSTALL_LS" = yes ]; then
    LS_URL=http://127.0.0.1:8770/mcp
else
    LS_URL=
fi
cat > "$DEPS_YAML" <<EOF
services:
  management:
    environment:
      ACUMEN_LS_URL: "${LS_URL}"
  analytics:
    depends_on:
      timescaledb:
        condition: service_healthy
        restart: true
        required: true
EOF
if [ "$INSTALL_LS" = yes ]; then
    cat >> "$DEPS_YAML" <<'EOF'
  assistant:
    depends_on:
      timescaledb:
        condition: service_healthy
        required: true
EOF
fi

# Through a new file, so a merge that fails leaves the last installation's compose.yaml whole:
# the next run reads from it whether the LLM service is installed.
$SUDO $COMPOSE $COMPOSE_FILES -f "$DEPS_YAML" config > compose.yaml.new 2>/dev/null
mv compose.yaml.new compose.yaml
# An installation of 2026-11-29 or 2026-11-30 kept the LLM service's secrets in secrets/ls: the
# token and the certificate of a language model service, or the Claude API key, which is in
# compose.yaml now.
$SUDO rm -rf "$PRODUCT_HOME/secrets/ls"
$SUDO rmdir "$PRODUCT_HOME/secrets" 2>/dev/null || true
if [ "$START_CONTAINERS" = yes ]; then
    $SUDO $COMPOSE down --remove-orphans
    echo "Start containers..."
    $SUDO $COMPOSE up -d
else
    echo "Wrote ${PRODUCT_HOME}/compose.yaml and started no container (START_CONTAINERS=no). To start them:"
    echo "  cd ${PRODUCT_HOME} && ${SUDO:+$SUDO }$COMPOSE down --remove-orphans && ${SUDO:+$SUDO }$COMPOSE up -d"
fi

# Ollama on this box: the model, pulled into Ollama's volume, of the build the search was
# evaluated with. A pull that fails leaves the rest running: natural-language search reads no
# text until the model is there. With the containers not started, the command to pull it later.
image_env() {
    $SUDO docker image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$LS_IMAGE" | sed -n "s/^$1=//p"
}
if [ "$INSTALL_LS" = yes ] && [ "$LS_LANGUAGE_MODEL" = ollama ] && [ -z "$LM_URL" ]; then
    # The image names the model and its evaluated build (an image of 2026-11-29: ACUMEN_LM_*).
    LM_MODEL=$(image_env ACUMEN_LS_OLLAMA_MODEL)
    LM_DIGEST=$(image_env ACUMEN_LS_OLLAMA_MODEL_DIGEST)
    if [ -z "$LM_MODEL" ]; then
        LM_MODEL=$(image_env ACUMEN_LM_MODEL)
        LM_DIGEST=$(image_env ACUMEN_LM_MODEL_DIGEST)
    fi
    OLLAMA_CONTAINER="${PRODUCT_NAME}-ollama"
    if [ "$START_CONTAINERS" = no ]; then
        echo "Then pull the language model into Ollama (about 6 GB the first time); natural-language search reads" \
             "no text until it is there:"
        echo "  ${SUDO:+$SUDO }docker exec ${OLLAMA_CONTAINER} ollama pull ${LM_MODEL}"
    else
        for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
            $SUDO docker exec "$OLLAMA_CONTAINER" ollama list >/dev/null 2>&1 && break
            sleep 2
        done
        echo "Pulling the language model ${LM_MODEL} into Ollama (about 6 GB the first time)..."
        if $SUDO docker exec "$OLLAMA_CONTAINER" ollama pull "$LM_MODEL"; then
            LM_ID=$($SUDO docker exec "$OLLAMA_CONTAINER" ollama list | awk -v model="$LM_MODEL" '$1 == model { print $2 }')
            case "$LM_DIGEST" in
                "$LM_ID"*) ;;
                *) echo "Warning: Ollama holds another build of ${LM_MODEL} (${LM_ID}) than the one the search was" \
                        "evaluated with ($(printf '%.12s' "$LM_DIGEST")): its answers may differ." ;;
            esac
        else
            echo "Warning: the language model could not be pulled. Natural-language search reads no text until it is:" \
                 "run '$SUDO docker exec ${OLLAMA_CONTAINER} ollama pull ${LM_MODEL}'." >&2
        fi
    fi
fi
# A language model elsewhere, the Claude API or Ollama on another machine: whether it
# answers and has the model, as the LLM service itself finds out (its /health), so the key never
# appears on a command line. The installer only checks: the LLM service asks again on each call.
LS_CONTAINER="${PRODUCT_NAME}-ls"
LM_HEALTH='import json, urllib.request
part = json.load(urllib.request.urlopen("http://127.0.0.1:8770/health", timeout=5))["languageModel"]
if part["ready"]:
    print("ready", part.get("model", ""), part.get("warning", ""), sep="\t")
else:
    print(part.get("detail") or part.get("state"))'
if [ "$INSTALL_LS" = yes ] && [ "$START_CONTAINERS" = yes ] && { [ "$LS_LANGUAGE_MODEL" = claude ] \
        || { [ "$LS_LANGUAGE_MODEL" = ollama ] && [ -n "$LM_URL" ]; }; }; then
    if [ "$LS_LANGUAGE_MODEL" = claude ]; then
        LM_WHERE="the Claude API"
    else
        LM_WHERE="the Ollama server at ${LM_URL}"
    fi
    LM_STATE=
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
        LM_STATE=$($SUDO docker exec "$LS_CONTAINER" python -c "$LM_HEALTH" 2>/dev/null) && break
        sleep 2
    done
    case "$LM_STATE" in
        "") echo "Warning: the LLM service did not answer, so ${LM_WHERE} is not checked yet." >&2 ;;
        ready*)
            LM_READY_MODEL=$(printf '%s\n' "$LM_STATE" | cut -f2)
            LM_WARNING=$(printf '%s\n' "$LM_STATE" | cut -f3)
            if [ "$LS_LANGUAGE_MODEL" = claude ]; then
                echo "The Claude API takes this machine's API key; the model is ${LM_READY_MODEL}."
            else
                echo "The Ollama server at ${LM_URL} answers and has the model ${LM_READY_MODEL}."
            fi
            [ -z "$LM_WARNING" ] || echo "Warning: ${LM_WARNING}" >&2 ;;
        *) echo "Warning: ${LM_WHERE} cannot answer yet: ${LM_STATE}" >&2 ;;
    esac
fi
