# Releases

Releases are automated by the **Release** workflow
([`.github/workflows/release.yml`](.github/workflows/release.yml)); see
[Releases and maintenance](README.md#releases-and-maintenance) for when it runs.

A run goes through these jobs:

1. **Plan** ([`scripts/plan-release.sh`](scripts/plan-release.sh)) picks the
   epoch (input or latest upstream), the version (`X.Y.Z`, or `X.Y.Z+bN` for a
   rebuild) and skips scheduled runs for epochs already released.
2. **Build** runs one job per entry in [`config/sources.json`](config/sources.json):
   [`scripts/prepare-source.sh`](scripts/prepare-source.sh) adapts the upstream
   packaging, then [`scripts/collect-packages.sh`](scripts/collect-packages.sh)
   drops excluded packages and checks dependency bounds.
3. **Publish release** creates the GitHub release with every `.deb`, the
   `.buildinfo` files and `SHA256SUMS`.
4. **APT repository** ([`.github/workflows/apt-repo.yml`](.github/workflows/apt-repo.yml))
   signs the repository and deploys it to GitHub Pages. It can also be run on
   its own to republish a release.

## Common changes

**New upstream component** (the Plan job warns about it): add an entry to
`config/sources.json`, or list the repository in `ignored_epoch_repos`.

```json
{ "name": "cosmic-foo", "repo": "pop-os/cosmic-foo", "kind": "epoch" }
```

- `kind`: `epoch` builds the `epoch-X.Y.Z` tag with the release version;
  `depends` builds the default branch and keeps its own version.
- `lfs`: `true` when the repository stores files in Git LFS.
- `extra_build_deps`: build dependencies missing from upstream's `debian/control`.
- `exclude`: binary packages not to publish.
- `control`: edits to the relations of a binary package (`Depends`,
  `Recommends`…) or of the source (`Build-Depends`, matched by source name),
  e.g. `{ "package": "cosmic-foo", "field": "Depends", "add": "bar" }` or
  `"remove": "bar"` (drops clauses whose first package is `bar`).

**Incompatible dependency version**: add a pin to `config/pins.json` (see the
README), then run the Release workflow manually to publish a rebuild.

**Rotate the APT signing key**: `scripts/setup-github.sh --rotate-key --no-run`,
then run the **APT repository** workflow. Machines using the repository need
the new `gpg.key`.
