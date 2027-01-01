## Installation

**Run the local script**
```bash
sudo mkdir -p /opt/aicuda/acumen
cd /opt/aicuda/acumen
sudo wget https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh
sudo chmod +x install.sh
sudo sh install.sh
```

**Run the script from the remote**
```bash
curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo sh
```

## Installing a specific version

By default the installer installs the `latest` version. Set `IMAGE_TAG` to install another version:

```bash
curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo IMAGE_TAG=1.2.0 sh
```

To upgrade or switch versions, run the installer again with the new `IMAGE_TAG`. It replaces the containers and keeps the configuration and data in `PRODUCT_HOME`. Pass the same options as the first installation, such as `OEM` and `IMAGE_PREFIX`: the installer does not remember them, and without `OEM` an OEM installation is replaced by the non-OEM acumen-ms. The LLM service is the exception: the installer finds out whether it is installed and offers to keep it, with its language model (Ollama with its server, the Claude API or OpenRouter with its key and model, or none). See [Installing the LLM service](#installing-the-llm-service).

The installer shows its progress step by step:

1. **Requirements**: it checks that Docker Compose is there.
2. **Configuration**: it asks its questions, about the metadata image (first installation only) and the LLM service. The last one is whether to pull the images and start the containers. It asks nothing after that.

With yes, it goes on with:

3. **Directories**: it makes the folders in `PRODUCT_HOME` and, if asked for, the metadata image.
4. **Images**: it pulls the images.
5. **Settings**: it writes the settings and `compose.yaml`, sets up [the host service](#the-host-service), and gives each folder to [the container that writes to it](#who-owns-the-files).
6. **Containers**: it stops the running containers, moves the database if it is still in [its old folder](#where-the-database-is), starts the containers, checks the language model and lists what is installed.

With no, step 3 is **Settings**, the last one: it only changes the settings, see [Changing the settings without an upgrade](#changing-the-settings-without-an-upgrade).

Each line of the installer starts with its kind: `[INFO]`, `[OK]`, `[INPUT]` (a question), `[WARN]` (the installation goes on) or `[ERROR]` (the installer stops). Lines without one come from Docker and the other programs it runs. Warnings and errors go to the standard error.

If an image of that version can't be found, the installer stops before it touches the running containers.

Before installing an older version, check the database: acumen-as writes no results while the database schema is newer than the version installed.

**Releasing a version**

A version is installable only when acumen-ms, acumen-as and acumen-ss all have images tagged with it, and acumen-ls too for an installation with the LLM service. Push the same git tag, e.g. `1.2.0`, to the Acumen-MS, Acumen-AS, Acumen-SS and Acumen-LS repositories; each pipeline publishes its image with that tag. For an OEM, also run the Acumen-MS pipeline for that tag with the variable `OEM=<oem>`, which publishes `acumen-ms-<oem>:<tag>`.

## Options

Options are environment variables. Put them after `sudo`: `sudo` resets the environment, so variables set before it are dropped.

```bash
sudo IMAGE_PREFIX=192.168.0.5:5000/aicuda IMAGE_TAG=1.2.0 sh install.sh
```

| Variable | Default | Description |
|---|---|---|
| `IMAGE_PREFIX` | `quay.io/aicuda` | Registry and namespace to pull the images from. |
| `IMAGE_TAG` | `latest` | Acumen version to install, used as the tag of the acumen-ms, acumen-as, acumen-ss and acumen-ls images. |
| `MS_IMAGE_TAG`, `AS_IMAGE_TAG`, `SS_IMAGE_TAG`, `LS_IMAGE_TAG` | from `IMAGE_TAG` | Version of one image, to run it at a different version from the others. Overrides `IMAGE_TAG`. |
| `MS_IMAGE`, `AS_IMAGE`, `SS_IMAGE`, `LS_IMAGE` | `<IMAGE_PREFIX>/<PRODUCT_NAME>-ms[-<OEM>]:<MS_IMAGE_TAG>`, and so on | Full reference of one image. Overrides the prefix and the tag. |
| `INSTALL_LS` | the installer asks | `yes` or `no`: install the LLM service, acumen-ls, or not, without asking. See [Installing the LLM service](#installing-the-llm-service). |
| `LS_LLM_PROVIDER` | the installer asks | `ollama`, `llamacpp`, `claude`, `openrouter` or `none`: where the LLM service's language model runs, without asking. See [The language model](#the-language-model). |
| `LS_OLLAMA_URL` | as installed, else `local` | With `LS_LLM_PROVIDER=ollama`, the Ollama server: `local` for this machine, or another machine's address, `http://<host>:<port>` (an address alone means port 11434, Ollama's). |
| `LS_LLAMACPP_URL` | the installer asks, or as installed | With `LS_LLM_PROVIDER=llamacpp`, the llama.cpp server's address, `http://<host>:<port>` (an address alone means port 8080, that of llama.cpp's images; `http://127.0.0.1:<port>` for this machine). |
| `LS_LLM_API_KEY` | the installer asks, or as installed | With `LS_LLM_PROVIDER=claude` or `openrouter`, the Anthropic or OpenRouter API key; with `llamacpp`, the server's key if it was started with `--api-key`, else empty. |
| `LS_LLM_MODEL` | the installer asks with `claude` and `openrouter`; else as installed, else the LLM service's default | The model, such as `claude-sonnet-5-5`, `nvidia/nemotron-3.5-super-vl` or, with `LS_LLM_PROVIDER=ollama`, `qwen3-vl:32b-instruct`. With `llamacpp`, empty: the server's own model. |
| `LS_LLM_EFFORT` | as installed, else the LLM service's default | With `LS_LLM_PROVIDER=claude`, `openrouter` or `llamacpp`, how much the model thinks before it answers: `low`, `medium`, `high`, `xhigh`, `max` or, with `openrouter` and `llamacpp`, `none` (their default). With `llamacpp`, a level other than `none` must be one the model offers. |
| `START_CONTAINERS` | the installer asks; with no terminal, `yes` | `yes`: pull the images, write `compose.yaml` and start the containers. `no`: only change the settings. See [Changing the settings without an upgrade](#changing-the-settings-without-an-upgrade). |
| `OEM` | empty | OEM build to install. See [OEM installation](#oem-installation). |
| `PRODUCT_HOME` | `/opt/aicuda/acumen` | Host directory for configuration, data, logs and the generated `compose.yaml`. |
| `PRODUCT_NAME` | `acumen` | Prefix of the image names and the container names. |
| `MS_HOST`, `AS_HOST`, `SS_HOST` | this machine | Address of the machine running acumen-ms, acumen-as or acumen-ss. |
| `TIMESCALEDB_IMAGE` | set in the acumen-ms compose file | TimescaleDB image. |

### Changing the settings without an upgrade

Answer no to the installer's last question, or set `START_CONTAINERS=no`, to change only the settings of the LLM service. The installer then writes the answers to `etc/ls/settings.json` in `PRODUCT_HOME`, see [Settings that stay through an upgrade](#settings-that-stay-through-an-upgrade). It pulls no image, and stops and starts no container. The options of the first installation, such as `OEM` and `IMAGE_TAG`, are not needed.

- `compose.yaml` changes only when the LLM service, or Ollama on this machine, is added or removed. Only their own lines change then, and where acumen-ms and acumen-as find the LLM service. The file before the change is kept as `compose.yaml.bak`.
- The installer prints what changed, and the command that puts the new settings to use: `sudo docker restart acumen-ls`, and with a changed `compose.yaml` also:

  ```bash
  cd /opt/aicuda/acumen
  sudo docker compose up -d --remove-orphans
  ```

  It restarts only the containers whose settings or images changed.
- With no `compose.yaml` there, the installer stops with an error: answer yes to install Acumen.
- To add the LLM service this way, its image must be on the machine already. To change an LLM service from before these settings, answer yes to upgrade it.
- With Ollama added on this machine, the installer also prints the `ollama pull` command to run after that.

### Settings that stay through an upgrade

The installer writes a new `compose.yaml` each time it installs or upgrades, so a change made in it by hand is lost. It holds the defaults of the containers' settings. These two files in `PRODUCT_HOME` override them and stay:

| File | Overrides the settings of | Written by |
|---|---|---|
| `etc/ms/settings.json` | acumen-ms | acumen-ms: the port of the web page, set in System → Network |
| `etc/ls/settings.json` | acumen-ls, the LLM service | the installer: the language model, its address, model, API key and effort |

Each is a JSON object with the names that `compose.yaml` has under the service's `environment`. A setting that is not in the file keeps the value of `compose.yaml`:

```json
{
  "UI_HTTPS_PORT": 38445
}
```

Other settings can be added by hand; acumen-ms and the installer leave them as they are. They are used from the next start of the container, `sudo docker restart acumen-ms` or `acumen-ls`, whose log names the settings it took from the file. A file that is not valid JSON is not used, and the log says so.

If the web page cannot be reached at the port that was set, put another port in `etc/ms/settings.json`, or remove the line for the default, 38443, and restart acumen-ms.

### Where the database is

The database is in `pgdata` in `PRODUCT_HOME`, apart from the pictures, videos and recordings in `metadata`. Until January 2027 it was in `metadata/pgdata`. The next upgrade moves it, while the containers are stopped:

- Where both folders are on the same disk, this takes a moment. Otherwise the installer copies the database and checks the copy, which can take minutes. The old one stays as `metadata/pgdata.old`; remove it once Acumen runs well.
- The disk of `PRODUCT_HOME` needs room for the database and 5 GB more. Without it, the installer says so and goes on with the database where it is. The next run tries again.
- A link stays at `metadata/pgdata`, so that older versions and older installers still find the database. Leave it there.
- To have the database on a disk of its own, stop the containers, move `pgdata` there and put a link to it in its place. The installer keeps such a link.

### Who owns the files

Each folder in `PRODUCT_HOME` belongs to the user of the container that writes to it. Other users of the machine can read most files but change none, so use `sudo` to edit one:

| Folder or file | Owner |
|---|---|
| `etc`, `logs`, `models`, and in `metadata`: `videos`, `snapshots` | acumen-ms (user 61001) |
| `pgdata`, the database | TimescaleDB (user 1000); nobody else can read it |
| `metadata/media`, the pictures, and `metadata/recordings` | root: acumen-as and acumen-ss run as root |
| `compose.yaml`, `install.sh` | root |

- The installer makes the user `acumen-ms` with the number 61001 on the machine, so that no other user gets that number. Nobody can log in as `acumen-ms`. If another user already has the number, the installer goes on with a warning that names that user, who can then change these files too.
- Older acumen-ms images run as user 101, a number of the system's own users. With such an image the folders belong to 101, and no user is made. The upgrade to a newer image changes the owner.
- Only root and acumen-ms can read the private keys: those of the web page in `etc/ssl`, and `etc/link-signing.key`. Only root and the LLM service can read `etc/ls/settings.json`.
- The installer sets the owners each time it installs or upgrades. Earlier installers let every user of the machine change every file (mode 777); the next upgrade ends that. It closes the folders of the pictures and recordings, but leaves the files in them as they are, because there can be millions.
- On a disk where owners cannot be set, such as some network shares, a folder that every user can write to stays so, with a warning. If acumen-ms could not write there, the installer stops before it touches the running containers.

## The host service

acumen-ms runs in a container and cannot change the settings of the machine itself. For that, the installer sets up a small systemd service from the acumen-ms image, `acumen-host`. Today it changes the machine's network settings (System → Network) and its clock, kept by NTP or set by hand (System → Time), and restarts Acumen's containers (System → Upgrade & Reset). It runs as root and carries out a fixed list of operations, no other commands. Only root and members of the group `acumen-host` can call it; the installer gives that group to the acumen-ms container.

It needs systemd and the package `python3-dbus`. The network settings also need Netplan and `python3-yaml`. The clock needs systemd-timesyncd, or chrony with the folder `/etc/chrony/sources.d`; Ubuntu has one of the two. Without them the installation goes on, everything else works, and the page says why it cannot change the settings.

To remove it:

```bash
sudo sh /usr/local/lib/acumen/host-service/setup.sh remove
```

What was set with it stays: the network settings, and the NTP server in `/etc/systemd/timesyncd.conf.d/zz-acumen.conf` or `/etc/chrony/sources.d/acumen.sources`. The next run of the installer sets the service up again.

## Installing the LLM service

The LLM service, acumen-ls, lets the Review page search in plain language, such as "a white van at the gate yesterday evening", and orders search results by how well the objects match a description. Semantic Perception, the analytics that find what the user describes, such as "a person lying on the ground", also run on it and need a language model. It is optional.

The installer asks whether to install it. It asks even when run as `curl ... | sudo sh`, by reading the answer from the terminal. To answer in advance, for example in a script, set `INSTALL_LS` to `yes` or `no`:

```bash
curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo IMAGE_TAG=1.2.0 INSTALL_LS=yes sh
```

When the installer runs again to upgrade, it finds out whether the LLM service is installed, and Enter keeps it as it is: installed and upgraded, or not installed. With no terminal to ask on (cron, CI, an `ssh` command without `-t`) and no `INSTALL_LS`, it also keeps it as it is, so a new installation has no LLM service.

Without it, acumen-ms offers no natural-language search and leaves the LLM service out of the service health, and Semantic Perception tasks can be set up but not turned on.

The LLM service runs on the same machine as acumen-ms, acumen-as and the database, and listens on 127.0.0.1 only. It needs:

- An NVIDIA GPU, Turing or newer, as acumen-as does. On that GPU, besides analytics, about 3 GB of GPU memory all the time for its image model, which searches by how objects look.
- About 2.5 GB more disk and download than acumen-as alone: the rest of its image, CUDA, Python and PyTorch, is the base the two share (the image `acumen-ai`), stored and downloaded once.

To remove it, answer no when the installer asks, or run the installer with `INSTALL_LS=no`. Its settings, with the API key, go with it. Its images and the Docker volume of a language model on this machine (`acumen_ollama`, with the default `PRODUCT_HOME`) stay; remove them with `docker image rm` and `docker volume rm` to free the disk.

### The language model

The language model reads plain-language searches (the times, cameras and object types in them) and checks search results by looking at their pictures. The LLM service prepares each of its calls and sends it to the language model itself, which can run in these ways. The installer asks about it after the LLM service, or `LS_LLM_PROVIDER` chooses:

- `ollama`: an [Ollama](https://ollama.com) server. The installer asks where it is, or `LS_OLLAMA_URL` says:
  - `local` (the default): on this machine. The installer runs a stock Ollama (`ollama/ollama` from Docker Hub) on 127.0.0.1 only, then pulls the model into Ollama: about 9 GB to download, so the machine needs the internet. The search text and the pictures stay on the machine. The model takes up to about 8 GB of GPU memory more while it is loaded: from a search until 5 minutes after the last one.
  - another machine's address, such as `http://192.168.1.20:11434`: an Ollama server you run, for example on a machine with a larger GPU, shared by several Acumen machines. Nothing more is installed here. Pull the model on that server yourself (`ollama pull qwen3-vl:8b-instruct`, the model the search was evaluated with). After starting the containers, the installer says whether the server answers and has the model. The search text and the pictures of checked results cross your network to the server, in clear over `http://`: Ollama has no login or encryption of its own, so keep the server on a network you trust, or behind an `https://` proxy.

  `LS_LLM_MODEL` names another model for Ollama: it must read pictures and answer without thinking first, and the search was not evaluated with it. The installer pulls it when Ollama is on this machine.
- `llamacpp`: a [llama.cpp](https://github.com/ggml-org/llama.cpp) server (`llama-server`) that you run and start with the model, on this machine or another one, for example with a larger model on a GPU of its own. The installer asks for its address, or `LS_LLAMACPP_URL` gives it: `http://<host>:<port>`, and `http://127.0.0.1:<port>` for a server on this machine. Nothing is installed for it. The model must read pictures (start the server with the model's vision projector, `--mmproj`, or with `-hf`, which fetches it). llama-server keeps its model loaded: on this machine, start it with `--fit-target <MiB>` so that it leaves the analytics enough GPU memory. For a server started with `--api-key`, give the key (`LS_LLM_API_KEY`); the installer asks for it without showing it, and Enter means none. After starting the containers, the installer says whether the server answers and which model it serves. The search text and the pictures of checked results cross your network to the server, in clear over `http://`.

  ```bash
  curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo INSTALL_LS=yes LS_LLM_PROVIDER=llamacpp LS_LLAMACPP_URL=http://192.168.1.20:8080 sh
  ```

  Qwen4-35B-A3B read 95 % of the evaluation's searches right through a llama.cpp server, in about 1 s a search.
- `claude`: the Claude API, Anthropic's language model service. The search text, the names of the user's cameras and the pictures of checked results go to Anthropic, so use it only where they may leave the site; this machine needs no GPU memory for the language model, but needs the internet, and each search costs API usage on the key's account. Give an Anthropic API key:

  ```bash
  curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo INSTALL_LS=yes LS_LLM_PROVIDER=claude LS_LLM_API_KEY=<key> sh
  ```

  Run without `LS_LLM_API_KEY`, the installer asks for the key without showing it. It writes the key into `PRODUCT_HOME/etc/ls/settings.json`, which only root and the LLM service can read, and after starting the containers says whether the Claude API takes it. Run without `LS_LLM_MODEL`, it lists the models the key can use, with a price tier, and asks for one.
- `openrouter`: [OpenRouter](https://openrouter.ai), which runs the models of many companies behind one API key. The search text, the names of the user's cameras and the pictures of checked results go to OpenRouter and to the company that runs the model, which may keep them, so use it only where they may leave the site. It needs the internet and no GPU memory, as the Claude API does:

  ```bash
  curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo INSTALL_LS=yes LS_LLM_PROVIDER=openrouter LS_LLM_API_KEY=<key> sh
  ```

  The installer asks for the key as for the Claude API, and keeps it in the same place. Run without `LS_LLM_MODEL`, it lists the models that can be used (they read pictures and keep to an answer format) with a price tier (`FREE`, `low`, `medium`, `high` or `very high`), and asks for one: a number from the list, or a word to search all of them. Free models share 50 requests a day, 1,000 once the account has bought $10 of credit, and the companies that run them may train on what they are sent. The models marked `evaluated` are those the search was evaluated with, not always through OpenRouter.
- `none`: no language model, for a machine whose GPU is too small for one and whose pictures may not leave the site. The Review page still searches by how objects look: a natural-language search matches the whole text against how the objects look, without reading times, cameras or object types from it, and the Review page cannot check the results.

The installer remembers the choice, the Ollama or llama.cpp server, the key, the model and how much it thinks: when it runs again, Enter keeps them, and so does a run with no terminal to ask on. Set the variables to change them.

### Switching the language model

Run the installer again and answer its questions with the new choice; Enter keeps the present setting. Answer no to the last question to change only the settings, see [Changing the settings without an upgrade](#changing-the-settings-without-an-upgrade). The variables answer the questions in advance:

```bash
# To the Claude API
sudo START_CONTAINERS=no LS_LLM_PROVIDER=claude LS_LLM_API_KEY=<key> sh install.sh

# To OpenRouter, with a model named
sudo START_CONTAINERS=no LS_LLM_PROVIDER=openrouter LS_LLM_API_KEY=<key> LS_LLM_MODEL=nvidia/nemotron-3.5-super-vl sh install.sh

# To Ollama on this machine
sudo START_CONTAINERS=no LS_LLM_PROVIDER=ollama LS_OLLAMA_URL=local sh install.sh

# To a llama.cpp server on another machine
sudo START_CONTAINERS=no LS_LLM_PROVIDER=llamacpp LS_LLAMACPP_URL=http://192.168.1.20:8080 sh install.sh
```

On a terminal, the installer still asks for what is not given, such as whether to keep the LLM service. With no terminal, what is not given stays as it is.

- To Ollama on this machine: the first time, Ollama and its model are downloaded when the new settings are put to use, about 9 GB.
- From Ollama on this machine to another choice: the Ollama container is removed. Ollama's volume (`acumen_ollama`, with the default `PRODUCT_HOME`) stays, with the model in it, so a switch back downloads nothing again.
- From the Claude API or OpenRouter to another choice: the API key and the model are not kept. A switch back needs them again.

Before switching to the Claude API, give the API key's organization credit in the Claude Console (Settings, Billing). Usage credits of a Claude plan (the Claude apps, Claude Code) do not pay for the API. The installer's check after starting the containers shows that the Claude API takes the key, not that the account has credit: an account without credit shows only when the first search fails.

## OEM installation

Set `OEM` to install an OEM build. Supported values: `anasystem`.

```bash
curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo IMAGE_TAG=1.2.0 OEM=anasystem sh
```

Only acumen-ms has OEM images. With `OEM`, acumen-ms is pulled from the OEM's own repository, `acumen-ms-<OEM>`, with the same `IMAGE_TAG`: `acumen-ms-anasystem:latest`, or `acumen-ms-anasystem:1.2.0` with `IMAGE_TAG=1.2.0`. acumen-as and acumen-ss are the same images as for a non-OEM installation.

Keep `PRODUCT_NAME=acumen` for an OEM installation. The image names are built from it, and there are no `anasystem-as` or `anasystem-ss` images.

The license file must be issued for the OEM's license product and imported as that product.

**Adding an OEM**

1. Publish acumen-ms images for the OEM as `acumen-ms-<oem>`: run the Acumen-MS pipeline with the variable `OEM=<oem>`.
2. Add the OEM to the supported values above.
