#!/bin/sh
# Copies the built packages that config/sources.json doesn't exclude from out/
# to packages/, then checks they only depend on lower bounds or evidence-backed
# pins. out/ is written by the root-owned build container, so files are copied
# rather than deleted in place.
#
# Environment: SOURCE_NAME (entry name in config/sources.json).
set -eu

excluded=$(jq -r --arg name "$SOURCE_NAME" '.sources[] | select(.name == $name) | .exclude[]?' config/sources.json)

mkdir -p packages
for deb in out/*.deb; do
	[ -e "$deb" ] || continue
	package=$(dpkg-deb --field "$deb" Package)
	if printf '%s\n' "$excluded" | grep -qxF "$package"; then
		echo "Excluding $package"
	else
		cp -- "$deb" packages/
	fi
done
cp -- out/*.buildinfo packages/

set -- packages/*.deb
if [ ! -e "$1" ]; then
	echo "::error::No packages were built for $SOURCE_NAME"
	exit 1
fi

perl scripts/debian-relations.pl verify config "$@"
for deb in "$@"; do
	dpkg-deb --field "$deb" Package Version Depends
done
