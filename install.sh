#!/usr/bin/env sh
#
# Acumen Installer
#
# Installs or upgrades Acumen, or changes the settings of its LLM service.
#
# Usage:
#   sudo sh install.sh
#   curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo sh
#
#   It takes no arguments: environment variables answer its questions in advance (README, Options).
#
# Steps:
#   1. Requirements    checks what the installer needs on this machine.
#   2. Configuration   asks every question; the last one is whether to pull the images and start the
#                      containers.
#   With yes:
#   3. Directories     makes the folders of PRODUCT_HOME and, if asked for, the metadata image.
#   4. Images          pulls the images.
#   5. Settings        writes the settings and compose.yaml, and sets up the host service.
#   6. Containers      moves the database if it is in its old folder, starts the containers and checks the
#                      language model.
#   With no:
#   3. Settings        changes the settings of the LLM service; nothing is pulled or started.
#
# Files, in PRODUCT_HOME:
#   compose.yaml            the defaults of the containers' settings, written anew each time.
#   etc/ls/settings.json    overrides them for acumen-ls: the answers about the language model.
#   etc/ms/settings.json    overrides them for acumen-ms, which writes it, such as the web page's port.
#   Each folder belongs to the user of the container that writes to it (set_owners).
#
# Parts of this script:
#   Options, Output, Input, Exit, compose.yaml, Requirements, Database, Metadata image, LLM service,
#   Language model, Settings only, Installation, Main
#
# Everything is in functions and the last line calls main, so a download that breaks off runs nothing.

set -e

# ==================================================================================================
# Options: the environment variables of the README, and what follows from them
# ==================================================================================================

# The files the installer makes for itself, in its work folder (enter_work_folder).
MS_YAML=compose.ms.yaml
AS_YAML=compose.as.yaml
SS_YAML=compose.ss.yaml
LS_YAML=compose.ls.yaml
LS_LOCAL_YAML=compose.ls-local-model.yaml
DEPS_YAML=compose.deps.yaml
HOST_YAML=compose.host.yaml

load_options() {
    # Whether the acumen-ls image is chosen: without pulls, it is otherwise of the version installed.
    LS_IMAGE_GIVEN="${LS_IMAGE}${LS_IMAGE_TAG}${IMAGE_TAG}${IMAGE_PREFIX}"

    # The exported ones, and MS_HOST, AS_HOST, SS_HOST and TIMESCALEDB_IMAGE where they are set, are
    # read by the compose files of the images.
    export PRODUCT_HOME="${PRODUCT_HOME:-/opt/aicuda/acumen}"
    export PRODUCT_NAME="${PRODUCT_NAME:-acumen}"
    IMAGE_TAG="${IMAGE_TAG:-latest}"
    IMAGE_PREFIX="${IMAGE_PREFIX:-quay.io/aicuda}"

    # Only acumen-ms has OEM images (acumen-ms-<oem>); the others are the same for every OEM.
    export MS_IMAGE="${MS_IMAGE:-${IMAGE_PREFIX}/${PRODUCT_NAME}-ms${OEM:+-${OEM}}:${MS_IMAGE_TAG:-${IMAGE_TAG}}}"
    export AS_IMAGE="${AS_IMAGE:-${IMAGE_PREFIX}/${PRODUCT_NAME}-as:${AS_IMAGE_TAG:-${IMAGE_TAG}}}"
    export SS_IMAGE="${SS_IMAGE:-${IMAGE_PREFIX}/${PRODUCT_NAME}-ss:${SS_IMAGE_TAG:-${IMAGE_TAG}}}"
    export LS_IMAGE="${LS_IMAGE:-${IMAGE_PREFIX}/${PRODUCT_NAME}-ls:${LS_IMAGE_TAG:-${IMAGE_TAG}}}"
    LS_CONTAINER="${PRODUCT_NAME}-ls"
    OLLAMA_CONTAINER="${PRODUCT_NAME}-ollama"

    # acumen-ls reads the pictures acumen-as writes under ${MEDIA_ROOT}/metadata/media.
    export MEDIA_ROOT="$PRODUCT_HOME"

    MODELS_DIR="${PRODUCT_HOME}/models"
    LOG_DIR="${PRODUCT_HOME}/logs"
    SSL_DIR="${PRODUCT_HOME}/etc/ssl"
    LINK_KEY="${PRODUCT_HOME}/etc/link-signing.key"
    DATABASE_DIR="${PRODUCT_HOME}/pgdata"
    LS_SETTINGS="${PRODUCT_HOME}/etc/ls/settings.json"
    METADATA_DIR="${PRODUCT_HOME}/metadata"
    VIDEOS_METADATA_DIR="${METADATA_DIR}/videos"
    OLD_DATABASE_DIR="${METADATA_DIR}/pgdata"
    RECORDINGS_METADATA_DIR="${METADATA_DIR}/recordings"
    SNAPSHOTS_METADATA_DIR="${METADATA_DIR}/snapshots"
    METADATA_IMG="${PRODUCT_HOME}/metadata.img"
    METADATA_IMG_SIZE=500G

    # yes, no, or ask: not set.
    if [ -n "$START_CONTAINERS" ]; then
        START_ANSWER=$(yes_or_no "$START_CONTAINERS")
        [ -n "$START_ANSWER" ] || fail "START_CONTAINERS must be yes or no, not '${START_CONTAINERS}'."
        START_CONTAINERS=$START_ANSWER
    else
        START_CONTAINERS=ask
    fi
}

# ==================================================================================================
# Output: progress on the standard output, warnings and errors on the standard error. What belongs to
# a question goes to the terminal (Input).
# ==================================================================================================

STEP=0
STEP_NAME=
ERROR_SHOWN=no

title() {
    printf '%s\n' \
        "================================================================================" \
        " $1" \
        "================================================================================"
}

heading() {
    printf '\n%s\n' "$1"
    printf '%s\n' "--------------------------------------------------------------------------------"
}

# Starts the next step, named $1.
step() {
    STEP=$((STEP + 1))
    STEP_NAME=$1
    heading "Step ${STEP}: ${STEP_NAME}"
}

info() { printf '[INFO]  %s\n' "$*"; }
ok() { printf '[OK]    %s\n' "$*"; }
warn() { printf '[WARN]  %s\n' "$*" >&2; }
error() {
    ERROR_SHOWN=yes
    printf '[ERROR] %s\n' "$*" >&2
}

# Stops the installer with an error.
fail() {
    error "$@"
    exit 1
}

# A line below a message: a name and its value, or a command to run.
detail() { printf '        %-24s %s\n' "$1" "$2"; }
command_line() { printf '        %s\n' "$1"; }

# ==================================================================================================
# Input: from the terminal, not from the standard input, which with `curl ... | sh` is this script
# itself. With no terminal (cron, CI, `ssh host 'curl ... | sh'`) nothing is asked: what is not given in
# the environment stays as it is installed.
# ==================================================================================================

ECHO_OFF=no

has_terminal() { ( : </dev/tty ) 2>/dev/null; }

# Lines that belong to a question; an empty one stays empty.
tell() { printf '        %s\n' "$@" | sed 's/ *$//' >/dev/tty; }

# Asks $1; the answer is in ASKED. With "hidden", it is not shown while it is typed.
ask() {
    printf '[INPUT] %s: ' "$1" >/dev/tty
    if [ "$2" = hidden ]; then
        ECHO_OFF=yes
        stty -echo </dev/tty 2>/dev/null
    fi
    ASKED=
    read -r ASKED </dev/tty || true
    if [ "$2" = hidden ]; then
        stty echo </dev/tty 2>/dev/null
        ECHO_OFF=no
        printf '\n' >/dev/tty
    fi
}

# "yes" or "no" for a yes or no answer (y, n, true, false, 1 and 0 too); empty for anything else.
yes_or_no() {
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        yes|y|true|1) echo yes ;;
        no|n|false|0) echo no ;;
    esac
}

# Asks $1 until the answer is yes or no, which is then in ASKED; Enter means $2.
ask_yes_no() {
    while :; do
        ask "$1"
        ASKED=$(yes_or_no "${ASKED:-$2}")
        [ -z "$ASKED" ] || return 0
        tell "Please answer yes or no."
    done
}

# ==================================================================================================
# Exit: removes what the installer made for itself, and says where it stopped
# ==================================================================================================

WORK_DIR=

# Everything the installer makes for itself is in a folder of its own, which it works in: only root can
# write in PRODUCT_HOME.
enter_work_folder() {
    WORK_DIR=$(mktemp -d)
    cd "$WORK_DIR"
}

on_exit() {
    STATUS=$?
    set +e
    [ "$ECHO_OFF" = no ] || stty echo </dev/tty 2>/dev/null
    cd /
    [ -z "$WORK_DIR" ] || rm -rf "${WORK_DIR:?}"
    if [ "$STATUS" -ne 0 ] && [ "$ERROR_SHOWN" = no ]; then
        error "The installer stopped in step ${STEP} (${STEP_NAME}): a command failed with exit status ${STATUS}."
    fi
    exit "$STATUS"
}

on_signal() {
    printf '\n' >&2
    error "The installer was interrupted in step ${STEP} (${STEP_NAME})."
    exit "$1"
}

# ==================================================================================================
# compose.yaml: reading the one the last run wrote, and changing a copy of it, compose.yaml.new
# ==================================================================================================

# A key of a service in the compose.yaml the last run wrote ("" when it has none).
service_value() {
    awk -v service="  $1:" -v key="$2:" '
        /^[^ #]/ { services = ($0 == "services:") }
        services && /^  [^ #]/ { found = ($0 == service) }
        services && found && /^    [^ #]/ && $1 == key { gsub(/["\047]/, "", $2); print $2; exit }
    ' "$PRODUCT_HOME/compose.yaml"
}

# Sets $2 of the service $1 to $3 in compose.yaml.new; a service without the line gets it.
set_environment() {
    LM_LINE="      $2: '$3'" KEY="$2:" awk -v service="  $1:" '
        # The file is read twice: first for whether the line is there.
        FNR == 1 { pass++; services = found = environment = 0 }
        /^[^ #]/ { services = ($0 == "services:"); found = 0; environment = 0 }
        services && /^  [^ #]/ { found = ($0 == service); environment = 0 }
        found && /^    [^ #]/ { environment = ($0 == "    environment:") }
        pass == 1 { if (environment && $1 == ENVIRON["KEY"]) there = 1; next }
        environment && $1 == ENVIRON["KEY"] { print ENVIRON["LM_LINE"]; done = 1; next }
        { print }
        environment && $0 == "    environment:" && !there { print ENVIRON["LM_LINE"]; done = 1 }
        END { exit !done }
    ' compose.yaml.new compose.yaml.new > compose.yaml.tmp || return 1
    cat compose.yaml.tmp > compose.yaml.new
}

# The lines of a section (services or volumes) of the compose file on standard input.
section() {
    awk -v section="$1:" '/^[^ #]/ { found = ($0 == section); next } found { print }'
}

# Adds the services and volumes of the compose files $@ to compose.yaml.new. A service timescaledb
# in them only stands for the installed one.
add_services() {
    LM_PROJECT=$(sed -n 's/^name: *//p' "$PRODUCT_HOME/compose.yaml" | head -n 1)
    LM_FILES=
    for LM_FILE in "$@"; do LM_FILES="$LM_FILES -f $LM_FILE"; done
    LM_ADDED=$(LS_LLM_PROVIDER= LS_OLLAMA_URL= LS_LLAMACPP_URL= LS_LLM_API_KEY= LS_LLM_MODEL= LS_LLM_EFFORT= \
        $SUDO $COMPOSE --project-directory "$PRODUCT_HOME" ${LM_PROJECT:+-p "$LM_PROJECT"} $LM_FILES config)
    SERVICES=$(printf '%s\n' "$LM_ADDED" | section services | awk '/^  [^ ]/ { skip = ($0 == "  timescaledb:") } !skip') \
    VOLUMES=$(printf '%s\n' "$LM_ADDED" | section volumes) awk '
        { print }
        $0 == "services:" { print ENVIRON["SERVICES"] }
        $0 == "volumes:" { volumes = 1; if (ENVIRON["VOLUMES"] != "") print ENVIRON["VOLUMES"] }
        END { if (!volumes && ENVIRON["VOLUMES"] != "") { print "volumes:"; print ENVIRON["VOLUMES"] } }
    ' compose.yaml.new > compose.yaml.tmp
    cat compose.yaml.tmp > compose.yaml.new
}

# Removes the service $1, and the volume of that name, from compose.yaml.new. Docker keeps the volume.
remove_service() {
    awk -v service="  $1:" '
        /^[^ #]/ { section = $0; found = 0 }
        (section == "services:" || section == "volumes:") && /^  [^ #]/ { found = (index($0, service) == 1) }
        !found { print }
    ' compose.yaml.new > compose.yaml.tmp
    cat compose.yaml.tmp > compose.yaml.new
}

# ==================================================================================================
# Requirements
# ==================================================================================================

check_requirements() {
    # The variables the compose files read have to pass through sudo; sudo-rs takes only their names.
    SUDO=
    if command -v sudo >/dev/null 2>&1; then
        case "$(sudo --version 2>/dev/null | head -n 1 || true)" in
            sudo-rs*)
                SUDO="sudo --preserve-env=PRODUCT_HOME,PRODUCT_NAME,MS_IMAGE,AS_IMAGE,SS_IMAGE,MS_HOST,AS_HOST,SS_HOST,TIMESCALEDB_IMAGE,LS_IMAGE,MEDIA_ROOT,OLLAMA_IMAGE,LS_VISION,LS_OLLAMA_URL,LS_LLAMACPP_URL,LS_LLM_PROVIDER,LS_LLM_API_KEY,LS_LLM_MODEL,LS_LLM_EFFORT" ;;
            *) SUDO="sudo -E" ;;
        esac
    fi

    if COMPOSE_VERSION=$(docker compose version 2>/dev/null); then
        COMPOSE="docker compose"
    elif command -v docker-compose >/dev/null 2>&1; then
        COMPOSE="docker-compose"
        COMPOSE_VERSION=$(docker-compose version 2>/dev/null | head -n 1)
    else
        fail "Docker Compose is not installed."
    fi
    ok "${COMPOSE_VERSION:-Docker Compose}"

    if [ -e "$PRODUCT_HOME/compose.yaml" ]; then
        info "Acumen is installed in ${PRODUCT_HOME}."
    else
        info "Acumen is not installed in ${PRODUCT_HOME} yet."
    fi
}

# ==================================================================================================
# Database: TimescaleDB's files, in DATABASE_DIR, which may be a link to a folder on another disk. Until
# 2027-01-01 they were in OLD_DATABASE_DIR, among the pictures. An upgrade moves them, and leaves a link to
# them there: a compose.yaml or an installer from before then still finds them.
# ==================================================================================================

# TimescaleDB creates the database when its container starts for the first time.
has_database() { $SUDO test -f "$1/PG_VERSION"; }

same_folder() { [ "$($SUDO readlink -f "$1")" = "$($SUDO readlink -f "$2")" ]; }

# The disk a folder is on, and where that is mounted.
disk_of() { $SUDO df -P "$1" | tail -n 1 | sed 's/ .*% / /'; }

gigabytes() { awk -v kb="$1" 'BEGIN { printf "%.1f GB", kb / 1048576 }'; }

# The folder the database is in, to DATABASE_NOW: empty before the first installation.
find_database() {
    DATABASE_NOW=
    for FOLDER in "$DATABASE_DIR" "$OLD_DATABASE_DIR"; do
        if has_database "$FOLDER"; then
            DATABASE_NOW=$FOLDER
            return 0
        fi
        # A link to another disk that is not mounted: this is no new installation.
        LINKED_TO=$($SUDO readlink "$FOLDER") || continue
        [ "$LINKED_TO" = "$DATABASE_DIR" ] || $SUDO test -e "$FOLDER" \
            || fail "${FOLDER} is a link to ${LINKED_TO}, which is not there. If the database is on another disk," \
                "mount it. Then run the installer again."
    done
}

# Whether the database has to move, to DATABASE_MOVE. Stops, before anything changes, where that is not clear.
check_database() {
    DATABASE_MOVE=no DATABASE_COPY=no DATABASE_KEPT=
    if has_database "$OLD_DATABASE_DIR"; then
        if has_database "$DATABASE_DIR"; then
            same_folder "$DATABASE_DIR" "$OLD_DATABASE_DIR" \
                || fail "There are two databases, in ${DATABASE_DIR} and in ${OLD_DATABASE_DIR}." \
                    "Move the one that is not used to another folder, then run the installer again."
        elif $SUDO test -e "$DATABASE_DIR" && [ -n "$($SUDO ls -A "$DATABASE_DIR")" ]; then
            fail "${DATABASE_DIR} is not empty, but there is no database in it. Move it away, then run the" \
                "installer again: the database in ${OLD_DATABASE_DIR} moves there."
        fi
        # Where the old folder is a link, somebody chose the disk: the database stays on it (link_database).
        $SUDO test -L "$OLD_DATABASE_DIR" || DATABASE_MOVE=yes
    fi
    [ "$DATABASE_MOVE" = yes ] || return 0
    # A copy of a database that runs is worth nothing. This installation's own container is stopped first.
    DATABASE_USER=$($SUDO docker ps --filter "volume=$OLD_DATABASE_DIR" \
        --filter "volume=$($SUDO readlink -f "$OLD_DATABASE_DIR")" --format '{{.Names}}' \
        | grep -vxF "${PRODUCT_NAME}-timescaledb" | head -n 1) || true
    [ -z "$DATABASE_USER" ] \
        || fail "The container ${DATABASE_USER} uses the database in ${OLD_DATABASE_DIR}, which has to move to" \
            "${DATABASE_DIR}. Stop that container, then run the installer again."
}

# The links that lead to the database: from its folder, where somebody has put it on a disk of its choice, and
# from its old folder.
link_database() {
    if ! $SUDO test -e "$DATABASE_DIR"; then
        $SUDO ln -s "$($SUDO readlink -f "$OLD_DATABASE_DIR")" "$DATABASE_DIR"
    elif ! $SUDO test -L "$OLD_DATABASE_DIR"; then
        # An empty folder is from before; anything else stays.
        $SUDO rmdir "$OLD_DATABASE_DIR" 2>/dev/null || true
        $SUDO test -e "$OLD_DATABASE_DIR" || $SUDO ln -s "$DATABASE_DIR" "$OLD_DATABASE_DIR"
    fi
}

# On the same disk, the database's folder gets another name. To another disk it is copied: where there is no
# room for it, it stays. After the pull, which takes room too, and before compose.yaml changes.
plan_database_move() {
    [ "$DATABASE_MOVE" = yes ] || return 0
    [ "$(disk_of "$OLD_DATABASE_DIR")" != "$(disk_of "$PRODUCT_HOME")" ] || return 0
    DATABASE_COPY=yes
    # The database may be running: a file it removes meanwhile does not count.
    DATABASE_SIZE=$($SUDO du -sk "$OLD_DATABASE_DIR/." 2>/dev/null | cut -f1)
    DATABASE_FREE=$($SUDO df -Pk "$PRODUCT_HOME" | awk 'NR == 2 { print $4 }')
    # 5 GB are left free, for the logs and the results until the next pictures are deleted.
    DATABASE_NEEDS=$((DATABASE_SIZE + 5 * 1048576))
    if [ "$DATABASE_FREE" -lt "$DATABASE_NEEDS" ]; then
        DATABASE_MOVE=no
        keep_old_database "the disk of ${PRODUCT_HOME} has $(gigabytes "$DATABASE_FREE") free, and it needs" \
            "$(gigabytes "$DATABASE_NEEDS")."
    fi
}

# The database stays in its old folder, because of $@: a link leads to it from DATABASE_DIR, which compose.yaml names.
keep_old_database() {
    warn "The database stays in ${OLD_DATABASE_DIR}:" "$@" "The next run of the installer tries again to move it."
    $SUDO test -L "$DATABASE_DIR" || ! $SUDO test -d "$DATABASE_DIR" || $SUDO rmdir "$DATABASE_DIR"
    $SUDO test -L "$DATABASE_DIR" || $SUDO ln -s "$OLD_DATABASE_DIR" "$DATABASE_DIR"
}

# Moves the database from its old folder to DATABASE_DIR. No container runs.
move_database() {
    [ "$DATABASE_MOVE" = yes ] || return 0
    if [ "$DATABASE_COPY" = yes ]; then
        info "Copying the database, $(gigabytes "$DATABASE_SIZE"), from ${OLD_DATABASE_DIR} to ${DATABASE_DIR}"
        if ! copy_database "$OLD_DATABASE_DIR" "$DATABASE_DIR.copy"; then
            $SUDO rm -rf "$DATABASE_DIR.copy"
            keep_old_database "it could not be copied to ${DATABASE_DIR}."
            return 0
        fi
    fi
    # What is there now: nothing, a link to the old folder, or an empty folder that Docker made.
    if $SUDO test -L "$DATABASE_DIR"; then
        $SUDO rm "$DATABASE_DIR"
    elif $SUDO test -d "$DATABASE_DIR"; then
        $SUDO rmdir "$DATABASE_DIR"
    fi
    if [ "$DATABASE_COPY" = yes ]; then
        DATABASE_KEPT="$OLD_DATABASE_DIR.old"
        ! $SUDO test -e "$DATABASE_KEPT" || DATABASE_KEPT="$DATABASE_KEPT.$(date +%Y%m%d%H%M%S)"
        $SUDO mv "$DATABASE_DIR.copy" "$DATABASE_DIR"
        $SUDO mv "$OLD_DATABASE_DIR" "$DATABASE_KEPT"
    else
        $SUDO mv "$OLD_DATABASE_DIR" "$DATABASE_DIR"
    fi
    link_database
    ok "The database is in ${DATABASE_DIR} now."
}

# Copies the folder $1 to $2, with the owners, and checks that every file is there in its full size.
copy_database() {
    # Left by a run that was interrupted: the database is still in $1.
    $SUDO rm -rf "$2"
    $SUDO cp -a "$1" "$2" || return 1
    $SUDO sync -f "$2" || return 1
    [ "$(list_files "$1")" = "$(list_files "$2")" ]
}

list_files() { $SUDO find "$1/." -type f -printf '%s %P\n' | sort | cksum; }

# ==================================================================================================
# Metadata image: a file with a file system of its own for METADATA_DIR, offered to a first
# installation, one without a database.
# ==================================================================================================

ask_metadata_image() {
    METADATA_IMG_CREATE=no
    find_database
    if [ -n "$DATABASE_NOW" ]; then
        info "The database in ${DATABASE_NOW} is kept."
        # The link to the database is in METADATA_DIR: without it, that is not the folder with the pictures.
        if [ -e "$METADATA_IMG" ] && ! $SUDO test -L "$OLD_DATABASE_DIR" && [ "$DATABASE_NOW" = "$DATABASE_DIR" ] \
                && ! grep -qF " $(readlink -f "$METADATA_DIR") " /proc/mounts; then
            fail "The metadata image ${METADATA_IMG}, which holds the pictures, is not mounted on ${METADATA_DIR}." \
                "Mount it, then run the installer again."
        fi
        return 0
    fi
    # Only an installation needs it.
    [ "$START_CONTAINERS" != no ] || return 0

    if ! has_terminal; then
        METADATA_IMG_CREATE=yes
        info "No terminal to ask on: the metadata image is ${METADATA_IMG}, ${METADATA_IMG_SIZE} in size."
        if [ -e "$METADATA_IMG" ]; then
            fail "The metadata image ${METADATA_IMG} already exists, but there is no database in ${METADATA_DIR}." \
                "If the image holds the data of an earlier installation, mount it on ${METADATA_DIR};" \
                "if not, move it away. Then run the installer again."
        fi
        $SUDO mkdir -p "$(dirname "$METADATA_IMG")" \
            || fail "The folder $(dirname "$METADATA_IMG") of the metadata image cannot be created."
        return 0
    fi

    ask_yes_no "Create a metadata image? [Y/n]" yes
    METADATA_IMG_CREATE=$ASKED
    [ "$METADATA_IMG_CREATE" = yes ] || return 0
    # Asked until it names a file that can be created: nothing of that name is there, and its folder is
    # there or can be made.
    METADATA_IMG_DEFAULT=$METADATA_IMG
    while :; do
        ask "Path of the metadata image [${METADATA_IMG_DEFAULT}]"
        METADATA_IMG=${ASKED:-$METADATA_IMG_DEFAULT}
        if [ -e "$METADATA_IMG" ]; then
            tell "${METADATA_IMG} already exists. If it holds the data of an earlier installation, stop here" \
                "(Ctrl+C) and mount it on ${METADATA_DIR}. If not, please answer with another path."
        elif ! $SUDO mkdir -p "$(dirname "$METADATA_IMG")"; then
            tell "The folder $(dirname "$METADATA_IMG") cannot be created. Please answer with another path."
        else
            break
        fi
    done
    ask "Size of the metadata image [${METADATA_IMG_SIZE}]"
    METADATA_IMG_SIZE=${ASKED:-$METADATA_IMG_SIZE}
}

create_metadata_image() {
    [ "$METADATA_IMG_CREATE" = yes ] || return 0
    info "Creating the metadata image ${METADATA_IMG}, ${METADATA_IMG_SIZE} in size"
    $SUDO fallocate -l "$METADATA_IMG_SIZE" "$METADATA_IMG"
    $SUDO mkfs.ext4 "$METADATA_IMG"
    $SUDO mkdir -p "$METADATA_DIR"
    $SUDO mount -o loop "$METADATA_IMG" "$METADATA_DIR"
    FSTAB_ENTRY="$METADATA_IMG $METADATA_DIR ext4 loop,nofail 0 0"
    if ! grep -qF "$METADATA_IMG" /etc/fstab 2>/dev/null; then
        # An fstab line ends where the next one begins: if the file has no last newline,
        # its last line would join ours. Close it first.
        [ -z "$(tail -c1 /etc/fstab 2>/dev/null)" ] || echo "" | $SUDO tee -a /etc/fstab >/dev/null
        echo "$FSTAB_ENTRY" | $SUDO tee -a /etc/fstab >/dev/null
    fi
    ok "The metadata image is mounted on ${METADATA_DIR}."
}

# ==================================================================================================
# LLM service (acumen-ls): optional. INSTALL_LS=yes or no chooses; when it is not set, the installer
# asks, offering to keep what is installed now.
# ==================================================================================================

ask_llm_service() {
    # Installed now: the compose.yaml the last run wrote lists its service, "assistant".
    if grep -qx '  assistant:' "$PRODUCT_HOME/compose.yaml" 2>/dev/null; then
        LS_INSTALLED=yes
    else
        LS_INSTALLED=no
    fi

    if [ -n "$INSTALL_LS" ]; then
        LS_ANSWER=$(yes_or_no "$INSTALL_LS")
        [ -n "$LS_ANSWER" ] || fail "INSTALL_LS must be yes or no, not '${INSTALL_LS}'."
        INSTALL_LS=$LS_ANSWER
    elif has_terminal; then
        if [ "$LS_INSTALLED" = yes ]; then
            ask_yes_no "The LLM service (acumen-ls) is installed. Keep it? No removes it. [Y/n]" yes
        else
            tell "" \
                "The LLM service (acumen-ls) lets the Review page search in plain language," \
                "such as \"a white van at the gate yesterday evening\", and by how objects" \
                "look. It takes about 3 GB of GPU memory besides analytics, and its image is" \
                "about a 2.5 GB download. Its language model, chosen next, may run on this" \
                "machine or elsewhere."
            ask_yes_no "Install the LLM service? [y/N]" no
        fi
        INSTALL_LS=$ASKED
    else
        INSTALL_LS=$LS_INSTALLED
        if [ "$LS_INSTALLED" = yes ]; then
            info "INSTALL_LS is not set and there is no terminal to ask on: the LLM service (acumen-ls) is kept."
        else
            info "INSTALL_LS is not set and there is no terminal to ask on: the LLM service (acumen-ls) is not installed."
        fi
    fi
    if [ "${LS_INSTALLED}:${INSTALL_LS}" = yes:no ]; then
        info "The LLM service (acumen-ls) will be removed."
    fi

    ask_language_model
}

# ==================================================================================================
# The LLM service's language model, which reads plain-language searches and checks results.
# LS_LLM_PROVIDER chooses:
#   ollama      an Ollama server. LS_OLLAMA_URL is its address: local (or empty) for this machine, where
#               the installer runs a stock Ollama (compose.local-model.yaml in the acumen-ls image)
#               and pulls the model into it; or another machine's, http://<host>:<port> (an address
#               alone means http://<address>:11434, Ollama's port), where the site pulls the model
#               itself and the installer only checks that it is there. The search text and the
#               pictures stay on the site, but cross the network in clear to a server elsewhere over
#               http://. On this machine the model takes up to about 8 GB of GPU memory while in use.
#   llamacpp    a llama.cpp server (llama-server) the site runs, on this machine or another.
#               LS_LLAMACPP_URL is its address, http://<host>:<port> (an address alone means
#               http://<address>:8080, the port of llama.cpp's images). The installer only checks that
#               it answers. The search text and the pictures stay on the site; this machine needs no GPU
#               memory for it unless it runs here. The model it serves must read pictures.
#   claude      the Claude API. The search text, the user's camera names and the pictures of checked
#               results go to Anthropic; no GPU memory is needed for it here.
#   openrouter  OpenRouter: the same, but they go to OpenRouter and to the company that runs the model.
#   none        no language model: search by look only.
# LS_LLM_MODEL names the model: with claude and openrouter the installer lists the models, with a
# price tier; with ollama, not set, it is the image's, the one the search was evaluated with. claude
# and openrouter also take the API key LS_LLM_API_KEY and how much the model thinks, LS_LLM_EFFORT;
# llamacpp takes both too, the key only when the server was started with --api-key, and its model
# is the server's unless LS_LLM_MODEL names one.
# A key, a model and an effort belong to one provider: another provider does not keep them.
# When it is not set, the installer asks, offering what is installed now (Ollama on this machine for
# a new installation); with no terminal to ask on, it keeps what is installed now. LS_SETTINGS holds
# the choice, the address, the model and the API key, by the names of the compose file.
# ==================================================================================================

ask_language_model() {
    LM_INSTALLED=
    LM_URL_INSTALLED=
    LM_MODEL_INSTALLED=
    LM_KEY_INSTALLED=
    LM_EFFORT_INSTALLED=
    # The answers. LM_URL is the server's address (empty: Ollama on this machine), which goes to the
    # setting of its server kind only. An empty model and effort are the LLM service's defaults.
    LM_URL=
    LM_OLLAMA_URL=
    LM_LLAMACPP_URL=
    LM_KEY=
    LM_CHOSEN_MODEL=
    LM_EFFORT=
    # The providers that take an API key of an account: their name and the key's.
    LM_NAME=
    LM_KEY_NAME=

    if [ "$LS_INSTALLED" = yes ]; then
        LM_INSTALLED=$(language_model_choice "$(installed_value ACUMEN_LS_LLM_PROVIDER)")
        LM_INSTALLED=${LM_INSTALLED:-none}
    fi
    [ "$INSTALL_LS" = yes ] || return 0

    choose_provider
    if [ "$LM_INSTALLED" = "$LS_LLM_PROVIDER" ]; then
        read_installed_answers
    fi
    case "$LS_LLM_PROVIDER" in
        ollama)
            choose_ollama_server
            LM_CHOSEN_MODEL=${LS_LLM_MODEL-$LM_MODEL_INSTALLED} ;;
        llamacpp)
            choose_llamacpp_server
            LM_CHOSEN_MODEL=${LS_LLM_MODEL-$LM_MODEL_INSTALLED}
            choose_llamacpp_key
            choose_effort ;;
        claude)
            LM_NAME="the Claude API"
            LM_KEY_NAME="Anthropic API key"
            choose_account_key
            choose_effort
            choose_model ;;
        openrouter)
            LM_NAME=OpenRouter
            LM_KEY_NAME="OpenRouter API key"
            choose_account_key
            choose_effort
            choose_model ;;
    esac
}

# A setting of the installed LLM service ("" when it has none): LS_SETTINGS has it, else the
# compose.yaml the last run wrote, which until 2026-12-25 held all of them.
installed_value() {
    LM_SETTING=$($SUDO cat "$LS_SETTINGS" 2>/dev/null | tr '\n' ' ' \
        | sed -n "s/.*\"$1\"[[:space:]]*:[[:space:]]*\"\(\(\\\\.\|[^\"\\\\]\)*\)\".*/=\1/p" | sed 's/\\\(["\\\/]\)/\1/g')
    if [ -n "$LM_SETTING" ]; then
        printf '%s\n' "${LM_SETTING#=}"
        return
    fi
    # YAML writes "'" as "''" in single quotes; compose.yaml writes "$" as "$$". A comment may follow.
    sed -n "s/^ *$1: *//p" "$PRODUCT_HOME/compose.yaml" 2>/dev/null | head -n 1 | sed \
        -e "/^'/{ s/^'\(\(''\|[^']\)*\)'.*/\1/; s/''/'/g; b dollars" -e '}' \
        -e '/^"/{ s/^"\([^"]*\)".*/\1/; b dollars' -e '}' \
        -e 's/^#.*//; s/ #.*//; s/ *$//' \
        -e ': dollars' -e 's/\$\$/$/g'
}

# What is installed with the chosen provider: another provider does not keep it.
read_installed_answers() {
    case "$LS_LLM_PROVIDER" in
        ollama) LM_URL_INSTALLED=$(installed_value ACUMEN_LS_OLLAMA_URL) ;;
        llamacpp) LM_URL_INSTALLED=$(installed_value ACUMEN_LS_LLAMACPP_URL) ;;
    esac
    LM_MODEL_INSTALLED=$(installed_value ACUMEN_LS_LLM_MODEL)
    LM_KEY_INSTALLED=$(installed_value ACUMEN_LS_LLM_API_KEY)
    LM_EFFORT_INSTALLED=$(installed_value ACUMEN_LS_LLM_EFFORT)
}

# A language model choice under its name; empty for none of them.
language_model_choice() {
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        ollama) echo ollama ;;
        llamacpp) echo llamacpp ;;
        claude) echo claude ;;
        openrouter) echo openrouter ;;
        none) echo none ;;
    esac
}

choose_provider() {
    LM_OFFERED=${LM_INSTALLED:-ollama}
    if [ -n "$LS_LLM_PROVIDER" ]; then
        LM_CHOICE=$(language_model_choice "$LS_LLM_PROVIDER")
        [ -n "$LM_CHOICE" ] \
            || fail "LS_LLM_PROVIDER must be ollama, llamacpp, claude, openrouter or none, not '${LS_LLM_PROVIDER}'."
        LS_LLM_PROVIDER=$LM_CHOICE
    elif has_terminal; then
        tell "" \
            "The LLM service's language model reads plain-language searches and checks" \
            "results:" \
            "  ollama      An Ollama server, on this machine or another one on your network." \
            "              The search text and the pictures stay on your network. On this" \
            "              machine it takes up to 8 GB of GPU memory while in use, and about" \
            "              9 GB to download (Ollama, the model)." \
            "  llamacpp    A llama.cpp server you run, on this machine or another one on" \
            "              your network. The search text and the pictures stay on your" \
            "              network." \
            "  claude      The Claude API, with an Anthropic API key. The search text, the" \
            "              camera names and the pictures of checked results go to Anthropic." \
            "  openrouter  OpenRouter, with its API key: models of many companies, some free." \
            "              The same goes to OpenRouter and to the company that runs the model." \
            "  none        No language model: the Review page searches by how objects look" \
            "              only."
        LS_LLM_PROVIDER=
        while [ -z "$LS_LLM_PROVIDER" ]; do
            ask "Language model: ollama, llamacpp, claude, openrouter or none [${LM_OFFERED}]"
            LS_LLM_PROVIDER=$(language_model_choice "${ASKED:-$LM_OFFERED}")
            [ -n "$LS_LLM_PROVIDER" ] || tell "Please answer ollama, llamacpp, claude, openrouter or none."
        done
    else
        LS_LLM_PROVIDER=$LM_OFFERED
        info "LS_LLM_PROVIDER is not set and there is no terminal to ask on: the language model is ${LS_LLM_PROVIDER}."
    fi
}

# An Ollama server's address as the LLM service takes it, http(s)://<host>:<port>, or empty for
# this machine; fails for anything else. An address without http:// is on Ollama's port.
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

choose_ollama_server() {
    if [ "${LS_OLLAMA_URL+set}" = set ]; then
        LM_URL=$(ollama_address "$LS_OLLAMA_URL") \
            || fail "LS_OLLAMA_URL must be local, for this machine, or an Ollama server's address such as" \
                "http://192.168.1.20:11434, not '${LS_OLLAMA_URL}'."
    elif has_terminal; then
        while :; do
            ask "Ollama server: local for this machine, or http://<host>:<port> [${LM_URL_INSTALLED:-local}]"
            LM_URL=$(ollama_address "${ASKED:-$LM_URL_INSTALLED}") && break
            tell "Please answer local, or an address such as http://192.168.1.20:11434."
        done
    else
        LM_URL=$LM_URL_INSTALLED
    fi
    LM_OLLAMA_URL=$LM_URL
}

# A llama.cpp server's address, http(s)://<host>:<port>; fails for anything else, empty and local
# included: the installer does not run one (on this machine it is http://127.0.0.1:<port>, as the LLM
# service is on the host network). An address without a port is on the port of llama.cpp's images.
llamacpp_address() {
    case "$(printf '%s' "$1" | tr '[:upper:]' '[:lower:]')" in
        ""|local|"this box") return 1 ;;
        http://?*|https://?*) printf '%s' "${1%/}" ;;
        *://*|*/*|*" "*|*:) return 1 ;;
        *]) printf 'http://%s:8080' "$1" ;;
        *:*) printf 'http://%s' "$1" ;;
        *) printf 'http://%s:8080' "$1" ;;
    esac
}

# There is no default.
choose_llamacpp_server() {
    if [ -n "$LS_LLAMACPP_URL" ]; then
        LM_URL=$(llamacpp_address "$LS_LLAMACPP_URL") \
            || fail "LS_LLAMACPP_URL must be a llama.cpp server's address such as http://192.168.1.20:8080," \
                "not '${LS_LLAMACPP_URL}'."
    elif has_terminal; then
        while :; do
            ask "llama.cpp server's address, http://<host>:<port>${LM_URL_INSTALLED:+ [${LM_URL_INSTALLED}]}"
            LM_URL=$(llamacpp_address "${ASKED:-$LM_URL_INSTALLED}") && break
            tell "Please answer an address such as http://192.168.1.20:8080, or" \
                "http://127.0.0.1:8080 for this machine."
        done
    else
        LM_URL=$(llamacpp_address "$LM_URL_INSTALLED") \
            || fail "LS_LLM_PROVIDER=llamacpp needs LS_LLAMACPP_URL, the llama.cpp server's address."
    fi
    LM_LLAMACPP_URL=$LM_URL
}

# A key only if the server was started with --api-key; given empty, there is none.
choose_llamacpp_key() {
    if [ "${LS_LLM_API_KEY+set}" = set ]; then
        LM_KEY=$LS_LLM_API_KEY
        return 0
    fi
    LM_KEY=$LM_KEY_INSTALLED
    has_terminal || return 0
    if [ -n "$LM_KEY_INSTALLED" ]; then
        ask "The llama.cpp server's API key [Enter keeps the installed one]" hidden
    else
        ask "The llama.cpp server's API key, if it was started with --api-key [Enter for none]" hidden
    fi
    LM_KEY=${ASKED:-$LM_KEY_INSTALLED}
}

# The key of the Claude API or OpenRouter, which cannot do without one.
choose_account_key() {
    LM_KEY=$LS_LLM_API_KEY
    if [ -z "$LM_KEY" ] && has_terminal; then
        if [ -n "$LM_KEY_INSTALLED" ]; then
            ask "${LM_KEY_NAME} [Enter keeps the installed one]" hidden
        else
            ASKED=
            while [ -z "$ASKED" ]; do
                ask "$LM_KEY_NAME" hidden
            done
        fi
        LM_KEY=$ASKED
    fi
    LM_KEY=${LM_KEY:-$LM_KEY_INSTALLED}
    [ -n "$LM_KEY" ] || fail "LS_LLM_PROVIDER=${LS_LLM_PROVIDER} needs LS_LLM_API_KEY, an ${LM_KEY_NAME}."
}

# How much the model thinks. It is not asked for.
choose_effort() {
    LM_EFFORT=${LS_LLM_EFFORT-$LM_EFFORT_INSTALLED}
    case "${LS_LLM_PROVIDER}:${LM_EFFORT}" in
        *:|*:low|*:medium|*:high|*:xhigh|*:max|openrouter:none|llamacpp:none) ;;
        *) fail "LS_LLM_EFFORT must be low, medium, high, xhigh, max or, with openrouter and llamacpp, none," \
            "not '${LM_EFFORT}'." ;;
    esac
}

choose_model() {
    if [ "${LS_LLM_MODEL+set}" = set ]; then
        LM_CHOSEN_MODEL=$LS_LLM_MODEL
    elif has_terminal; then
        pick_model "$LM_MODEL_INSTALLED"
    else
        LM_CHOSEN_MODEL=$LM_MODEL_INSTALLED
    fi
}

# The list of models is read from the provider, not from an image: no question waits for a pull.

# The default model of a provider (acumen-ls has the same one), the models the search was evaluated
# with (acumen-ls README, Evaluation), and what the Claude API's models cost, which its list does
# not tell: US dollars per million tokens, in and out (Anthropic's prices, 2026-11-03).
OPENROUTER_MODEL=nvidia/nemotron-3.5-super-vl:free
OPENROUTER_EVALUATED="anthropic/claude-haiku-5.5 anthropic/claude-sonnet-5.5 anthropic/claude-opus-5.5 qwen/qwen3-vl-8b-instruct"
CLAUDE_MODEL=claude-haiku-5-5
CLAUDE_EVALUATED="claude-haiku-5-5 claude-sonnet-5-5 claude-opus-5-5"
CLAUDE_PRICES="claude-haiku-5-5 0.10 0.50 claude-haiku-4-5 1 5 claude-sonnet-5-5 2 10 claude-sonnet-5 2 10
    claude-sonnet-4-6 3 15 claude-opus-5-5 4 20 claude-opus-5 5 25 claude-opus-4-8 5 25 claude-opus-4-7 5 25
    claude-opus-4-6 5 25 claude-fable-5-2 8 40 claude-fable-5-1 10 50 claude-fable-5 10 50"

# The content of the URL $1, asked for with the headers $2 and $3. They may hold a key, so they are
# not on the command line; wget takes them only from a file, which only its owner can read.
fetch() {
    if command -v curl >/dev/null 2>&1; then
        printf 'header = "%s"\nheader = "%s"\n' "$(printf '%s' "$2" | sed 's/[\\"]/\\&/g')" "$3" \
            | curl -fsS --max-time 20 -K - "$1"
    else
        LM_WGETRC=$(mktemp) || return 1
        printf 'header = %s\nheader = %s\n' "$2" "$3" > "$LM_WGETRC"
        if wget -q -T 20 -t 1 -O - --config="$LM_WGETRC" "$1"; then
            rm -f "$LM_WGETRC"
        else
            rm -f "$LM_WGETRC"
            return 1
        fi
    fi
}

# The provider's models (JSON on the standard input) the LLM service can use: those that read
# pictures, answer in text and keep to a JSON schema. One a line, between tabs: shown first (1 or
# 0), id, price tier and note. The default comes first, then the other models shown first, then the
# rest; each part from cheap to dear.
read_models() {
    LC_ALL=C awk -v provider="$LS_LLM_PROVIDER" -v default_model="$1" -v evaluated="$2" -v prices="$(echo $3)" '
        BEGIN {
            # The quotes split the text: every second piece is inside a string.
            RS = "\""
            paid_default = default_model
            sub(/:free$/, "", paid_default)
            count = split(evaluated, name, " ")
            for (i = 1; i <= count; i++) is_evaluated[name[i]] = 1
            count = split(prices, name, " ")
            for (i = 1; i + 2 <= count; i += 3) { claude_in[name[i]] = name[i + 1]; claude_out[name[i]] = name[i + 2] }
        }
        function value(v,    path, i) {
            for (i = 1; i <= depth; i++) if (type[i] == "{") path = path "." key[i]
            if (path == ".data.id") id = v
            else if (path == ".data.architecture.input_modalities") { if (v == "image") pictures = 1 }
            else if (path == ".data.architecture.output_modalities") outputs = outputs v " "
            else if (path == ".data.supported_parameters") { if (v == "structured_outputs") schema = 1 }
            else if (path == ".data.pricing.prompt") price_in = v
            else if (path == ".data.pricing.completion") price_out = v
            else if (path == ".data.capabilities.image_input.supported" || path == ".data.capabilities.structured_outputs.supported") { if (v == "false") cannot = 1 }
        }
        # US dollars per million tokens; -1 when there is no price, or a varying one.
        function million(v) { return v !~ /^[0-9.]/ ? -1 : v * 1000000 }
        function model(    price_a, price_b, cost, tier, first) {
            if (id == "" || cannot) return
            if (provider == "openrouter") {
                # Left out: batch prices, names that stand for the newest model, and routers that pick one.
                if (id ~ /^~/ || id ~ /^openrouter\// || id ~ /:batch$/ || !pictures || outputs != "text " || !schema) return
                price_a = million(price_in); price_b = million(price_out)
            } else {
                price_a = id in claude_in ? claude_in[id] + 0 : -1; price_b = id in claude_out ? claude_out[id] + 0 : -1
            }
            # What the tier goes by: US dollars for 1,000 searches of 4,000 tokens in and 400 out.
            cost = price_a < 0 || price_b < 0 ? -1 : (4000 * price_a + 400 * price_b) / 1000
            if (cost < 0) tier = "unknown"
            else if (price_a == 0 && price_b == 0) tier = "FREE"
            else tier = cost < 1 ? "low" : cost < 5 ? "medium" : cost < 20 ? "high" : "very high"
            first = tier == "FREE" || id in is_evaluated || id == default_model || id == paid_default
            printf "%d%d%d%014.6f\t%s\t%d\t%s\t%s\t%s\n", id != default_model, !first, cost < 0, cost < 0 ? 0 : cost, id, \
                first, id, tier, (id in is_evaluated ? "evaluated" : "")
        }
        # A name or a value that has ended.
        function token(v) {
            if (type[depth] == "{" && want_key[depth]) { key[depth] = v; want_key[depth] = 0 } else value(v)
        }
        function word_end() { if (word != "") token(word); word = "" }
        inside {
            text = text $0
            # A quote after an odd number of backslashes is part of the string.
            if (match($0, /\\+$/) && RLENGTH % 2) { text = text "\""; next }
            gsub(/\\\//, "/", text)
            token(text); inside = 0
            next
        }
        {
            for (at = 1; at <= length($0); at++) {
                c = substr($0, at, 1)
                if (c == "{" || c == "[") {
                    depth++; type[depth] = c; want_key[depth] = (c == "{"); key[depth] = ""
                    if (depth == 3) { id = outputs = price_in = price_out = ""; pictures = schema = cannot = 0 }
                } else if (c == "}" || c == "]") {
                    word_end()
                    if (depth == 3 && key[1] == "data") model()
                    depth--
                } else if (c == ",") { word_end(); want_key[depth] = (type[depth] == "{") }
                else if (c != ":" && c !~ /[ \t\r\n]/) word = word c
            }
            inside = 1; text = ""
        }
    ' | LC_ALL=C sort | cut -f 3-
}

list_models() {
    case "$LS_LLM_PROVIDER" in
        openrouter)
            LM_JSON=$(fetch https://openrouter.ai/api/v1/models "accept: application/json" "accept-language: en") || return 1
            printf '%s' "$LM_JSON" | read_models "$OPENROUTER_MODEL" "$OPENROUTER_EVALUATED" "" ;;
        claude)
            LM_JSON=$(fetch "https://api.anthropic.com/v1/models?limit=1000" "x-api-key: $LM_KEY" "anthropic-version: 2023-06-01") || return 1
            printf '%s' "$LM_JSON" | read_models "$CLAUDE_MODEL" "$CLAUDE_EVALUATED" "$CLAUDE_PRICES" ;;
    esac
}

# The model, picked from the provider's list: LM_CHOSEN_MODEL. $1 is the installed one, if any.
pick_model() {
    LM_LIST=$(list_models 2>/dev/null) || LM_LIST=
    if [ -z "$LM_LIST" ]; then
        tell "The list of models could not be read. Please type a model's full name, or" \
            "press Enter for ${1:-the default one}."
        ask "Model [${1:-default}]"
        LM_CHOSEN_MODEL=${ASKED:-$1}
        return 0
    fi
    LM_DEFAULT=${1:-$(printf '%s\n' "$LM_LIST" | head -n 1 | cut -f 2)}
    LM_SHOWN=$(printf '%s\n' "$LM_LIST" | grep '^1' || true)
    [ -n "$LM_SHOWN" ] || LM_SHOWN=$(printf '%s\n' "$LM_LIST" | head -n 10)
    if [ "$LS_LLM_PROVIDER" = openrouter ]; then
        tell "" \
            "What is sent goes to OpenRouter and to the company that runs the model, which" \
            "may keep it. Free models share 50 requests a day (1,000 once the account has" \
            "bought \$10 of credit)."
    fi
    LM_CHOSEN_MODEL=
    while [ -z "$LM_CHOSEN_MODEL" ]; do
        tell "" "     Model                                         Price"
        printf '%s\n' "$LM_SHOWN" | awk -F '\t' '{ printf "        %3d) %-45s %-10s %s\n", NR, $2, $3, $4 }' >/dev/tty
        tell "Answer with a number, or with a word to search all $(printf '%s\n' "$LM_LIST" | wc -l | tr -d ' ') models."
        ask "Model [${LM_DEFAULT}]"
        case "$ASKED" in
            "") LM_CHOSEN_MODEL=$LM_DEFAULT ;;
            *[!0-9]*)
                # A full name, else the models whose names hold the word.
                LM_CHOSEN_MODEL=$(printf '%s\n' "$LM_LIST" | WORD="$ASKED" awk -F '\t' '$2 == ENVIRON["WORD"] { print $2 }')
                [ -z "$LM_CHOSEN_MODEL" ] || break
                LM_FOUND=$(printf '%s\n' "$LM_LIST" | WORD="$ASKED" awk -F '\t' 'index(tolower($2), tolower(ENVIRON["WORD"]))')
                if [ -n "$LM_FOUND" ]; then
                    LM_SHOWN=$LM_FOUND
                else
                    tell "No model has '${ASKED}' in its name."
                fi ;;
            *)
                LM_CHOSEN_MODEL=$(printf '%s\n' "$LM_SHOWN" | sed -n "${ASKED}p" 2>/dev/null | cut -f 2)
                [ -n "$LM_CHOSEN_MODEL" ] || tell "There is no model ${ASKED}." ;;
        esac
    done
}

# The language model in one line, for the user.
language_model_text() {
    if [ "$LS_LLM_PROVIDER" = none ]; then
        echo none
    else
        printf '%s\n' "${LS_LLM_PROVIDER}${LM_CHOSEN_MODEL:+, ${LM_CHOSEN_MODEL}}${LM_URL:+, at ${LM_URL}}"
    fi
}

# Keeps the answers in LS_SETTINGS; the other settings in it stay. The Python of the acumen-ls image
# writes it. It reads the values, one on a line, from its standard input: the API key is on no command
# line. Only root and acumen-ls's user can read the file.
LS_SETTINGS_WRITER='import json, os, pathlib, pwd, sys
path = pathlib.Path("/settings/settings.json")
settings = json.loads(path.read_text()) if path.exists() else {}
for name, value in zip(sys.argv[1:], sys.stdin.read().split("\n")):
    if value:
        settings[name] = value
    else:
        settings.pop(name, None)
new = path.with_suffix(".new")
new.touch(0o600)
new.write_text(json.dumps(settings, indent=2) + "\n")
os.chown(new, pwd.getpwnam("acumen").pw_uid, -1)
new.replace(path)'
write_ls_settings() {
    $SUDO mkdir -p "${LS_SETTINGS%/*}"
    if ! printf '%s\n' "$LS_LLM_PROVIDER" "$LM_OLLAMA_URL" "$LM_LLAMACPP_URL" "$LM_KEY" "$LM_CHOSEN_MODEL" "$LM_EFFORT" \
            | $SUDO docker run --rm -i --pull never --network none --user 0 -v "${LS_SETTINGS%/*}:/settings" \
                --entrypoint python "$LS_IMAGE" -c "$LS_SETTINGS_WRITER" ACUMEN_LS_LLM_PROVIDER ACUMEN_LS_OLLAMA_URL \
                ACUMEN_LS_LLAMACPP_URL ACUMEN_LS_LLM_API_KEY ACUMEN_LS_LLM_MODEL ACUMEN_LS_LLM_EFFORT; then
        fail "The LLM service's settings could not be written to ${LS_SETTINGS}: nothing is changed."
    fi
    ok "Wrote ${LS_SETTINGS}."
}

# Whether the language model runs in an Ollama on this machine, which the installer brings.
uses_local_ollama() { [ "$INSTALL_LS" = yes ] && [ "$LS_LLM_PROVIDER" = ollama ] && [ -z "$LM_URL" ]; }

image_env() {
    $SUDO docker image inspect --format '{{range .Config.Env}}{{println .}}{{end}}' "$LS_IMAGE" | sed -n "s/^$1=//p"
}

# The model for the Ollama on this machine (LM_MODEL), the build of it the search was evaluated with
# (LM_DIGEST) and its size, for the user (LM_SIZE). The image names the default model and its build.
find_ollama_model() {
    LM_MODEL=$(image_env ACUMEN_LS_OLLAMA_MODEL)
    LM_DIGEST=$(image_env ACUMEN_LS_OLLAMA_MODEL_DIGEST)
    LM_SIZE=" (about 6 GB the first time)"
    if [ -n "$LM_CHOSEN_MODEL" ] && [ "$LM_CHOSEN_MODEL" != "$LM_MODEL" ]; then
        LM_MODEL=$LM_CHOSEN_MODEL
        LM_DIGEST=
        LM_SIZE=
    fi
    LM_PULL_COMMAND="${SUDO:+sudo }docker exec ${OLLAMA_CONTAINER} ollama pull ${LM_MODEL}"
}

# Pulls the model into Ollama's volume. A pull that fails leaves the rest running: natural-language
# search reads no text until the model is there.
pull_ollama_model() {
    uses_local_ollama || return 0
    find_ollama_model
    for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15; do
        $SUDO docker exec "$OLLAMA_CONTAINER" ollama list >/dev/null 2>&1 && break
        sleep 2
    done
    info "Pulling the language model ${LM_MODEL} into Ollama${LM_SIZE}"
    if ! $SUDO docker exec "$OLLAMA_CONTAINER" ollama pull "$LM_MODEL"; then
        warn "The language model could not be pulled. Natural-language search reads no text until it is:" \
            "run '${LM_PULL_COMMAND}'."
        return 0
    fi
    LM_ID=$($SUDO docker exec "$OLLAMA_CONTAINER" ollama list | awk -v model="$LM_MODEL" '$1 == model { print $2 }')
    case "$LM_DIGEST" in
        ""|"$LM_ID"*) ok "Ollama has the language model ${LM_MODEL}." ;;
        *) warn "Ollama holds another build of ${LM_MODEL} (${LM_ID}) than the one the search was evaluated with" \
            "($(printf '%.12s' "$LM_DIGEST")): its answers may differ." ;;
    esac
}

# A language model elsewhere, the Claude API, OpenRouter or Ollama on another machine: whether it
# answers and has the model, as the LLM service itself finds out (its /health), so the key never
# appears on a command line. The installer only checks: the LLM service asks again on each call.
LM_HEALTH='import json, urllib.request
part = json.load(urllib.request.urlopen("http://127.0.0.1:8770/health", timeout=5))["languageModel"]
if part["ready"]:
    print("ready", part.get("model", ""), part.get("warning", ""), sep="\t")
else:
    print(part.get("detail") or part.get("state"))'
check_language_model() {
    [ "$INSTALL_LS" = yes ] && [ "$LS_LLM_PROVIDER" != none ] || return 0
    if [ -n "$LM_NAME" ]; then
        LM_WHERE=$LM_NAME
    elif [ -z "$LM_URL" ]; then
        return 0
    elif [ "$LS_LLM_PROVIDER" = llamacpp ]; then
        LM_WHERE="the llama.cpp server at ${LM_URL}"
    else
        LM_WHERE="the Ollama server at ${LM_URL}"
    fi
    # On a new installation the LLM service first waits for acumen-ms to save the time zone, up to
    # 5 minutes; otherwise it answers within seconds.
    info "Checking the language model"
    LM_STATE=
    LM_TRIES=0
    until LM_STATE=$($SUDO docker exec "$LS_CONTAINER" python -c "$LM_HEALTH" 2>/dev/null); do
        LM_TRIES=$((LM_TRIES + 1))
        [ "$LM_TRIES" -lt 165 ] || break
        sleep 2
    done
    case "$LM_STATE" in
        "") warn "The LLM service did not answer, so ${LM_WHERE} is not checked yet." ;;
        ready*)
            LM_READY_MODEL=$(printf '%s\n' "$LM_STATE" | cut -f2)
            LM_WARNING=$(printf '%s\n' "$LM_STATE" | cut -f3)
            if [ -n "$LM_NAME" ]; then
                ok "The API key works with ${LM_NAME}; the model is ${LM_READY_MODEL}."
            elif [ "$LS_LLM_PROVIDER" = llamacpp ]; then
                ok "The llama.cpp server at ${LM_URL} answers with the model ${LM_READY_MODEL}."
            else
                ok "The Ollama server at ${LM_URL} answers and has the model ${LM_READY_MODEL}."
            fi
            [ -z "$LM_WARNING" ] || warn "$LM_WARNING" ;;
        *) warn "The language model (${LM_WHERE}) cannot answer yet: ${LM_STATE}" ;;
    esac
}

# ==================================================================================================
# Settings only: the answer no to the last question. The LLM service's settings change, or the LLM
# service is added to the compose.yaml that is there or removed from it. Only its own lines change
# there, and where acumen-ms and acumen-as find it.
# ==================================================================================================

change_settings() {
    [ -e "$PRODUCT_HOME/compose.yaml" ] \
        || fail "There is no ${PRODUCT_HOME}/compose.yaml, so nothing to change: answer yes to install Acumen."
    if [ "${LS_INSTALLED}:${INSTALL_LS}" = yes:yes ] && ! grep -q 'target: /opt/aicuda/acumen/etc/ls$' "$PRODUCT_HOME/compose.yaml"; then
        fail "The LLM service in ${PRODUCT_HOME}/compose.yaml is too old for these settings: answer yes to upgrade it."
    fi
    enter_work_folder
    use_installed_names

    cp "$PRODUCT_HOME/compose.yaml" compose.yaml.new
    LM_OLLAMA_HERE=no
    [ -z "$(service_value ollama image)" ] || LM_OLLAMA_HERE=yes
    LM_OLLAMA_WANTED=no
    if uses_local_ollama; then LM_OLLAMA_WANTED=yes; fi

    LM_CHANGED=no
    case "${LS_INSTALLED}:${INSTALL_LS}" in
        yes:yes) change_llm_service ;;
        no:yes) add_llm_service ;;
        yes:no) remove_llm_service ;;
    esac
    if [ "$LM_CHANGED" = no ]; then
        info "Changes: none. Everything stays as it is."
        return 0
    fi
    $SUDO $COMPOSE --project-directory "$PRODUCT_HOME" -f compose.yaml.new config -q \
        || fail "The changed file is not valid: ${PRODUCT_HOME}/compose.yaml stays as it is."
    save_changes
}

# The images and the containers as compose.yaml has them. An LLM service that is not in it yet comes
# with acumen-as's version, from where acumen-as came.
use_installed_names() {
    if [ "$LS_INSTALLED" = yes ]; then
        LS_IMAGE=$(service_value assistant image)
        LS_CONTAINER=$(service_value assistant container_name)
        PRODUCT_NAME=${LS_CONTAINER%-ls}
    else
        AS_IMAGE=$(service_value analytics image)
        case "${LS_IMAGE_GIVEN}:${AS_IMAGE}" in
            :*-as:*) LS_IMAGE="${AS_IMAGE%-as:*}-ls:${AS_IMAGE##*:}" ;;
        esac
        MS_CONTAINER=$(service_value management container_name)
        [ -z "$MS_CONTAINER" ] || PRODUCT_NAME=${MS_CONTAINER%-ms}
        LS_CONTAINER="${PRODUCT_NAME}-ls"
    fi
    OLLAMA_CONTAINER="${PRODUCT_NAME}-ollama"
    export LS_IMAGE PRODUCT_NAME
}

# Tells the user of a change: $1 is what changed, $2 how.
show_change() {
    [ "$LM_CHANGED" = yes ] || info "Changes:"
    LM_CHANGED=yes
    detail "$1" "$2"
}

# Whether the answer $3 changes the setting $2 of the installed LLM service; $1 names it for the user.
change_setting() {
    LM_OLD=$(installed_value "$2")
    [ "$LM_OLD" != "$3" ] || return 0
    if [ "$1" != "API key" ]; then
        show_change "$1" "${LM_OLD:-(default)} -> ${3:-(default)}"
    elif [ -n "$3" ]; then
        show_change "$1" "changed"
    else
        show_change "$1" "removed"
    fi
}

change_llm_service() {
    change_setting "Language model" ACUMEN_LS_LLM_PROVIDER "$LS_LLM_PROVIDER"
    change_setting "Ollama server" ACUMEN_LS_OLLAMA_URL "$LM_OLLAMA_URL"
    change_setting "llama.cpp server" ACUMEN_LS_LLAMACPP_URL "$LM_LLAMACPP_URL"
    change_setting "API key" ACUMEN_LS_LLM_API_KEY "$LM_KEY"
    change_setting "Model" ACUMEN_LS_LLM_MODEL "$LM_CHOSEN_MODEL"
    change_setting "Effort" ACUMEN_LS_LLM_EFFORT "$LM_EFFORT"
    case "${LM_OLLAMA_HERE}:${LM_OLLAMA_WANTED}" in
        no:yes)
            show_change "Ollama on this machine" "added"
            image_file compose.local-model.yaml "$LS_LOCAL_YAML"
            add_services "$LS_LOCAL_YAML" ;;
        yes:no) remove_ollama ;;
    esac
}

# The LLM service, with its language model, added to compose.yaml as an installation has it.
add_llm_service() {
    show_change "LLM service" "added (${LS_CONTAINER})"
    show_change "Language model" "$(language_model_text)"
    [ "$LM_OLLAMA_WANTED" = no ] || show_change "Ollama on this machine" "added"
    image_file compose.yaml "$LS_YAML"
    grep -q '/acumen/etc/ls:ro' "$LS_YAML" \
        || fail "The image ${LS_IMAGE} is too old for these settings: ${PRODUCT_HOME}/compose.yaml stays as it is."
    sed -i '/^name:/d' "$LS_YAML"
    cat > "$DEPS_YAML" <<'EOF'
services:
  timescaledb:
    image: timescaledb
    network_mode: host
  assistant:
    depends_on:
      timescaledb:
        condition: service_healthy
        required: true
EOF
    if [ "$LM_OLLAMA_WANTED" = yes ]; then
        image_file compose.local-model.yaml "$LS_LOCAL_YAML"
        add_services "$LS_YAML" "$LS_LOCAL_YAML" "$DEPS_YAML"
    else
        add_services "$LS_YAML" "$DEPS_YAML"
    fi
    set_ls_address http://127.0.0.1:8770/mcp
}

remove_llm_service() {
    show_change "LLM service" "removed (${LS_CONTAINER})"
    remove_service assistant
    [ "$LM_OLLAMA_HERE" = no ] || remove_ollama
    set_ls_address ""
}

remove_ollama() {
    show_change "Ollama on this machine" "removed (its volume stays, with the model)"
    remove_service ollama
}

# A compose file the acumen-ls image carries, to a file here. No image is pulled for it.
image_file() {
    $SUDO docker run --rm --pull never --entrypoint=cat "$LS_IMAGE" "/opt/aicuda/acumen-ls/$1" > "$2" \
        || fail "The LLM service's image ${LS_IMAGE}, which has the settings to add, is not on this machine or cannot" \
            "be read: ${PRODUCT_HOME}/compose.yaml stays as it is. Answer yes to pull it."
}

# Where acumen-ms and acumen-as find the LLM service ($1). Empty turns off what needs it: natural-language
# search in acumen-ms, and Semantic Perception in both.
set_ls_address() {
    for LM_USER in management analytics; do
        [ -n "$(service_value "$LM_USER" image)" ] || continue
        set_environment "$LM_USER" ACUMEN_LS_URL "$1" \
            || fail "The service ${LM_USER} has no environment in ${PRODUCT_HOME}/compose.yaml, which stays as it is."
    done
}

# Puts compose.yaml.new in the place of compose.yaml, whole or not at all. Only root can change it.
replace_compose_file() {
    $SUDO install -m 644 compose.yaml.new "$PRODUCT_HOME/compose.yaml.new"
    $SUDO mv "$PRODUCT_HOME/compose.yaml.new" "$PRODUCT_HOME/compose.yaml"
}

# Writes the changed files, and tells the user the command that puts them to use.
save_changes() {
    LM_USE=
    if [ "$INSTALL_LS" = yes ]; then
        write_ls_settings
        # A running LLM service reads it at its next start.
        [ "$LS_INSTALLED" = no ] || LM_USE="${SUDO:+sudo }docker restart ${LS_CONTAINER}"
    else
        $SUDO rm -f "$LS_SETTINGS"
    fi
    if ! cmp -s "$PRODUCT_HOME/compose.yaml" compose.yaml.new; then
        $SUDO cp -p "$PRODUCT_HOME/compose.yaml" "$PRODUCT_HOME/compose.yaml.bak"
        replace_compose_file
        ok "Wrote ${PRODUCT_HOME}/compose.yaml; the file before the change is compose.yaml.bak."
        LM_USE="cd ${PRODUCT_HOME} && ${SUDO:+sudo }$COMPOSE up -d --remove-orphans${LM_USE:+ && ${LM_USE}}"
    fi
    info "To use the changes, run:"
    command_line "$LM_USE"
    if uses_local_ollama && { [ "$LM_OLLAMA_HERE" = no ] || [ "$LM_CHOSEN_MODEL" != "$LM_MODEL_INSTALLED" ]; }; then
        find_ollama_model
        info "Then pull the language model into Ollama${LM_SIZE}. Natural-language search reads no text until it is there:"
        command_line "$LM_PULL_COMMAND"
    fi
}

# ==================================================================================================
# Installation: the answer yes to the last question
# ==================================================================================================

ask_start_containers() {
    [ "$START_CONTAINERS" = ask ] || return 0
    if ! has_terminal; then
        START_CONTAINERS=yes
        return 0
    fi
    if [ -e "$PRODUCT_HOME/compose.yaml" ]; then
        tell "" \
            "With yes, the images are pulled, the running Acumen containers, if any, stop" \
            "and the new ones start: cameras, recording and analytics stop until they are" \
            "back. With no, only the settings in ${PRODUCT_HOME} change;" \
            "nothing is pulled, stopped or started."
    fi
    ask_yes_no "Pull the images and start the containers? [Y/n]" yes
    START_CONTAINERS=$ASKED
}

prepare_directories() {
    # Every container can read them, also where root's umask is stricter.
    $SUDO sh -c 'umask 022; mkdir -p "$@"' sh "$MODELS_DIR" "$LOG_DIR" "$SSL_DIR" \
        "$VIDEOS_METADATA_DIR" "$SNAPSHOTS_METADATA_DIR" "$RECORDINGS_METADATA_DIR"
    [ -n "$DATABASE_NOW" ] || $SUDO mkdir -p "$DATABASE_DIR"
    [ "$DATABASE_MOVE" = yes ] || link_database
    # Nothing uses these two: the floor plans and the maps are in etc.
    $SUDO rmdir "$METADATA_DIR/floorplans" "$METADATA_DIR/maps" 2>/dev/null || true
    # acumen-ms, acumen-as and acumen-ss all write to it. The last two run as root: a file they made,
    # acumen-ms could not open.
    $SUDO touch "$LOG_DIR/supervisord.log"
    ok "The directories in ${PRODUCT_HOME} are ready."
}

# Pulls the image $1 of the product $2, and takes the compose file with its services out of it, to $3.
# The images are pulled after the last question, so that no question waits for a pull.
add_product() {
    info "Pulling the image $1"
    $SUDO docker pull "$1" || warn "The image $1 could not be pulled: the one on this machine is used instead."
    $SUDO docker run --rm --entrypoint=cat "$1" "/opt/aicuda/$2/compose.yaml" > "$3" \
        || fail "The image $1 is not on this machine or cannot be read. The running containers, if any, are left as they are."
    COMPOSE_FILES="$COMPOSE_FILES -f $3"
}

pull_images() {
    COMPOSE_FILES=
    add_product "$MS_IMAGE" acumen-ms "$MS_YAML"
    add_product "$AS_IMAGE" acumen-as "$AS_YAML"
    add_product "$SS_IMAGE" acumen-ss "$SS_YAML"
    if [ "$INSTALL_LS" = yes ]; then
        add_product "$LS_IMAGE" acumen-ls "$LS_YAML"
        # Its file names the project ("name: acumen"); the project keeps the name of the
        # PRODUCT_HOME folder, as without the LLM service.
        sed -i '/^name:/d' "$LS_YAML"
        check_ls_image
        # Ollama on this machine: Ollama's service joins compose.yaml.
        if uses_local_ollama; then
            $SUDO docker run --rm --entrypoint=cat "$LS_IMAGE" /opt/aicuda/acumen-ls/compose.local-model.yaml > "$LS_LOCAL_YAML"
            COMPOSE_FILES="$COMPOSE_FILES -f $LS_LOCAL_YAML"
        fi
    fi
    ok "The images are ready."
}

# An older acumen-ls image may not know the language model chosen.
check_ls_image() {
    LS_TOO_OLD=no
    if [ "$LS_LLM_PROVIDER" != none ] && ! grep -q 'ACUMEN_LS_LLM_PROVIDER' "$LS_YAML"; then
        LS_TOO_OLD=yes
    elif [ "$LS_LLM_PROVIDER" = llamacpp ] && ! grep -q 'ACUMEN_LS_LLAMACPP_URL' "$LS_YAML"; then
        LS_TOO_OLD=yes
        LM_LLAMACPP_URL=
    fi
    [ "$LS_TOO_OLD" = yes ] || return 0
    warn "This acumen-ls image is too old for LS_LLM_PROVIDER=${LS_LLM_PROVIDER}: it runs without a language model." \
        "Install a newer acumen-ls image to use one."
    LS_LLM_PROVIDER=none
}

# Runs $1 with the value $2 on what find finds in the folder $3 with the tests after it, but not on links.
# The services may be running: a file they remove meanwhile (a recycled WAL segment) is skipped; any other
# failure makes this one fail. "/." opens the folder also where it is a link to another disk.
change_found() {
    CHANGE=$1
    CHANGE_TO=$2
    CHANGE_IN=$3
    shift 3
    $SUDO find "$CHANGE_IN/." -ignore_readdir_race "$@" ! -type l -exec sh -c '
        change=$1
        to=$2
        shift 2
        $change "$to" "$@" 2>/dev/null && exit 0
        for f; do
            $change "$to" "$f" 2>/dev/null || [ ! -e "$f" ] || $change "$to" "$f" || exit 1
        done' sh "$CHANGE" "$CHANGE_TO" {} +
}

# Gives the folder $1, with what is in it, to the user $2: no other user but root can write there then.
# The LLM service's settings in etc/ls are not part of it (write_ls_settings). OPEN_FOLDERS are those whose
# owner cannot be set: they are tried, and warned about, once.
OPEN_FOLDERS=
give_folder() {
    case "$OPEN_FOLDERS" in *":$1:"*) return 0 ;; esac
    if change_found "chown -h" "$2" "$1" -path "$1/./ls" -prune -o ! -user "$2"; then
        change_found chmod go-w "$1" -path "$1/./ls" -prune -o -perm -0002
    elif [ -n "$($SUDO find "$1/." -maxdepth 0 -perm -0002)" ]; then
        warn "The owner of ${1} cannot be set on its disk, so every user of this machine can still write there."
        OPEN_FOLDERS="${OPEN_FOLDERS}:$1:"
    else
        fail "The owner of ${1} cannot be set to the user ${2}, whose container writes there."
    fi
}

# Who writes where, and so owns it:
#
#   acumen-ms      etc, logs, models and metadata, with videos and snapshots in it
#   timescaledb    pgdata
#   root           the rest. acumen-as and acumen-ss run as root: metadata/media, metadata/recordings and
#                  their logs. compose.yaml and install.sh, which root runs.
#
# Every container can read all but the private keys, the LLM service's settings and the database. Until
# 2026-12-28 every user of the machine could write everywhere (mode 777): the first upgrade ends that.
set_owners() {
    info "Setting the owners of the folders in ${PRODUCT_HOME}"
    MS_USER=$($SUDO docker run --rm --entrypoint=id "$MS_IMAGE" -u)
    reserve_ms_user
    $SUDO chown root "$PRODUCT_HOME/."
    [ ! -f "$PRODUCT_HOME/install.sh" ] || $SUDO chown root "$PRODUCT_HOME/install.sh"
    give_ms_folders
    # Before it moves (move_database), which changes no owner.
    give_folder "${DATABASE_NOW:-$DATABASE_DIR}" 1000
    $SUDO chmod 700 "${DATABASE_NOW:-$DATABASE_DIR}/."
    close_root_folders
    protect_private_keys
    ok "Each folder belongs to the container that writes to it."
}

give_ms_folders() {
    $SUDO chown "$MS_USER" "$METADATA_DIR/."
    for FOLDER in "${PRODUCT_HOME}/etc" "$LOG_DIR" "$MODELS_DIR" "$VIDEOS_METADATA_DIR" "$SNAPSHOTS_METADATA_DIR"; do
        give_folder "$FOLDER" "$MS_USER"
    done
}

# Reserves the number of acumen-ms's user on this machine: while the user acumen-ms has it here, no other
# user gets it, and the folders show that name. The number is the image's. An older image has 101, a number of
# the machine's own users, which is left as it is.
reserve_ms_user() {
    [ "$MS_USER" -ge 1000 ] || return 0
    NUMBER_HOLDER=$(getent passwd "$MS_USER" | cut -d: -f1)
    [ "$NUMBER_HOLDER" != acumen-ms ] || return 0
    if [ -n "$NUMBER_HOLDER" ]; then
        warn "The user ${NUMBER_HOLDER} of this machine has the number ${MS_USER}, which acumen-ms uses too:" \
            "${NUMBER_HOLDER} can change Acumen's files and read its private keys."
    elif REASON=$({ getent group "$MS_USER" || $SUDO groupadd --system --gid "$MS_USER" acumen-ms; } 2>&1 &&
            $SUDO useradd --system --uid "$MS_USER" --gid "$MS_USER" --no-create-home --home-dir /nonexistent \
                --shell /usr/sbin/nologin acumen-ms 2>&1); then
        ok "Made the user acumen-ms (${MS_USER}), who cannot log in: the owner of acumen-ms's folders."
    else
        warn "The user acumen-ms could not be made, so its folders show the number ${MS_USER} as their owner:" \
            "$(echo "$REASON" | tail -n 1)"
    fi
}

# What root owns is closed to the others. There can be millions of pictures and recordings, and on a slow
# disk it takes minutes to look at each, so find must not: it does not open a folder of them without
# subfolders (-links 2), and leaves out the others by a test, because -prune would look each one up.
close_root_folders() {
    IN_HOME="$PRODUCT_HOME/."
    IN_METADATA="$METADATA_DIR/."
    if ! change_found chmod go-w "$PRODUCT_HOME" \
            \( -path "$IN_HOME/etc" -o -path "$IN_HOME/logs" -o -path "$IN_HOME/models" -o -path "$IN_HOME/metadata" \
                -o -path "$IN_HOME/pgdata" \) -prune \
            -o -perm -0002 \
        || ! change_found chmod go-w "$METADATA_DIR" \
            \( -path "$IN_METADATA/videos" -o -path "$IN_METADATA/snapshots" -o -path "$IN_METADATA/pgdata" \) -prune \
            -o \( \( -path "$IN_METADATA/media/*" -o -path "$IN_METADATA/recordings/*" \) -type d -links 2 -prune -o -path "*" \) \
                ! \( \( -path "$IN_METADATA/media/*" -o -path "$IN_METADATA/recordings/*" \) ! -type d \) -perm -0002; then
        warn "Some folders in ${PRODUCT_HOME} could not be closed: every user of this machine can still write there."
    fi
}

# Only acumen-ms reads its private keys: the web page's, in etc/ssl (in certificate.json too), and the
# one that signs links.
protect_private_keys() {
    $SUDO chmod 700 "$SSL_DIR"
    $SUDO find "$SSL_DIR" -type f -exec chmod 600 {} +
    if $SUDO test -e "$LINK_KEY"; then
        $SUDO chmod 600 "$LINK_KEY"
    fi
}

# The language model's settings go to LS_SETTINGS. LS_COMPOSE_PROVIDER and the LS_ variables are what
# compose.yaml gets of them.
save_llm_settings() {
    LS_COMPOSE_PROVIDER=
    if [ "$INSTALL_LS" = no ]; then
        $SUDO rm -f "$LS_SETTINGS"
        return 0
    fi
    write_ls_settings
    if grep -q '/acumen/etc/ls:ro' "$LS_YAML"; then
        LS_COMPOSE_PROVIDER=none
        LS_OLLAMA_URL= LS_LLAMACPP_URL= LS_LLM_API_KEY= LS_LLM_MODEL= LS_LLM_EFFORT=
    else
        # An acumen-ls image from before LS_SETTINGS has them in compose.yaml only.
        LS_COMPOSE_PROVIDER=$LS_LLM_PROVIDER
        export LS_OLLAMA_URL="$LM_OLLAMA_URL" LS_LLAMACPP_URL="$LM_LLAMACPP_URL"
        export LS_LLM_API_KEY="$LM_KEY" LS_LLM_MODEL="$LM_CHOSEN_MODEL" LS_LLM_EFFORT="$LM_EFFORT"
    fi
}

# The Acumen host service, for the settings of this machine that acumen-ms changes: a systemd service
# from the acumen-ms image, whose setup.sh installs it. acumen-ms reaches its socket through the group
# acumen-host. Without it, everything else works. An older acumen-ms image has none.
install_host_service() {
    if ! $SUDO docker run --rm --entrypoint=tar "$MS_IMAGE" -C /opt/aicuda/acumen-ms -cf - host-service > host-service.tar 2>/dev/null; then
        info "This acumen-ms image has no host service: acumen-ms cannot change this machine's settings."
        return 0
    fi
    if tar -xf host-service.tar && $SUDO sh host-service/setup.sh install; then
        cat > "$HOST_YAML" <<EOF
services:
  management:
    group_add:
      - "$(getent group acumen-host | cut -d: -f3)"
    volumes:
      - /run/acumen-host:/run/acumen-host:ro
EOF
        COMPOSE_FILES="$COMPOSE_FILES -f $HOST_YAML"
        ok "The Acumen host service is installed."
    else
        warn "The Acumen host service is not installed: acumen-ms cannot change this machine's settings."
    fi
}

# Dependencies between the products, merged last. Each image's compose.yaml names only its
# own services, so each stays runnable on its own; what one product needs from another is
# described here, and declared below where the product could not start without it:
#
#   product    service     needs
#   acumen-ms  management  timescaledb, healthy, before it starts: declared in its own file,
#                          which holds timescaledb. The LLM service, at ACUMEN_LS_URL: empty
#                          when it is not installed, which turns natural-language search and
#                          Semantic Perception off.
#   acumen-as  analytics   timescaledb, healthy, before it starts, and it restarts with it: it
#                          migrates the results schema on start. acumen-ms's license service
#                          and acumen-ss's streams: it retries until they answer. The LLM
#                          service for Semantic Perception, at ACUMEN_LS_URL as acumen-ms: it
#                          retries until it answers.
#   acumen-ss  streaming   timescaledb, for the cameras: it retries until it answers.
#   acumen-ls  assistant   timescaledb, healthy, before it starts: it searches the results.
#                          The pictures acumen-as writes (MEDIA_ROOT, above) and the table
#                          acumen-as's migration makes: it retries until the table is there.
#                          Its language model (LS_LLM_PROVIDER): Ollama, on this machine or another
#                          machine, the Claude API or OpenRouter, asked again on each call, so
#                          Ollama may start later.
#              ollama      (Ollama on this machine): nothing from the others.
write_dependencies() {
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
    environment:
      ACUMEN_LS_URL: "${LS_URL}"
    depends_on:
      timescaledb:
        condition: service_healthy
        restart: true
        required: true
EOF
    [ "$INSTALL_LS" = yes ] || return 0
    cat >> "$DEPS_YAML" <<'EOF'
  assistant:
    depends_on:
      timescaledb:
        condition: service_healthy
        required: true
EOF
}

write_compose_file() {
    write_dependencies
    # Through a new file, so a merge that fails leaves the last installation's compose.yaml whole:
    # the next run reads from it whether the LLM service is installed.
    if ! LS_LLM_PROVIDER=$LS_COMPOSE_PROVIDER $SUDO $COMPOSE --project-directory "$PRODUCT_HOME" $COMPOSE_FILES -f "$DEPS_YAML" config \
            > compose.yaml.new 2> compose.yaml.err; then
        cat compose.yaml.err >&2
        fail "The products' compose files could not be merged: ${PRODUCT_HOME}/compose.yaml stays as it is."
    fi
    replace_compose_file
    ok "Wrote ${PRODUCT_HOME}/compose.yaml."
    # An installation of 2026-11-29 or 2026-11-30 kept the LLM service's secrets in secrets/ls: the
    # token and the certificate of a language model service, or the Claude API key, which is in
    # LS_SETTINGS now.
    $SUDO rm -rf "$PRODUCT_HOME/secrets/ls"
    $SUDO rmdir "$PRODUCT_HOME/secrets" 2>/dev/null || true
}

# The database stops last and gets two minutes to write what it still holds in memory. Its container may have been
# made with less, 10 seconds until 2027-01-01, in which a busy disk does not get it written.
stop_containers() {
    info "Stopping the running containers, if any"
    DATABASE_CONTAINER=$($SUDO docker ps -q --filter "name=^${PRODUCT_NAME}-timescaledb\$")
    if [ -n "$DATABASE_CONTAINER" ]; then
        $SUDO $COMPOSE stop $($SUDO $COMPOSE config --services | grep -vx timescaledb)
        $SUDO docker stop -t 120 "$DATABASE_CONTAINER" >/dev/null
    fi
    $SUDO $COMPOSE down --remove-orphans
}

start_containers() {
    cd "$PRODUCT_HOME"
    stop_containers
    move_database
    info "Starting the containers"
    # Before they start, acumen-ms gets its folders once more. On a new installation models is empty: Docker
    # fills it from the images when it makes the containers, and gives it the owner it has there. And an older
    # acumen-ms, whose user had another number, may have written files until it stopped.
    $SUDO $COMPOSE up --no-start
    give_ms_folders
    $SUDO $COMPOSE up -d
    ok "The containers are started."
    [ -z "$DATABASE_KEPT" ] \
        || info "The copy of the database from before is still in ${DATABASE_KEPT}. Remove it once Acumen runs well."
}

show_summary() {
    heading "Installation complete"
    detail "Directory" "$PRODUCT_HOME"
    detail "acumen-ms" "$MS_IMAGE"
    detail "acumen-as" "$AS_IMAGE"
    detail "acumen-ss" "$SS_IMAGE"
    if [ "$INSTALL_LS" = yes ]; then
        detail "acumen-ls" "$LS_IMAGE"
        detail "Language model" "$(language_model_text)"
    else
        detail "acumen-ls" "not installed"
    fi
    detail "Container status" "cd ${PRODUCT_HOME} && ${SUDO:+sudo }$COMPOSE ps"
}

# ==================================================================================================
# Main
# ==================================================================================================

main() {
    [ "$#" -eq 0 ] || fail "install.sh takes no arguments: its options are environment variables."
    trap on_exit EXIT
    trap 'on_signal 129' HUP
    trap 'on_signal 130' INT
    trap 'on_signal 143' TERM

    title "Acumen Installer"

    step "Requirements"
    load_options
    check_requirements

    step "Configuration"
    ask_metadata_image
    ask_llm_service
    ask_start_containers

    if [ "$START_CONTAINERS" = no ]; then
        step "Settings"
        change_settings
        return 0
    fi

    step "Directories"
    check_database
    create_metadata_image
    prepare_directories
    enter_work_folder

    step "Images"
    pull_images

    step "Settings"
    plan_database_move
    save_llm_settings
    install_host_service
    write_compose_file
    # Last: from here on, a running acumen-ms whose user has another number cannot write any more.
    set_owners

    step "Containers"
    start_containers
    pull_ollama_model
    check_language_model

    show_summary
}

main "$@"
