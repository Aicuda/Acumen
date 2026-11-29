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

To upgrade or switch versions, run the installer again with the new `IMAGE_TAG`. It replaces the containers and keeps the configuration and data in `PRODUCT_HOME`. Pass the same options as the first installation, such as `OEM` and `IMAGE_PREFIX`: the installer does not remember them, and without `OEM` an OEM installation is replaced by the non-OEM acumen-ms. The LLM service is the exception: the installer finds out whether it is installed and offers to keep it. See [Installing the LLM service](#installing-the-llm-service).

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
| `OEM` | empty | OEM build to install. See [OEM installation](#oem-installation). |
| `PRODUCT_HOME` | `/opt/aicuda/acumen` | Host directory for configuration, data, logs and the generated `compose.yaml`. |
| `PRODUCT_NAME` | `acumen` | Prefix of the image names and the container names. |
| `MS_HOST`, `AS_HOST`, `SS_HOST` | this machine | Address of the machine running acumen-ms, acumen-as or acumen-ss. |
| `TIMESCALEDB_IMAGE` | set in the acumen-ms compose file | TimescaleDB image. |

## Installing the LLM service

The LLM service, acumen-ls, lets the Review page search in plain language, such as "a white van at the gate yesterday evening", and orders search results by how well the objects match a description. It is optional.

The installer asks whether to install it. It asks even when run as `curl ... | sudo sh`, by reading the answer from the terminal. To answer in advance, for example in a script, set `INSTALL_LS` to `yes` or `no`:

```bash
curl -fsSL https://raw.githubusercontent.com/Aicuda/Acumen/refs/heads/main/install.sh | sudo IMAGE_TAG=1.2.0 INSTALL_LS=yes sh
```

When the installer runs again to upgrade, it finds out whether the LLM service is installed, and Enter keeps it as it is: installed and upgraded, or not installed. With no terminal to ask on (cron, CI, an `ssh` command without `-t`) and no `INSTALL_LS`, it also keeps it as it is, so a new installation has no LLM service.

Without it, acumen-ms offers no natural-language search and leaves the LLM service out of the service health.

The LLM service runs on the same machine as acumen-ms, acumen-as and the database, and listens on 127.0.0.1 only. It needs:

- An NVIDIA GPU, Turing or newer, as acumen-as does. On that GPU, besides analytics, about 3 GB of GPU memory all the time for its image model, and about 8 GB more while its language model is loaded: from a search until 5 minutes after the last one.
- About 27 GB of disk for its image (about 12 GB to download), which carries both models. Nothing is downloaded at run time, so a machine without internet can run it.

To remove it, answer no when the installer asks, or run the installer with `INSTALL_LS=no`. Its image and its Docker volume (`acumen_ollama`, with the default `PRODUCT_HOME`) stay; remove them with `docker image rm` and `docker volume rm` to free the disk.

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
