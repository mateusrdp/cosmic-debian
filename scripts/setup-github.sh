#!/bin/sh
# One-time setup of this repository on GitHub, safe to re-run:
#   - enables Actions and the Release / APT repository workflows
#   - publishes GitHub Pages from Actions (serves the APT repository)
#   - creates the APT signing key secret (kept on re-runs unless --rotate-key)
#   - sets the changelog maintainer identity used by builds
#   - starts the first release (unless --no-run)
#
# Usage: scripts/setup-github.sh [--rotate-key] [--no-run] [OWNER/REPO]
# Needs: gh (authenticated, with repo and workflow scopes) and gpg.
# Optional environment: DEBFULLNAME, DEBEMAIL to override the maintainer identity.
set -eu

rotate_key=false
run_release=true
repo=
for arg in "$@"; do
	case $arg in
	--rotate-key) rotate_key=true ;;
	--no-run) run_release=false ;;
	-*)
		echo "Unknown option: $arg" >&2
		exit 2
		;;
	*) repo=$arg ;;
	esac
done

for cmd in gh gpg; do
	command -v "$cmd" >/dev/null || {
		echo "Missing required command: $cmd" >&2
		exit 1
	}
done
gh auth status >/dev/null

repo=${repo:-$(gh repo view --json nameWithOwner --jq .nameWithOwner)}
echo "[*] Setting up $repo"

# Workflows only exist for GitHub once they are on the default branch.
default_branch=$(gh api "repos/$repo" --jq .default_branch)
if ! gh api "repos/$repo/contents/.github/workflows/release.yml?ref=$default_branch" >/dev/null 2>&1; then
	echo "release.yml is not on $default_branch yet: merge the pull request first, then re-run." >&2
	exit 1
fi

echo "[*] Enabling GitHub Actions"
gh api --silent -X PUT "repos/$repo/actions/permissions" -F enabled=true -f allowed_actions=all
# Jobs declare the permissions they need; everything else gets read-only.
gh api --silent -X PUT "repos/$repo/actions/permissions/workflow" \
	-f default_workflow_permissions=read -F can_approve_pull_request_reviews=false
# Forks start with workflows (and their schedules) disabled.
for workflow in release.yml apt-repo.yml; do
	gh api --silent -X PUT "repos/$repo/actions/workflows/$workflow/enable"
done

echo "[*] Publishing GitHub Pages from Actions"
if gh api "repos/$repo/pages" >/dev/null 2>&1; then
	gh api --silent -X PUT "repos/$repo/pages" -f build_type=workflow
else
	gh api --silent -X POST "repos/$repo/pages" -f build_type=workflow
fi

login=$(gh api user --jq .login)
name=${DEBFULLNAME:-$(gh api user --jq '.name // .login')}
# The noreply address keeps a personal email out of public changelogs.
email=${DEBEMAIL:-"$(gh api user --jq .id)+$login@users.noreply.github.com"}

echo "[*] Setting changelog maintainer to $name <$email>"
gh variable set DEBFULLNAME --repo "$repo" --body "$name"
gh variable set DEBEMAIL --repo "$repo" --body "$email"

if [ "$rotate_key" = false ] && gh secret list --repo "$repo" --json name --jq '.[].name' | grep -qx SIGNING_KEY; then
	echo "[*] Keeping existing APT signing key (use --rotate-key to replace it)"
else
	echo "[*] Generating APT signing key"
	GNUPGHOME=$(mktemp -d)
	export GNUPGHOME
	trap 'rm -rf "$GNUPGHOME"' EXIT
	# No passphrase: the key only lives in GitHub's encrypted secrets, where a
	# passphrase stored next to it would add no protection.
	gpg --batch --quiet --pinentry-mode loopback --passphrase '' \
		--quick-generate-key "$name (COSMIC APT repository) <$email>" ed25519 sign never
	gpg --batch --armor --export-secret-keys | gh secret set SIGNING_KEY --repo "$repo"
	if gh secret list --repo "$repo" --json name --jq '.[].name' | grep -qx SIGNING_KEY_PASSPHRASE; then
		gh secret delete SIGNING_KEY_PASSPHRASE --repo "$repo"
	fi
	echo "    Key fingerprint: $(gpg --batch --no-auto-check-trustdb --with-colons --list-keys | awk -F: '/^fpr/ {print $10; exit}')"
	if [ "$rotate_key" = true ]; then
		echo "    Machines using the repository must re-download gpg.key after the next release."
	fi
fi

if [ "$run_release" = true ]; then
	echo "[*] Starting the Release workflow for the latest COSMIC epoch"
	gh workflow run release.yml --repo "$repo"
	echo "    Follow it with: gh run watch --repo $repo"
fi

pages_url=$(gh api "repos/$repo/pages" --jq .html_url)
echo
echo "Done. Once the release finishes, the APT repository is served from $pages_url"
