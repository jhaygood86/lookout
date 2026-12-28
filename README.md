# Lookout

GitHub and Azure DevOps in the panel of [Oculus Desktop](https://oculusdesktop.com): review requests, failed and
running builds, your pull requests, assigned issues and work items, GitHub notifications and contributions.

It is one Flatpak with two sandboxed panel indicators. Not affiliated with or endorsed by GitHub or Microsoft.

## Using it

Open Lookout to choose what each indicator shows. Nothing is shown until you follow something: an account,
organization or repository on GitHub; an organization, project or repository on Azure DevOps.

- **GitHub** uses your `gh auth login`.
- **Azure DevOps** is off until you turn it on. It uses your `az login`, and you can add more accounts in Lookout.
  Several accounts and tenants work at once, and each organization is asked with one that reaches it.
- **Ask Agent** appears for repositories you have told Lookout where you checked out (or had it check out). It opens
  your coding agent there in a terminal, which shows you the message and asks before starting.

## What it downloads and reads

- The GitHub CLI from its GitHub releases, checked against their checksums, and the Azure CLI (about 750 MB) from
  PyPI. Both are kept in Lookout's own data and updated daily. Oculus Desktop does not review these downloads.
- `~/.config/gh` and `~/.azure`, read-only. The Azure sign-in files are copied into Lookout's data, so that renewing a
  token never changes yours.
- Your keyring, where `gh` keeps its token. The permission this needs also covers other secrets in the keyring.

## Building

```sh
flatpak run org.flatpak.Builder --user --install --force-clean build-flatpak io.github.jhaygood86.lookout.yml
```

A panel indicator needs a signed app from the Oculus Flatpak remote, or the developer override described in the
[indicator guide](https://oculusdesktop.com/developers/apps/guides/indicator/). "Check out…" needs `git`, which the
Oculus remote builds in from the list in `rpm-bundle/`.

`meson test` runs the tests. They use stand-ins for `gh`, `az` and both services.

## License

GPL-3.0-or-later. The GitHub mark is from [Octicons](https://github.com/primer/octicons) (MIT).
