#!/usr/bin/env sh

set -e

MS_YAML=compose.ms.yaml
AS_YAML=compose.as.yaml
SS_YAML=compose.ss.yaml
LS_YAML=compose.ls.yaml
DEPS_YAML=compose.deps.yaml

cleanup() {
    rm -f "$MS_YAML" "$AS_YAML" "$SS_YAML" "$LS_YAML" "$DEPS_YAML" compose.yaml.new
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
            "\"a white van at the gate yesterday evening\". It takes up to 11 GB of GPU memory" \
            "besides analytics, and its image is a 12 GB download." >/dev/tty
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

$SUDO mkdir -p "$VIDEOS_METADATA_DIR" "$TIMESCALEDB_METADATA_DIR" \
   "$MODELS_DIR" "$LOG_DIR" "$RECORDINGS_METADATA_DIR" "$SNAPSHOTS_METADATA_DIR"
$SUDO chown -R 1000 "$TIMESCALEDB_METADATA_DIR"
$SUDO chmod -R 777 "$PRODUCT_HOME"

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
$SUDO $COMPOSE down --remove-orphans
echo "Start containers..."
$SUDO $COMPOSE up -d
