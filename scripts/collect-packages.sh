#!/bin/sh
# Drops the binary packages that config/sources.json excludes from out/, then
# checks that what remains only depends on lower bounds or evidence-backed pins.
#
# Environment: SOURCE_NAME (entry name in config/sources.json).
set -eu

jq -r --arg name "$SOURCE_NAME" '.sources[] | select(.name == $name) | .exclude[]?' config/sources.json |
	while read -r package; do
		rm -fv -- out/"${package}"_*.deb
	done

set -- out/*.deb
if [ ! -e "$1" ]; then
	echo "::error::No packages were built for $SOURCE_NAME"
	exit 1
fi

perl scripts/debian-relations.pl verify config "$@"
for deb in "$@"; do
	dpkg-deb --field "$deb" Package Version Depends
done
