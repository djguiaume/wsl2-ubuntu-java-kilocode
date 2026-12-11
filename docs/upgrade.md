# Upgrading DevBox

Upgrades never modify the running distribution. The new image is installed **side by side** under
a versioned name, the user data is copied, and only then is the old distribution removed, after
confirmation.

## Versioned names

With `distro.versionedName = true` (default in `config/devbox.json`) the distribution is
registered as `<name>-<version>`, the version coming from the image file name
`toolbox-wsl-<version>.wsl`. Example: `DevBox-1.1.0`, then `DevBox-1.2.0`. Characters other than
letters, digits, `.`, `_` and `-` are replaced by `-`.

## What the installer decides

`Install-DevBox.ps1` (without switches) lists the registered distributions and picks a mode:

| Situation | Mode | What happens |
|-----------|------|--------------|
| No `<name>` / `<name>-x.y.z` distribution | Install | Fresh install. |
| `<name>-<new version>` already registered, same image version | Reconfigure | Only the config is re-applied (same as `-ConfigOnly`). Home is untouched. |
| Older `<name>-x.y.z` (or `<name>`) registered | Upgrade | `<name>-<new version>` is installed next to it, the default user is created with the **same user name** as in the old distro, config is applied, then the data is migrated from the newest older distribution. |

The install folder of the new distribution is `<installDir>\<name>-<new version>`, so the old
virtual disk is never overwritten.

## Migration

Done automatically at the end of an upgrade (skip it with `-SkipMigration`), or on demand:

```powershell
.\Install-DevBox.ps1 -Migrate -From DevBox-1.1.0                  # into the newest other DevBox-* distro
.\Install-DevBox.ps1 -Migrate -From DevBox-1.1.0 -DistroName DevBox-1.2.0
```

What is copied: the whole home directory of the old default user into the home of the new one,
which includes

- the Git configuration (`~/.gitconfig`, `~/.config/git/`, SSH keys in `~/.ssh/`),
- the Maven local repository (`~/.m2/repository`),
- projects and shell customisations.

What is not copied: `~/.m2/settings.xml` (the new managed one from `config/maven` wins), `~/.cache`
and `~/.vscode-server/bin` (VS Code Server binaries are version specific and re-staged).
Anything outside the home directory (system packages, `/etc`) comes from the new image.

How: Windows drives are not mounted in either distribution, so the data goes through a pipe
between two `wsl.exe` processes. The pipe is run by `cmd.exe` because Windows PowerShell 5.1
re-encodes binary data piped between native commands:

```
cmd.exe /d /s /c "wsl.exe -d DevBox-1.1.0 -u root -- tar -C /home/jdoe --anchored --exclude=./.m2/settings.xml --exclude=./.cache --exclude=./.vscode-server/bin --numeric-owner -cpf - . | wsl.exe -d DevBox-1.2.0 -u jdoe -- tar -C /home/jdoe --no-same-owner -xpf -"
```

then `chown -R -h <user>: /home/<user>` in the new distribution. The extraction runs as the new
default user, never as root, so symbolic links in the copied home cannot redirect writes (audit M1). If the copy fails, the old
distribution is left untouched and the installer reports the error.

After a successful copy the installer offers to unregister the old distribution (`wsl --unregister`,
which deletes its virtual disk). Answer **No** to keep it for a while; remove it later with:

```powershell
.\Install-DevBox.ps1 -Uninstall -DistroName DevBox-1.1.0
```

`-Force` skips the confirmation (for scripted upgrades). `-WhatIf` shows every step without
changing anything.

## Rolling back

Until the old distribution is unregistered, rolling back is simply `wsl -d DevBox-1.1.0`. To make
it the default again: `wsl --set-default DevBox-1.1.0`.

## Disk space

During an upgrade both virtual disks exist. Plan for the size of the old home directory plus about
the size of the image again. Check with `wsl -d <old> -- du -sh ~`.
