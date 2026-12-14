#!/bin/sh
# Prepares the upstream source tree in src/ for a Debian unstable build.
#
# Runs inside the build container as build-deb-action's setup hook, from the
# workspace root, before build dependencies are installed so it can edit
# Build-Depends. Inputs come from the step environment:
#   SOURCE_NAME      entry name in config/sources.json
#   SOURCE_KIND      "epoch" (versioned by COSMIC epoch) or "depends" (own version)
#   PACKAGE_VERSION  Debian version for epoch sources, e.g. 1.12.0 or 1.12.0+b1
#   EPOCH            upstream COSMIC epoch, e.g. 1.12.0
#   DEBFULLNAME, DEBEMAIL  changelog maintainer identity
set -eu

workspace=$(pwd)
debian_dir="$workspace/src/debian"
relations="$workspace/scripts/debian-relations.pl"

# Build dependencies aren't installed yet: get the dpkg and debhelper tools used
# below. Build-dependency resolution installs the same versions afterwards.
apt-get update -qq
DEBIAN_FRONTEND=noninteractive apt-get install -qq --no-install-recommends dpkg-dev debhelper >/dev/null

# Some upstream repositories commit build leftovers (e.g. adw-gtk3's
# debian/files) that dpkg-buildpackage --no-pre-clean would reuse. dh_clean
# removes debhelper state without running upstream's clean target.
(cd "$workspace/src" && dh_clean)

# Upstream packaging vendors crates; building straight from crates.io avoids
# needing vendor.tar. Pre-clean (where vendoring runs) is skipped via
# dpkg-buildpackage --no-pre-clean, but VENDOR is also read by some build
# targets (e.g. cosmic-workspaces), hence these two edits.
sed -i \
	-e 's/VENDOR ?= 1/VENDOR ?= 0/' \
	-e 's/build-vendored/build-release/' \
	"$debian_dir/rules"

# Relations: apply per-source edits and pins; relax runtime ones to lower bounds.
perl "$relations" control "$workspace/config" "$SOURCE_NAME" "$debian_dir/control"

# dh_shlibdeps writes generated dependencies to *.substvars during the build, so
# relax those right before dh_gencontrol consumes them. execute_before_* needs
# debhelper compat >= 10; the older sources are data-only packages without
# generated library dependencies, and collect-packages.sh still checks them.
compat=$(cd "$workspace/src" && dh_assistant active-compat-level |
	perl -MJSON::PP -0777 -ne 'print decode_json($_)->{"active-compat-level"}')
if [ "$compat" -ge 10 ]; then
	cat >>"$debian_dir/rules" <<EOF

execute_before_dh_gencontrol:
	perl $relations substvars debian/*.substvars
EOF
fi

if [ "$SOURCE_KIND" = epoch ]; then
	# Every epoch package carries the same version so releases and the APT
	# repository move in lockstep, whatever version upstream's changelog has.
	cd "$workspace/src"
	if [ "$(dpkg-parsechangelog --show-field Version)" != "$PACKAGE_VERSION" ]; then
		source_package=$(dpkg-parsechangelog --show-field Source)
		{
			printf '%s (%s) unstable; urgency=medium\n\n' "$source_package" "$PACKAGE_VERSION"
			printf '  * Build of COSMIC epoch-%s for Debian unstable.\n\n' "$EPOCH"
			printf ' -- %s <%s>  %s\n\n' "$DEBFULLNAME" "$DEBEMAIL" "$(date -R)"
			cat debian/changelog
		} >debian/changelog.new
		mv debian/changelog.new debian/changelog
	fi
	dpkg-parsechangelog | head -n 8
fi
