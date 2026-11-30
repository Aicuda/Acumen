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

To upgrade or switch versions, run the installer again with the new `IMAGE_TAG`. It replaces the containers and keeps the configuration and data in `PRODUCT_HOME`. Pass the same options as the first installation, such as `OEM` and `IMAGE_PREFIX`: the installer does not remember them, and without `OEM` an OEM installation is replaced by the non-OEM acumen-ms. The LLM service is the exception: the installer finds out whether it is installed and offers to keep it, with its language model (Ollama with its server, the Claude API with its key, or none). See [Installing the LLM service](#installing-the-llm-service).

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
| `LS_LANGUAGE_MODEL` | the installer asks | `ollama`, `claude` or `none`: where the LLM service's language model runs, without asking. See [The language model](#the-language-model). `local` and `remote`, their earlier names, still work. |
| `LS_OLLAMA_URL` | as installed, else `local` | With `LS_LANGUAGE_MODEL=ollama`, the Ollama server: `local` for this machine, or another machine's address, `http://<host>:<port>` (an address alone means port 11434, Ollama's). |
| `LS_CLAUDE_API_KEY` | as installed | With `LS_LANGUAGE_MODEL=claude`, the Anthropic API key for the Claude API. |
| `LS_CLAUDE_MODEL` | as installed, else the LLM service's default | With `LS_LANGUAGE_MODEL=claude`, the Claude model to use, such as `claude-sonnet-5-5`. |
| `START_CONTAINERS` | `yes` | `no`: pull the images and write `compose.yaml`, but stop and start no container. See [Writing compose.yaml without starting the containers](#writing-composeyaml-without-starting-the-containers). |
| `OEM` | empty | OEM build to install. See [OEM installation](#oem-installation). |
| `PRODUCT_HOME` | `/opt/aicuda/acumen` | Host directory for configuration, data, logs and the generated `compose.yaml`. |
| `PRODUCT_NAME` | `acumen` | Prefix of the image names and the container names. |
| `MS_HOST`, `AS_HOST`, `SS_HOST` | this machine | Address of the machine running acumen-ms, acumen-as or acumen-ss. |
| `TIMESCALEDB_IMAGE` | set in the acumen-ms compose file | TimescaleDB image. |

### Writing compose.yaml without starting the containers

With `START_CONTAINERS=no` the installer does everything up to `compose.yaml`, then stops: it pulls the images, writes `compose.yaml` in `PRODUCT_HOME`, and neither stops the running containers nor starts the new ones. Use it to check or change `compose.yaml` first, or to choose when the upgrade happens. The running installation, if any, runs on as it is until you start the new one:

```bash
curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo IMAGE_TAG=1.2.0 START_CONTAINERS=no sh
cd /opt/aicuda/acumen
sudo docker compose down --remove-orphans
sudo docker compose up -d
```

With the language model on this machine, the installer does not pull the model into Ollama either, since that needs Ollama running: after starting the containers, run the `ollama pull` command the installer prints.

## Installing the LLM service

The LLM service, acumen-ls, lets the Review page search in plain language, such as "a white van at the gate yesterday evening", and orders search results by how well the objects match a description. It is optional.

The installer asks whether to install it. It asks even when run as `curl ... | sudo sh`, by reading the answer from the terminal. To answer in advance, for example in a script, set `INSTALL_LS` to `yes` or `no`:

```bash
curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo IMAGE_TAG=1.2.0 INSTALL_LS=yes sh
```

When the installer runs again to upgrade, it finds out whether the LLM service is installed, and Enter keeps it as it is: installed and upgraded, or not installed. With no terminal to ask on (cron, CI, an `ssh` command without `-t`) and no `INSTALL_LS`, it also keeps it as it is, so a new installation has no LLM service.

Without it, acumen-ms offers no natural-language search and leaves the LLM service out of the service health.

The LLM service runs on the same machine as acumen-ms, acumen-as and the database, and listens on 127.0.0.1 only. It needs:

- An NVIDIA GPU, Turing or newer, as acumen-as does. On that GPU, besides analytics, about 3 GB of GPU memory all the time for its image model, which searches by how objects look.
- About 2.5 GB more disk and download than acumen-as alone: the rest of its image, CUDA, Python and PyTorch, is the base the two share (the image `acumen-ai`), stored and downloaded once.

To remove it, answer no when the installer asks, or run the installer with `INSTALL_LS=no`. Its images and the Docker volume of a language model on this machine (`acumen_ollama`, with the default `PRODUCT_HOME`) stay; remove them with `docker image rm` and `docker volume rm` to free the disk.

### The language model

The language model reads plain-language searches (the times, cameras and object types in them) and checks search results by looking at their pictures. The LLM service prepares each of its calls and sends it to the language model itself, which can run in three ways. The installer asks about it after the LLM service, or `LS_LANGUAGE_MODEL` chooses:

- `ollama`: an [Ollama](https://ollama.com) server. The installer asks where it is, or `LS_OLLAMA_URL` says:
  - `local` (the default): on this machine. The installer runs a stock Ollama (`ollama/ollama` from Docker Hub) on 127.0.0.1 only, then pulls the model into Ollama: about 9 GB to download, so the machine needs the internet. The search text and the pictures stay on the machine. The model takes up to about 8 GB of GPU memory more while it is loaded: from a search until 5 minutes after the last one.
  - another machine's address, such as `http://192.168.1.20:11434`: an Ollama server you run, for example on a machine with a larger GPU, shared by several Acumen machines. Nothing more is installed here. Pull the model on that server yourself (`ollama pull qwen3-vl:8b-instruct`, the model the search was evaluated with). After starting the containers, the installer says whether the server answers and has the model. The search text and the pictures of checked results cross your network to the server, in clear over `http://`: Ollama has no login or encryption of its own, so keep the server on a network you trust, or behind an `https://` proxy.
- `claude`: the Claude API, Anthropic's language model service. The search text, the names of the user's cameras and the pictures of checked results go to Anthropic, so use it only where they may leave the site; this machine needs no GPU memory for the language model, but needs the internet, and each search costs API usage on the key's account. Give an Anthropic API key:

  ```bash
  curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo INSTALL_LS=yes LS_LANGUAGE_MODEL=claude LS_CLAUDE_API_KEY=<key> sh
  ```

  Run without `LS_CLAUDE_API_KEY`, the installer asks for the key without showing it. It writes the key into `PRODUCT_HOME/compose.yaml`, which every user of the machine can read, as the containers' settings in `docker inspect` can for every user of Docker, and after starting the containers says whether the Claude API takes it. `LS_CLAUDE_MODEL` picks another model than the LLM service's default.
- `none`: no language model, for a machine whose GPU is too small for one and whose pictures may not leave the site. The Review page still searches by how objects look: a natural-language search matches the whole text against how the objects look, without reading times, cameras or object types from it, and the Review page cannot check the results.

The installer remembers the choice, the Ollama server, the key and the Claude model: when it runs again, Enter keeps them, and so does a run with no terminal to ask on. Set the variables to change them.

### Switching the language model

To switch an installed machine between Ollama and the Claude API, or to none, run the installer again with the new `LS_LANGUAGE_MODEL`, or answer its question with the new choice. Give it the installed version as `IMAGE_TAG` and the options of the first installation, such as `OEM` and `IMAGE_PREFIX`, as for an upgrade: without `IMAGE_TAG` it installs `latest`.

```bash
# To the Claude API
curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo IMAGE_TAG=1.2.0 INSTALL_LS=yes LS_LANGUAGE_MODEL=claude LS_CLAUDE_API_KEY=<key> sh

# To Ollama on this machine
curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo IMAGE_TAG=1.2.0 INSTALL_LS=yes LS_LANGUAGE_MODEL=ollama LS_OLLAMA_URL=local sh
```

The installer stops and starts all the Acumen containers, as for an upgrade.

- From Ollama on this machine to the Claude API (or to none), it removes the Ollama container. Ollama's volume (`acumen_ollama`, with the default `PRODUCT_HOME`) stays, with the model in it, so a switch back to Ollama does not download the model again.
- From the Claude API to Ollama (or to none), it keeps neither the API key nor the Claude model. A later switch back to the Claude API needs `LS_CLAUDE_API_KEY` again, and `LS_CLAUDE_MODEL` again for another model than the default.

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
