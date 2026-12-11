# DevBox user guide

DevBox is a WSL2 Ubuntu distribution for Java development: Temurin JDK 8, 17 and 21, Maven 3.9,
Node.js LTS with npm, and the Kilo Code AI assistant, all configured by your IT team for restricted enterprise
environments. This guide is for developers. IT prepares the install bundle with the
[admin guide](admin-guide.md); if something goes wrong, see [troubleshooting.md](troubleshooting.md).

What is different from a normal WSL distribution (on purpose):

- Windows drives are **not mounted** (no `/mnt/c`). Keep your projects inside the distro, in your
  Linux home directory.
- Windows programs **cannot be started from Linux** (no `code .`, no `explorer.exe`, no
  `cmd.exe`) and the Windows `PATH` is not added. Starting Linux from Windows (`wsl.exe`, VS Code,
  IntelliJ, Windows Terminal) works normally.
- Nothing is downloaded at runtime: Maven and npm go through the internal repository manager,
  Kilo talks only to the internal LLM endpoint.

## 1. Install

You do **not** need administrator rights. You need:

- Windows 10 build 19043 (21H1) or later, or Windows 11, with **WSL 2.4.4 or later** and
  virtualization enabled. IT normally takes care of this; the installer checks it and tells you
  what to ask for.
- The install bundle `devbox-bundle-<version>` from your IT team (a folder or a zip), and the API
  key for the internal LLM endpoint if your team uses one.

Steps:

1. Copy or unzip the bundle to a local folder, for example `C:\Users\<you>\Downloads\devbox-bundle-1.0.0`.
   Do not run it from a network share.
2. Open **Windows PowerShell** (a normal window, not "Run as administrator") in that folder.
3. Optional: see what would happen without changing anything:

   ```powershell
   .\Install-DevBox.ps1 -WhatIf
   ```

4. Install:

   ```powershell
   .\Install-DevBox.ps1
   ```

   When asked, paste the LLM API key (the input is hidden). You can also set it beforehand in the
   variable named by IT (default `DEVBOX_LLM_API_KEY`) or pass it with
   `-ApiKey (Read-Host -AsSecureString)`. If you skip it, add it later with
   `.\Install-DevBox.ps1 -ConfigOnly`.

The installer then:

1. validates the `config/` folder prepared by IT,
2. checks your computer (Windows build, WSL version, WSL 2 default, virtualization, script
   signature),
3. verifies the image against `SHA256SUMS` (and its Sigstore signature when IT ships `cosign.exe`),
4. registers the distribution, by default as `DevBox-<version>` under `%LOCALAPPDATA%\DevBox`,
5. merges a few keys into `%UserProfile%\.wslconfig` (backup written first; warnings for every
   changed value, since this file is shared by all your WSL distributions),
6. creates your Linux user (your Windows user name, lowercased, for example `john-doe`), applies
   the configuration and stores the API key,
7. runs a self-test and writes `Install-DevBox-<timestamp>.log` next to the script.

It ends with `Done. Start it with: wsl -d DevBox-<version>`. A `[FAIL]` line means the install
stopped; the message says what to do (most start with "Ask your IT support to ...").

Useful switches:

| Switch | Use |
|--------|-----|
| `-WhatIf` | Show every step, change nothing |
| `-ConfigOnly` | Re-apply the configuration and API key to the installed distro (after IT sent a new `config/`) |
| `-UserName <name>` | Choose the Linux user name |
| `-InstallDir <folder>` | Put the virtual disk elsewhere (must be writable by you) |
| `-SkipSelfTest` | Do not run the self-test |
| `-NoWslConfig` | Do not touch `.wslconfig` |
| `-Uninstall -DistroName <name>` | Remove a distribution (asks first; deletes everything inside it) |

Run `Get-Help .\Install-DevBox.ps1 -Full` for the complete list.

## 2. First start

```powershell
wsl -d DevBox-1.0.0          # use the name printed by the installer; wsl -l -v lists them
```

The distro may also appear as a profile in Windows Terminal. You land in your Linux home
(`/home/<you>`) as a normal user. Check the installation:

```sh
devbox version     # image version, build date, Ubuntu version
devbox selftest    # isolation, JDKs, Maven, Maven mirror, Node.js, npm registry, Kilo, LLM endpoint
```

Every line should be `ok`. If a check fails, the detail tells you what is wrong; see
[troubleshooting.md](troubleshooting.md).

Set up Git (the distro has its own configuration, separate from Windows):

```sh
git config --global user.name  "Your Name"
git config --global user.email "you@example.com"
```

Then clone your projects into your home, for example `~/src`. Windows Explorer can still browse
them through `\\wsl.localhost\DevBox-1.0.0\home\<you>`.

## 3. Switching JDKs

Three JDKs are installed: Temurin 8, 17 and 21 (21 is the default).

```sh
jdk list            # installed JDKs; * = current shell, d = system default
jdk use 17          # switch JAVA_HOME and PATH of the current shell
jdk current         # show the JDK of this shell
java -version
```

- `jdk use` only changes the **current shell**. New terminals start with the default JDK.
- In scripts or non-interactive shells use `eval "$(jdk env 8)"`.
- To change the default for every shell (needs root): `sudo jdk default 17`, if your user has
  sudo rights; otherwise ask IT.

## 4. Maven

Maven 3.9 is in `/opt/maven` and on the `PATH` (`mvn -v`). Gradle is not provided.

### Internal repository (mirror)

IT configured the global settings `/etc/maven/settings.xml`, also copied to your
`~/.m2/settings.xml`. Every request (dependencies, plugins, snapshots) goes to **one** internal
repository manager; Maven never contacts Maven Central directly.

If the repository manager needs credentials, the settings usually read them from environment
variables (default names `MAVEN_REPO_USERNAME` and `MAVEN_REPO_PASSWORD`). Add them to your
`~/.bashrc` or, better, a file only you can read:

```sh
cat > ~/.m2/credentials.sh <<'EOF'
export MAVEN_REPO_USERNAME=jdoe
export MAVEN_REPO_PASSWORD='token-from-the-repository-manager'
EOF
chmod 600 ~/.m2/credentials.sh
echo '. ~/.m2/credentials.sh' >> ~/.bashrc
```

You may edit `~/.m2/settings.xml`. Once you have edited it, configuration updates from IT no
longer overwrite your copy (they still update `/etc/maven/settings.xml`, and you get a warning).
To go back to the managed version: `cp /etc/maven/settings.xml ~/.m2/settings.xml`.

### Toolchains: build Java 8 projects with JDK 21 running Maven

`/etc/maven/toolchains.xml` declares the three JDKs (vendor `temurin`, versions `1.8`, `17`,
`21`). A project picks its compiler JDK with the `maven-toolchains-plugin`, whatever JDK runs
Maven:

```xml
<plugin>
  <groupId>org.apache.maven.plugins</groupId>
  <artifactId>maven-toolchains-plugin</artifactId>
  <version>3.2.0</version>
  <executions>
    <execution>
      <goals><goal>select-jdk-toolchain</goal></goals>
    </execution>
  </executions>
  <configuration>
    <version>[1.8,1.9)</version>
    <vendor>temurin</vendor>
  </configuration>
</plugin>
```

Use a **version range** such as `[1.8,1.9)` or `[17,18)`: a bare `1.8` is a soft requirement that
matches any JDK. Without toolchains, `jdk use 8` before `mvn` does the same job.

## 5. Node.js and npm

Node.js (LTS) is in `/opt/node`; `node`, `npm` and `npx` are on the `PATH`. There is one Node.js
version: no nvm or other version manager.

```sh
node --version
npm --version
npm config get registry      # the internal registry set by IT
npm ci                       # install the dependencies of a project (package-lock.json)
```

### Internal registry

IT configured the global npm settings `/etc/npmrc`: every package comes from the internal npm
registry, TLS uses the CA certificates of the distro, and the update notifier, `npm fund` and
`npm audit` calls are off. Do not change `registry` or `strict-ssl` in your own `~/.npmrc` or in a
project `.npmrc`: those files override `/etc/npmrc`.

If the registry needs a token, IT tells you which of these to use:

- set the variable named in `/etc/npmrc` (usually `NPM_TOKEN`) in a file only you can read:

  ```sh
  cat > ~/.npm-token.sh <<'EOF'
  export NPM_TOKEN='token-from-the-repository-manager'
  EOF
  chmod 600 ~/.npm-token.sh
  echo '. ~/.npm-token.sh' >> ~/.bashrc
  ```

- or log in once; npm stores the token in your `~/.npmrc`:

  ```sh
  npm login --registry "$(npm config get registry)"
  ```

Never commit a `.npmrc` that contains a token.

### Global packages

`npm install -g <package>` installs into `~/.local` (the `prefix` set in `/etc/npmrc`), not into
the root-owned `/opt/node`, so no `sudo` is needed. Commands land in `~/.local/bin`, which Ubuntu
adds to the `PATH` when the folder exists at login: open a new terminal after the first global
install. Prefer `npx <package>` or project `devDependencies` for project tools.

## 6. Kilo CLI

The `kilo` command is pre-installed and already configured by IT: provider (the internal LLM
endpoint), default model, permissions, team rules and approved MCP servers. You do not need to log
in or choose a provider.

```sh
cd ~/src/my-project
kilo                 # interactive terminal UI in the current project
kilo --version
```

What to expect:

- Kilo asks before running shell commands, editing files or touching files outside the project
  (unless IT allowed some commands, such as `git status`). Web fetch and web search are disabled.
- The managed configuration in `/etc/kilo/kilo.jsonc` and the rules in `/etc/kilo/rules/` win over
  your own `~/.config/kilo` and over project `kilo.json` / `.kilo/` files. You can still add
  settings that IT did not set (for example your own instructions in the project).
- Telemetry, sharing and auto-update are off.
- The API key is in `/etc/kilo/secrets/`, readable only by you. Never paste it into a project or a
  prompt. To replace it, run `.\Install-DevBox.ps1 -ConfigOnly` on Windows.

## 7. Kilo in VS Code (Remote WSL)

VS Code runs on Windows; its server, your project and the Kilo extension run **inside the
distro**. Your IT team provides a pinned VS Code version with the **WSL** extension and pre-seeds
the matching VS Code Server and the Kilo extension in the distro (bundle `ide/` folder).

1. Make sure these VS Code user settings are present (IT normally deploys them):

   ```json
   {
     "remote.WSL.experimental.scriptLessStartup": true,
     "remote.WSL.downloadInBackground": false,
     "telemetry.telemetryLevel": "off",
     "update.mode": "none"
   }
   ```

   `scriptLessStartup` is **required**: without it the WSL extension tries to run a script from
   `/mnt/c`, which does not exist in DevBox.
2. In VS Code: `F1` > **WSL: Connect to WSL using Distro...** > `DevBox-<version>` (or the
   Remote Explorer). Then **File > Open Folder** and pick a folder under `/home/<you>`.
3. The Kilo icon appears in the activity bar. It uses the same managed configuration as the CLI;
   leave the extension's own provider/model settings empty.

Do not update VS Code yourself: the client version must match the pre-seeded server (see
[troubleshooting](troubleshooting.md#ide-version-mismatch)). `code .` typed in a DevBox terminal
outside VS Code does not work (interop is disabled); inside the VS Code integrated terminal `code
<file>` works.

## 8. Kilo with IntelliJ IDEA

Two set-ups; your IT team tells you which one is supported for your team.

### A. Recommended default: IntelliJ on Windows + Kilo CLI in a WSL terminal

1. In IntelliJ, **Settings > Tools > Terminal**, set **Shell path** to
   `wsl.exe -d DevBox-1.0.0 --cd ~` (or add it as an extra terminal profile).
2. Open the project from the distro (`\\wsl.localhost\DevBox-1.0.0\home\<you>\src\my-project`,
   or IntelliJ's WSL support).
3. In the terminal tab, `cd` to the project and run `kilo`.

Kilo runs inside the distro with the managed configuration. You get no Kilo panel in the editor
(no inline diffs); reload files after Kilo edits them. Do **not** install the Kilo plugin in the
Windows IDE: it would run Kilo on Windows, outside the isolated distro.

### B. Remote Development: IDE backend inside WSL

Only if IT pre-seeded the IntelliJ backend and the Kilo plugin (bundled build) in the distro and
deployed the JetBrains Gateway offline settings. This set-up has not yet been validated on a
real machine; use A if it does not work.

1. In IntelliJ (or JetBrains Gateway): **Remote Development > WSL > New Connection**, select
   `DevBox-<version>`, select the **pre-installed** IDE version (the one IT staged, do not pick
   another version), then **Start IDE and Connect**.
2. Keep **Advanced Settings > "Open WSL projects natively as local projects (without Remote
   Development)"** off.
3. Open the project from `/home/<you>`. The Kilo panel runs on the backend, inside WSL.

## 9. Upgrading to a new version

IT sends a new bundle. Run its installer the same way:

```powershell
.\Install-DevBox.ps1
```

The installer detects the old version and **installs the new one next to it**
(`DevBox-1.1.0` beside `DevBox-1.0.0`), with the same Linux user name, then copies your whole home
directory (projects, Git configuration, SSH keys, `~/.m2/repository`, `~/.npmrc`, global npm
packages in `~/.local`, shell customisations). It
does not copy `~/.m2/settings.xml` (the new managed one is used), `~/.cache` and the VS Code Server
binaries. At the end it offers to remove the old distribution: answer **No** if you want to keep
it for a while.

- Roll back while the old one exists: `wsl -d DevBox-1.0.0` (and `wsl --set-default DevBox-1.0.0`).
- Migrate again or later: `.\Install-DevBox.ps1 -Migrate -From DevBox-1.0.0`.
- Remove the old one later: `.\Install-DevBox.ps1 -Uninstall -DistroName DevBox-1.0.0`.
- Both virtual disks exist during the upgrade: you need free space for your home directory plus
  the image again (`wsl -d DevBox-1.0.0 -- du -sh ~`).
- In VS Code, reconnect to the new distro name. In IntelliJ, update the terminal shell path.

Details: [upgrade.md](upgrade.md). Which versions are supported: [support-policy.md](support-policy.md).

## 10. When something goes wrong

1. Read the `[FAIL]` / `[WARN]` lines and the log `Install-DevBox-<timestamp>.log` next to the
   installer.
2. Inside the distro: `devbox selftest` (or `devbox check` for the isolation settings only).
3. Look up the message in [troubleshooting.md](troubleshooting.md).
4. Contact IT with the log, the output of `devbox version` and `devbox selftest --json`, and
   `wsl --version` from PowerShell. Pilot users: use the pilot feedback form (see
   [pilot/plan.md](pilot/plan.md)).
