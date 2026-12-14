#!/bin/sh
set -eu

for cmd in curl jq; do
	if ! command -v "${cmd}" > /dev/null 2>&1; then
		echo "ERROR: required command '${cmd}' is not installed or not in PATH."
		exit 1
	fi
done

# GitHub repository publishing the releases
REPO="${REPO:-mateusrdp/cosmic-debian}"

# Install COSMIC applications - Yes by default
INSTALL_APPS="${INSTALL_APPS:-1}"

# Keep Debian packages after installation - No by default
KEEP="${KEEP:-0}"

# COSMIC applications
APPS="cosmic-edit cosmic-files cosmic-monitor cosmic-player cosmic-store cosmic-term cosmic-viewer"

tmp_dir=$(mktemp -d -t cosmic-release-XXX)

# Each release holds COSMIC components, apps and the depends Debian lacks.
release_json=$(curl -fsSL "https://api.github.com/repos/${REPO}/releases/latest")

echo "[*] Download .deb files for release $(printf '%s' "${release_json}" | jq -r .tag_name) in directory ${tmp_dir}"

printf '%s' "${release_json}" |
	jq -r '.assets[].browser_download_url' |
	grep -E '(\.deb|/SHA256SUMS)$' |
	while IFS= read -r url; do
		echo "[*] Download $(basename "${url}")"
		curl -fLO --progress-bar "${url}" --output-dir "${tmp_dir}"
	done

# Check downloaded files with SHA256SUMS file
cd "${tmp_dir}"
sha256sum --quiet -c SHA256SUMS

# Move Debian packages for COSMIC apps in a dedicated directory
mkdir -p "${tmp_dir}/apps"
for app in ${APPS}; do
	mv "$(find "${tmp_dir}" -maxdepth 1 -type f -name "${app}_*.deb" -print)" "${tmp_dir}/apps/"
done

echo
echo "[*] Install Debian packages needed as Depends by COSMIC components/apps"
apt install -y accountsservice acpid adduser apt-config-icons apt-config-icons-hidpi \
	apt-config-icons-large apt-config-icons-large-hidpi dbus fd-find fonts-open-sans \
	gettext gnome-keyring iso-codes libegl1 libsecret-1-0 libwayland-server0 \
	network-manager-applet network-manager-openvpn network-manager-openvpn-gnome \
	pulseaudio-utils qalc switcheroo-control xkb-data xwayland \
	flatpak libflatpak0 greetd

echo
echo "[*] Install COSMIC components and depends from directory ${tmp_dir}"
dpkg -i "${tmp_dir}"/*.deb

if [ "${INSTALL_APPS}" -eq 1 ]; then
	echo
	echo "[*] Install COSMIC apps from directory ${tmp_dir}/apps"
	dpkg -i "${tmp_dir}"/apps/*.deb
fi

if [ "${KEEP}" -ne 1 ]; then
	echo
	echo "[*] Remove downloaded Debian packages to install COSMIC"
	rm -rf "${tmp_dir}"
fi
