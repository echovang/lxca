#!/bin/bash
set -euo pipefail

CLEANUP_FILES=()
cleanup() {
    local f
    if [ "${#CLEANUP_FILES[@]}" -gt 0 ]; then
        for f in "${CLEANUP_FILES[@]}"; do
            rm -f "${f}"
        done
    fi
}
trap cleanup EXIT

is_valid_ipv4() {
    local ip="$1"
    local IFS='.'
    local -a octets
    local octet

    if [[ ! "${ip}" =~ ^([0-9]{1,3}\.){3}[0-9]{1,3}$ ]]; then
        return 1
    fi

    read -ra octets <<< "${ip}"
    if [ "${#octets[@]}" -ne 4 ]; then
        return 1
    fi

    for octet in "${octets[@]}"; do
        if [[ "${octet}" =~ ^0[0-9]+$ ]]; then
            return 1
        fi
        if [ "${octet}" -lt 0 ] || [ "${octet}" -gt 255 ]; then
            return 1
        fi
    done
    return 0
}

is_valid_cidr() {
    local cidr="$1"
    local ip prefix

    if [[ ! "${cidr}" =~ ^([^/]+)/([0-9]{1,2})$ ]]; then
        return 1
    fi

    ip="${BASH_REMATCH[1]}"
    prefix="${BASH_REMATCH[2]}"

    if [[ "${prefix}" =~ ^0 ]]; then
        return 1
    fi

    if ! is_valid_ipv4 "${ip}"; then
        return 1
    fi

    if [ "${prefix}" -lt 1 ] || [ "${prefix}" -gt 32 ]; then
        return 1
    fi
    return 0
}

is_valid_container_name() {
    local name="$1"
    [[ "${name}" =~ ^[a-z0-9][a-z0-9_-]*$ ]]
}

is_valid_network_name() {
    local name="$1"
    [[ "${name}" =~ ^[a-zA-Z0-9][a-zA-Z0-9_.-]*$ ]]
}

is_valid_parent_interface() {
    local iface="$1"
    shift
    local candidate base vlan

    if [ -z "${iface}" ]; then
        return 1
    fi

    for candidate in "$@"; do
        if [ "${iface}" = "${candidate}" ]; then
            return 0
        fi
    done

    # Allow 802.1Q VLAN sub-interfaces (e.g., eth0.100) for an existing base interface
    if [[ "${iface}" =~ ^([^.]+)\.([1-9][0-9]{0,3})$ ]]; then
        base="${BASH_REMATCH[1]}"
        vlan="${BASH_REMATCH[2]}"
        if [ "${vlan}" -ge 1 ] && [ "${vlan}" -le 4094 ]; then
            for candidate in "$@"; do
                if [ "${base}" = "${candidate}" ]; then
                    return 0
                fi
            done
        fi
    fi

    return 1
}

if [ "${EUID}" -ne 0 ]; then
    echo "Error: This script must be run as root (e.g., sudo bash $0)." >&2
    exit 1
fi

if ! command -v docker >/dev/null 2>&1; then
    read -r -p "Docker is not installed. Would you like to install it? (y/n): " install_docker

    if [[ "${install_docker}" =~ ^[Yy]$ ]]; then
        if [ ! -r /etc/os-release ]; then
            echo "Error: Cannot detect Linux distribution (/etc/os-release not found)." >&2
            exit 1
        fi

        # shellcheck source=/dev/null
        distro_id=$(. /etc/os-release && echo "${ID:-}")
        # shellcheck source=/dev/null
        distro_codename=$(. /etc/os-release && echo "${VERSION_CODENAME:-}")

        if [ "${distro_id}" != "ubuntu" ] && [ "${distro_id}" != "debian" ]; then
            echo "Error: Unsupported distribution '${distro_id}'. Automatic Docker installation supports Ubuntu and Debian." >&2
            exit 1
        fi
        if [ -z "${distro_codename}" ]; then
            echo "Error: Could not determine VERSION_CODENAME from /etc/os-release." >&2
            exit 1
        fi

        apt-get update
        apt-get install -y ca-certificates curl gnupg

        install -m 0755 -d /etc/apt/keyrings
        curl -fsSL "https://download.docker.com/linux/${distro_id}/gpg" | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
        chmod a+r /etc/apt/keyrings/docker.gpg

        printf 'deb [arch=%s signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/%s %s stable\n' \
            "$(dpkg --print-architecture)" "${distro_id}" "${distro_codename}" \
            > /etc/apt/sources.list.d/docker.list

        apt-get update
        apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin

        if [ -n "${SUDO_USER:-}" ] && [ "${SUDO_USER}" != "root" ]; then
            groupadd -f docker
            usermod -aG docker "${SUDO_USER}"
            echo "Added '${SUDO_USER}' to the 'docker' group (log out and back in for this to take effect)."
        fi
    else
        echo "Skipping Docker installation."
    fi
else
    echo "Docker is already installed."
fi

if ! command -v docker >/dev/null 2>&1; then
    echo "Error: Docker not found. Please install Docker and try again." >&2
    exit 1
fi

if ! docker compose version >/dev/null 2>&1; then
    read -r -p "Docker Compose v2 plugin is not installed. Would you like to install it? (y/n): " install_docker_compose

    if [[ "${install_docker_compose}" =~ ^[Yy]$ ]]; then
        apt-get update
        apt-get install -y docker-compose-plugin
    else
        echo "Skipping Docker Compose installation."
    fi
else
    echo "Docker Compose v2 plugin is already installed."
fi

if ! docker compose version >/dev/null 2>&1; then
    echo "Error: Docker Compose v2 plugin not found. Please install 'docker-compose-plugin' and try again." >&2
    exit 1
fi

COMPOSE_URL="https://raw.githubusercontent.com/echovang/lxca/main/docker-compose.yml"
if [ -f "docker-compose.yml" ]; then
    echo "Using existing docker-compose.yml in $(pwd)."
else
    echo "Downloading docker-compose.yml..."
    tmp_compose="$(mktemp ./docker-compose.yml.XXXXXX)"
    CLEANUP_FILES+=("${tmp_compose}")
    curl -fsSL "${COMPOSE_URL}" -o "${tmp_compose}"
    chmod 0644 "${tmp_compose}"
    mv "${tmp_compose}" docker-compose.yml
fi

DEFAULT_NETWORK_NAME="mymacvlan"
while true; do
    read -r -p "Enter the Docker macvlan network name [${DEFAULT_NETWORK_NAME}]: " NETWORKNAME
    NETWORKNAME="${NETWORKNAME:-${DEFAULT_NETWORK_NAME}}"
    if is_valid_network_name "${NETWORKNAME}"; then
        break
    fi
    echo "Invalid network name '${NETWORKNAME}'. Use alphanumeric characters, '.', '_', or '-' (starting with alphanumeric)."
done

if docker network inspect "${NETWORKNAME}" >/dev/null 2>&1; then
    existing_driver=$(docker network inspect --format '{{.Driver}}' "${NETWORKNAME}")
    if [ "${existing_driver}" != "macvlan" ]; then
        echo "Error: Docker network '${NETWORKNAME}' already exists with driver '${existing_driver}' (expected 'macvlan')." >&2
        exit 1
    fi
    echo "Using existing macvlan network '${NETWORKNAME}'."
else
    mapfile -t host_interfaces < <(ip -o link show | awk -F': ' '{print $2}' | sed 's/@.*//')
    echo "Available network interfaces:"
    printf '  %s\n' "${host_interfaces[@]}"

    while true; do
        read -r -p "Enter the parent network interface (e.g., eth0 or eth0.100): " parent_interface
        if is_valid_parent_interface "${parent_interface}" "${host_interfaces[@]}"; then
            break
        fi
        echo "Invalid parent interface '${parent_interface}'. Choose a listed interface or a valid VLAN sub-interface (<iface>.<1-4094>)."
    done

    while true; do
        read -r -p "Enter the subnet for the macvlan network (e.g., 192.168.1.0/24): " subnet
        if is_valid_cidr "${subnet}"; then
            break
        fi
        echo "Invalid CIDR subnet '${subnet}'. Expected format like 192.168.1.0/24."
    done

    while true; do
        read -r -p "Enter the gateway for the macvlan network (e.g., 192.168.1.1): " gateway
        if is_valid_ipv4 "${gateway}"; then
            break
        fi
        echo "Invalid IPv4 gateway '${gateway}'. Expected format like 192.168.1.1."
    done

    echo "Creating macvlan network '${NETWORKNAME}'..."
    docker network create -d macvlan \
        --subnet="${subnet}" \
        --gateway="${gateway}" \
        -o parent="${parent_interface}" \
        "${NETWORKNAME}"
fi

while true; do
    read -r -p "Enter the LXCA container name (lowercase letters, digits, '-', '_'): " CONTAINER_NAME
    if is_valid_container_name "${CONTAINER_NAME}"; then
        break
    fi
    echo "Invalid container name '${CONTAINER_NAME}'. Use lowercase alphanumeric characters, '-', or '_' (starting with a lowercase letter or digit)."
done

while true; do
    read -r -p "Enter the IP address for LXCA (e.g., 192.168.1.50): " ADDRESS
    if is_valid_ipv4 "${ADDRESS}"; then
        break
    fi
    echo "Invalid IPv4 address '${ADDRESS}'. Expected format like 192.168.1.50."
done

ENV_FILE="${CONTAINER_NAME}.env"
if [ -f "${ENV_FILE}" ]; then
    read -r -p "Environment file '${ENV_FILE}' already exists. Overwrite it? (y/N): " overwrite_env
    if [[ ! "${overwrite_env}" =~ ^[Yy]$ ]]; then
        echo "Aborted without modifying '${ENV_FILE}'."
        exit 1
    fi
fi

cat > "${ENV_FILE}" <<EOF
CONTAINER_NAME=${CONTAINER_NAME}
ADDRESS=${ADDRESS}
NETWORKNAME=${NETWORKNAME}
EOF
echo "Created environment file '${ENV_FILE}'."

# Image location: https://datacentersupport.lenovo.com/us/en/solutions/lnvo-lxcaupd
IMAGE_URL="https://download.lenovo.com/servers/mig/2023/02/27/56998/lnvgy_sw_lxca_container_264-4.0.0_anyos_noarch.tar.gz"
FILE_NAME="lnvgy_sw_lxca_container_264-4.0.0_anyos_noarch.tar.gz"
IMAGE_SHA256="4d2bc11a962933a0c780d25492683a60d99b9b96c17cd6ae00708b549c7ec82a"
IMAGE_NAME="lenovo/lxca"
IMAGE_TAG="4.0.0-264"

if docker image inspect "${IMAGE_NAME}:${IMAGE_TAG}" >/dev/null 2>&1; then
    echo "Docker image ${IMAGE_NAME}:${IMAGE_TAG} already exists. Skipping download and load."
else
    CLEANUP_FILES+=("${FILE_NAME}")
    echo "Downloading ${FILE_NAME}..."
    curl -fL --progress-bar "${IMAGE_URL}" -o "${FILE_NAME}"

    echo "Verifying SHA-256 checksum..."
    echo "${IMAGE_SHA256}  ${FILE_NAME}" | sha256sum -c -

    echo "Loading the image into Docker..."
    docker load -i "${FILE_NAME}"

    echo "Cleaning up the downloaded archive..."
    rm -f "${FILE_NAME}"
fi

echo "Creating LXCA container '${CONTAINER_NAME}'..."
COMPOSE_HTTP_TIMEOUT=300 docker compose -p "${CONTAINER_NAME}" --env-file "${ENV_FILE}" up -d

echo "Done."
echo "Please allow a few minutes for LXCA to initialize."
echo "Access LXCA at https://${ADDRESS}"
echo "Manage this instance with: docker compose -p ${CONTAINER_NAME} --env-file ${ENV_FILE} <logs|stop|down|up -d>"
