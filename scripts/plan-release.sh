#!/bin/sh
# Decides what the release workflow builds and writes it to $GITHUB_OUTPUT:
#   epoch    COSMIC epoch to build (INPUT_EPOCH, or the latest upstream one)
#   version  Debian version: the epoch, or epoch+bN when rebuilding a released epoch
#   build    "false" when a scheduled run finds the epoch already released
#   matrix   build matrix from config/sources.json
#
# Environment: INPUT_EPOCH, EVENT_NAME, GH_TOKEN, GH_REPO, GITHUB_OUTPUT.
set -eu

upstream=https://github.com/pop-os/cosmic-epoch

# Tags are read with git rather than the releases API: it needs no token and
# only stable "epoch-X.Y.Z" tags are considered, never alphas or betas.
latest_epoch() {
	git ls-remote --tags --refs "$upstream.git" 'epoch-*' |
		sed -n 's|.*refs/tags/epoch-||p' |
		grep -E '^[0-9]+\.[0-9]+\.[0-9]+$' |
		sort -V |
		tail -n 1
}

epoch=${INPUT_EPOCH:-$(latest_epoch)}
epoch=${epoch#epoch-}
if ! printf '%s\n' "$epoch" | grep -qE '^[0-9]+\.[0-9]+\.[0-9]+$'; then
	echo "::error::Invalid epoch '$epoch', expected X.Y.Z"
	exit 1
fi
if [ -z "$(git ls-remote --tags --refs "$upstream.git" "epoch-$epoch")" ]; then
	echo "::error::Upstream has no tag epoch-$epoch"
	exit 1
fi

# Releases of this epoch are tagged X.Y.Z, then X.Y.Z+b1, X.Y.Z+b2... for rebuilds.
# Fetched on its own line so an API failure stops the run instead of looking
# like "no releases" and re-publishing an existing version.
tags=$(gh api --paginate "repos/$GH_REPO/releases" --jq '.[].tag_name')
released=$(printf '%s\n' "$tags" | grep -E "^$(printf '%s' "$epoch" | sed 's/\./\\./g')(\+b[0-9]+)?\$" || true)

build=true
version=$epoch
if [ -n "$released" ]; then
	if [ "$EVENT_NAME" = schedule ]; then
		build=false
		echo "::notice::COSMIC epoch-$epoch is already released, nothing to do"
	else
		last_rebuild=$(printf '%s\n' "$released" | sed -n 's/.*+b//p' | sort -n | tail -n 1)
		version="$epoch+b$((${last_rebuild:-0} + 1))"
	fi
fi

# Upstream submodules not listed in sources.json are new components that need
# adding (or ignoring) before they can ship.
listed=$(mktemp)
jq -r '(.sources[].repo, .ignored_epoch_repos[]) | ascii_downcase' config/sources.json | sort -u >"$listed"
curl -fsSL "https://raw.githubusercontent.com/pop-os/cosmic-epoch/epoch-$epoch/.gitmodules" |
	sed -n 's|^[[:space:]]*url[[:space:]]*=[[:space:]]*https://github.com/||p' |
	sed -e 's|\.git$||' -e 's|/$||' |
	tr '[:upper:]' '[:lower:]' |
	sort -u |
	comm -23 - "$listed" |
	while read -r repo; do
		echo "::warning title=New upstream component::$repo is part of epoch-$epoch but not in config/sources.json"
	done

echo "Building: $build, epoch: $epoch, version: $version"
{
	echo "epoch=$epoch"
	echo "version=$version"
	echo "build=$build"
	echo "matrix=$(jq -c '{include: .sources}' config/sources.json)"
} >>"$GITHUB_OUTPUT"
