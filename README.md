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

## Reviews

On a newer Oculus Desktop, **Review with AI** on a pull request sends it to Claude Code, Codex or Antigravity to review
in the background. The desktop asks before Lookout may do this. Under the agent you can choose the model: one of the
agent's online models or, for Claude Code and Codex, a model on this computer. A review with a local model sends
nothing to the agent's vendor and gets no sign-in in its sandbox.

The agent gets a private copy in a sandbox: your checkout is not written to, and agent instruction files come from the
branch being merged into, not from the pull request. It may build and test the code, so **the pull request's code runs
on your computer**, inside the sandbox. It can reach the internet, but not this computer or your local network. It
could send anything inside the sandbox to the internet, including the source and the agent's own sign-in.

Nothing is posted until you press **Post Review**. You can change the summary and each line comment first, leave
comments out and add your own. Instructions for the reviewer can be set for everything, an owner or organization, a
project or a repository. Each level shows what it inherits, and adds to it or replaces it. When you send a pull
request you can change the repository's instructions for that review alone, or save them.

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
