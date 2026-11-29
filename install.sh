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
VIDEOS_METADATA_DIR="${PRODUCT_HOME}/metadata/videos"
TIMESCALEDB_METADATA_DIR="${PRODUCT_HOME}/metadata/pgdata"
RECORDINGS_METADATA_DIR="${PRODUCT_HOME}/metadata/recordings"
SNAPSHOTS_METADATA_DIR="${PRODUCT_HOME}/metadata/snapshots"

if command -v sudo >/dev/null 2>&1; then
    SUDO="sudo -E"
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
#   local   on this box: a stock Ollama with the model, and the language model service in front
#           of it (compose.local-model.yaml in the acumen-ls image). The search text and the
#           pictures stay here; the model takes up to about 8 GB of GPU memory while in use.
#   remote  a language model service elsewhere, at LS_LANGUAGE_MODEL_URL (https://...), with the
#           token LS_LANGUAGE_MODEL_TOKEN that it gave this box, and LS_LANGUAGE_MODEL_CA, a
#           certificate file to trust when no public authority signed the service's. The search
#           text and the pictures of the results go there; no GPU memory is needed for it here.
#   none    no language model: search by look only.
# When it is not set, the installer asks, offering what is installed now (local for a new
# installation); with no terminal to ask on, it keeps what is installed now. The compose.yaml
# the last run wrote holds the choice and the address; the token and the certificate are kept
# in $PRODUCT_HOME/secrets/ls, readable by the LLM service only.
LS_SECRETS_DIR="$PRODUCT_HOME/secrets/ls"
LS_TOKEN_FILE="$LS_SECRETS_DIR/language-model-token"
LS_CA_FILE="$LS_SECRETS_DIR/language-model-ca.pem"
LS_LOCAL_URL=http://127.0.0.1:8771/mcp
# The user the LLM service runs as (acumen-ls Dockerfile).
LS_UID=10001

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

LM_INSTALLED=
LM_INSTALLED_URL=
if [ "$LS_INSTALLED" = yes ]; then
    LM_INSTALLED_URL=$(installed_value ACUMEN_LS_LM_URL)
    if grep -qx '  language-model:' "$PRODUCT_HOME/compose.yaml" 2>/dev/null; then
        LM_INSTALLED=local
    elif [ -n "$LM_INSTALLED_URL" ]; then
        LM_INSTALLED=remote
    elif [ "$(installed_value ACUMEN_LS_OLLAMA_SERVE)" = on ]; then
        # An older LLM service, which ran Ollama in its own container.
        LM_INSTALLED=local
    else
        LM_INSTALLED=none
    fi
fi

if [ "$INSTALL_LS" = yes ]; then
    LM_OFFERED=${LM_INSTALLED:-local}
    if [ -n "$LS_LANGUAGE_MODEL" ]; then
        LS_LANGUAGE_MODEL=$(printf '%s' "$LS_LANGUAGE_MODEL" | tr '[:upper:]' '[:lower:]')
        case "$LS_LANGUAGE_MODEL" in
            local|remote|none) ;;
            *) echo "LS_LANGUAGE_MODEL must be local, remote or none, not '${LS_LANGUAGE_MODEL}'." >&2; exit 1 ;;
        esac
    elif ( : </dev/tty ) 2>/dev/null; then
        printf '%s\n' \
            "The LLM service's language model reads plain-language searches and checks results:" \
            "  local   on this box. The search text and the pictures stay here; it takes up to" \
            "          8 GB of GPU memory while in use, and about 9 GB to download (Ollama, the model)." \
            "  remote  a language model service elsewhere: its address and the token it gave this" \
            "          box. The search text and the pictures of the results go there." \
            "  none    none: the Review page searches by how objects look only." >/dev/tty
        LS_LANGUAGE_MODEL=
        while [ -z "$LS_LANGUAGE_MODEL" ]; do
            ask "Language model: local, remote or none? [${LM_OFFERED}] "
            LS_LANGUAGE_MODEL=$(printf '%s' "${ASKED:-$LM_OFFERED}" | tr '[:upper:]' '[:lower:]')
            case "$LS_LANGUAGE_MODEL" in
                local|remote|none) ;;
                *) LS_LANGUAGE_MODEL=; echo "Please answer local, remote or none." >/dev/tty ;;
            esac
        done
    else
        LS_LANGUAGE_MODEL=$LM_OFFERED
        echo "LS_LANGUAGE_MODEL is not set and there is no terminal to ask on: language model ${LS_LANGUAGE_MODEL}."
    fi
fi

if [ "$INSTALL_LS" = yes ] && [ "$LS_LANGUAGE_MODEL" = remote ]; then
    if [ "$LM_INSTALLED" = remote ]; then
        LM_OFFERED_URL=$LM_INSTALLED_URL
    else
        LM_OFFERED_URL=
    fi
    if [ -z "$LS_LANGUAGE_MODEL_URL" ] && ( : </dev/tty ) 2>/dev/null; then
        while [ -z "$LS_LANGUAGE_MODEL_URL" ]; do
            ask "Address of the language model service, https://<host>:<port>/mcp${LM_OFFERED_URL:+ [$LM_OFFERED_URL]}: "
            LS_LANGUAGE_MODEL_URL=${ASKED:-$LM_OFFERED_URL}
        done
    fi
    LS_LANGUAGE_MODEL_URL=${LS_LANGUAGE_MODEL_URL:-$LM_OFFERED_URL}
    case "$LS_LANGUAGE_MODEL_URL" in
        https://?*) ;;
        "") echo "A remote language model needs LS_LANGUAGE_MODEL_URL, the address of its service." >&2; exit 1 ;;
        *) echo "LS_LANGUAGE_MODEL_URL must start with https:// (the token and the pictures cross the network), not '${LS_LANGUAGE_MODEL_URL}'." >&2; exit 1 ;;
    esac
    if [ -z "$LS_LANGUAGE_MODEL_TOKEN" ] && ( : </dev/tty ) 2>/dev/null; then
        if [ -s "$LS_TOKEN_FILE" ]; then
            ask "The token the language model service gave this box [Enter keeps the installed one]: " hidden
        else
            ASKED=
            while [ -z "$ASKED" ]; do
                ask "The token the language model service gave this box: " hidden
            done
        fi
        LS_LANGUAGE_MODEL_TOKEN=$ASKED
    fi
    if [ -z "$LS_LANGUAGE_MODEL_TOKEN" ] && [ ! -s "$LS_TOKEN_FILE" ]; then
        echo "A remote language model needs LS_LANGUAGE_MODEL_TOKEN, the token its service gave this box." >&2
        exit 1
    fi
    if [ -z "${LS_LANGUAGE_MODEL_CA+set}" ] && ( : </dev/tty ) 2>/dev/null; then
        if [ -s "$LS_CA_FILE" ]; then
            ask "A certificate file to trust for the service (PEM) [Enter keeps the installed one; none removes it]: "
        else
            ask "A certificate file to trust for the service (PEM), when no public authority signed its own [Enter: none]: "
        fi
        [ -n "$ASKED" ] && LS_LANGUAGE_MODEL_CA=$ASKED
    fi
    # "none" removes the one installed.
    [ "$LS_LANGUAGE_MODEL_CA" = none ] && LS_LANGUAGE_MODEL_CA=-
    if [ -n "$LS_LANGUAGE_MODEL_CA" ] && [ "$LS_LANGUAGE_MODEL_CA" != - ] && [ ! -r "$LS_LANGUAGE_MODEL_CA" ]; then
        echo "LS_LANGUAGE_MODEL_CA names no file that can be read: '${LS_LANGUAGE_MODEL_CA}'." >&2
        exit 1
    fi
fi

$SUDO mkdir -p "$VIDEOS_METADATA_DIR" "$TIMESCALEDB_METADATA_DIR" \
   "$MODELS_DIR" "$LOG_DIR" "$RECORDINGS_METADATA_DIR" "$SNAPSHOTS_METADATA_DIR"
$SUDO chown -R 1000 "$TIMESCALEDB_METADATA_DIR"
# Everything but secrets/, which only its service may read.
$SUDO find "$PRODUCT_HOME" -path "$PRODUCT_HOME/secrets" -prune -o -exec chmod 777 {} +

# The token and the certificate of a remote language model; no other choice keeps them.
if [ "$INSTALL_LS" = yes ] && [ "$LS_LANGUAGE_MODEL" = remote ]; then
    $SUDO mkdir -p "$LS_SECRETS_DIR"
    $SUDO chmod 755 "$PRODUCT_HOME/secrets"
    $SUDO chown "$LS_UID" "$LS_SECRETS_DIR"
    $SUDO chmod 700 "$LS_SECRETS_DIR"
    if [ -n "$LS_LANGUAGE_MODEL_TOKEN" ]; then
        printf '%s\n' "$LS_LANGUAGE_MODEL_TOKEN" | $SUDO tee "$LS_TOKEN_FILE" >/dev/null
    fi
    if [ "$LS_LANGUAGE_MODEL_CA" = - ]; then
        $SUDO rm -f "$LS_CA_FILE"
    elif [ -n "$LS_LANGUAGE_MODEL_CA" ]; then
        $SUDO cp "$LS_LANGUAGE_MODEL_CA" "$LS_CA_FILE"
    fi
    for SECRET in "$LS_TOKEN_FILE" "$LS_CA_FILE"; do
        if [ -e "$SECRET" ]; then
            $SUDO chown "$LS_UID" "$SECRET"
            $SUDO chmod 600 "$SECRET"
        fi
    done
else
    $SUDO rm -f "$LS_TOKEN_FILE" "$LS_CA_FILE"
fi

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
    # Where the LLM service sends its model calls (LS_LM_URL in its compose.yaml).
    if ! $SUDO docker run --rm --entrypoint=cat $LS_IMAGE /opt/aicuda/acumen-ls/compose.local-model.yaml > "$LS_LOCAL_YAML" 2>/dev/null; then
        # An older image, whose LLM service runs Ollama itself (LS_OLLAMA_SERVE).
        echo "This acumen-ls image runs its language model itself: LS_LANGUAGE_MODEL does not apply to it."
        LS_LANGUAGE_MODEL=
    elif [ "$LS_LANGUAGE_MODEL" = local ]; then
        COMPOSE_FILES="$COMPOSE_FILES -f $LS_LOCAL_YAML"
        export LS_LM_URL="$LS_LOCAL_URL"
    elif [ "$LS_LANGUAGE_MODEL" = remote ]; then
        export LS_LM_URL="$LS_LANGUAGE_MODEL_URL"
    else
        export LS_LM_URL=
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
#                          Its language model service (LS_LM_URL): it asks it again on each
#                          call, so the service may start later or be elsewhere.
#              language-model, ollama (a local language model): nothing from the others. The
#                          language model service asks Ollama again on each call.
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
if [ "$START_CONTAINERS" = yes ]; then
    $SUDO $COMPOSE down --remove-orphans
    echo "Start containers..."
    $SUDO $COMPOSE up -d
else
    echo "Wrote ${PRODUCT_HOME}/compose.yaml and started no container (START_CONTAINERS=no). To start them:"
    echo "  cd ${PRODUCT_HOME} && ${SUDO:+$SUDO }$COMPOSE down --remove-orphans && ${SUDO:+$SUDO }$COMPOSE up -d"
fi

# A local language model: the model, pulled into Ollama's volume, of the build the search was
# evaluated with. A pull that fails leaves the rest running: natural-language search reads no
# text until the model is there. With the containers not started, the command to pull it later.
image_env() {
    $SUDO docker image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$LS_IMAGE" | sed -n "s/^$1=//p"
}
if [ "$INSTALL_LS" = yes ] && [ "$LS_LANGUAGE_MODEL" = local ]; then
    LM_MODEL=$(image_env ACUMEN_LM_MODEL)
    LM_DIGEST=$(image_env ACUMEN_LM_MODEL_DIGEST)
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
# A remote language model: whether its service answers (the LLM service's health in the
# service list of acumen-ms says whether it takes the token and has the model).
if [ "$INSTALL_LS" = yes ] && [ "$LS_LANGUAGE_MODEL" = remote ] && command -v curl >/dev/null 2>&1; then
    if [ -s "$LS_CA_FILE" ]; then
        set -- --cacert "$LS_CA_FILE"
    else
        set --
    fi
    if ! $SUDO curl -fsS --max-time 10 "$@" "${LS_LANGUAGE_MODEL_URL%/mcp}/health" >/dev/null; then
        echo "Warning: the language model service at ${LS_LANGUAGE_MODEL_URL} does not answer from this box." >&2
    fi
fi
