# LXCA

Automated installation of [Lenovo XClarity Administrator (LXCA)](https://datacentersupport.lenovo.com/us/en/solutions/lnvo-lxcaupd) on Docker using a `macvlan` network.

## Prerequisites

- **OS / Architecture:** `x86_64` Ubuntu or Debian (automatic Docker installation detects Ubuntu/Debian via `/etc/os-release`; other distros work if Docker and the Docker Compose v2 plugin are already installed).
- **Privileges:** Run as `root` (or via `sudo`).
- **Network:** A free static IPv4 address on the target LAN/VLAN subnet.

## Quick Start

Create a directory for your LXCA deployment, download the installer, and run it as `root`:

```bash
mkdir -p ~/lxca && cd ~/lxca
curl -fsSLO https://raw.githubusercontent.com/echovang/lxca/main/installlxca.sh
sudo bash installlxca.sh
```

The script will:

1. Check for (and optionally install) Docker Engine and the Docker Compose v2 plugin (`docker compose`).
2. Download `docker-compose.yml` if one is not already present in the working directory (preserving any local edits you make).
3. Prompt for a Docker `macvlan` network name (default: `mymacvlan`), reusing it if it already exists or creating it from the parent interface (including VLAN sub-interfaces such as `eth0.100`), subnet, and gateway you provide.
4. Prompt for the container name and static IPv4 address, writing a per-instance `<container_name>.env` file so multiple LXCA instances can coexist in the same directory.
5. Download the official Lenovo LXCA container archive, verify its SHA-256 checksum, load the image into Docker, and start the container.

> **Tip:** If you want to customize `docker-compose.yml` (for example, adding bind mounts or changing `LXCA_IMAGE`) before the container starts, download or edit `docker-compose.yml` first, or stop the script at the network prompt, edit `docker-compose.yml`, and re-run `sudo bash installlxca.sh`.

## Managing Instances

Because each deployment writes its own `<container_name>.env` file and Compose project name, you can deploy additional LXCA containers on the same `macvlan` network by re-running `sudo bash installlxca.sh` with a new container name and IP address.

Use the matching `-p` and `--env-file` flags to manage an instance:

```bash
# View logs
docker compose -p lxca1 --env-file lxca1.env logs -f

# Stop or start an instance
docker compose -p lxca1 --env-file lxca1.env stop
docker compose -p lxca1 --env-file lxca1.env up -d

# Remove the container (keeps named Docker volumes)
docker compose -p lxca1 --env-file lxca1.env down
```

## Inline Macvlan Example

By default, [docker-compose.yml](docker-compose.yml) attaches to an external `macvlan` network so multiple LXCA instances can share it. If you prefer Compose to create the `macvlan` network inline, see [examples/compose-create-network.yml](examples/compose-create-network.yml).

## Image Provenance & Updates

- **Source:** Official Lenovo XClarity Administrator container image downloads are published at <https://datacentersupport.lenovo.com/us/en/solutions/lnvo-lxcaupd>.
- **Default image:** `installlxca.sh` downloads `lenovo/lxca:4.0.0-264` directly from `download.lenovo.com` and verifies it against Lenovo's published SHA-256 checksum before running `docker load`.
- **Using a newer image:** Newer LXCA releases (4.1+) may require signing in to Lenovo Support to download and may have updated Compose requirements. After loading a newer image manually with `docker load -i <archive.tar.gz>`, you can override the image tag by setting `LXCA_IMAGE` in your `<container_name>.env` file (for example, `LXCA_IMAGE=lenovo/lxca:<version>`).

## Macvlan Caveats

- **Host-to-container isolation:** By design in Linux `macvlan`, the Docker host cannot communicate directly with containers on a `macvlan` network over the same parent interface. Access LXCA (`https://<ADDRESS>`) from another machine on the network, or configure a `macvlan` shim interface on the host if local host access is required.
- **Running inside a VM (ESXi, Hyper-V, Proxmox, etc.):** Because each `macvlan` container gets its own MAC address, the hypervisor virtual switch / vNIC must allow **Promiscuous Mode** and **Forged Transmits** (or **MAC Address Spoofing** on Hyper-V), otherwise traffic to and from the LXCA container will be dropped.

## Additional Documentation

- Lenovo LXCA Docker installation & IPv6 guide: <https://sysmgt.lenovofiles.com/help/topic/com.lenovo.lxca.doc/setup_vm_physicallyseparatenetwork_step6_installlxca_docker.html?cp=1_5_0_1_1_5_2>
