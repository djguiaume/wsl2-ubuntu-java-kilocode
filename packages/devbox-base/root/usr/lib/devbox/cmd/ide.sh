# shellcheck shell=bash
# Pre-seeding of IDE payloads from the bundle ide/ folder (issues #18, #19).
# Layout (docs/ide-staging.md):
#   ide/vscode/vscode-server-linux-x64*.tar.gz   official VS Code Server tarball (any commit)
#   ide/vscode/extensions/*.vsix                 extensions installed into that server (Kilo Code)
#   ide/jetbrains/*.tar.gz                       JetBrains IDE for Linux x64 (remote dev backend)
#   ide/jetbrains/plugins/*.zip                  plugins installed for that backend (Kilo Code)

# as_user <user> <cmd...>: run a command as the default user with a clean HOME.
as_user() {
    local u=$1
    shift
    runuser -u "$u" -- env -i HOME="$(user_home "$u")" USER="$u" LOGNAME="$u" \
        PATH=/usr/local/bin:/usr/bin:/bin LANG=C.UTF-8 "$@"
}

stage_vscode() {
    local dir=$1 user=$2 home group tarball commit dest marker sha
    home=$(user_home "$user")
    group=$(user_group "$user")
    shopt -s nullglob
    local tars=("$dir"/vscode-server-linux-x64*.tar.gz) vsix=("$dir"/extensions/*.vsix)
    shopt -u nullglob
    [[ ${#tars[@]} -le 1 ]] || die 1 "ide/vscode: expected one vscode-server-linux-x64*.tar.gz, found ${#tars[@]}"
    if [[ ${#tars[@]} -eq 0 ]]; then
        [[ ${#vsix[@]} -eq 0 ]] || die 1 "ide/vscode/extensions needs the VS Code Server tarball in ide/vscode/"
        return 0
    fi
    tarball=${tars[0]}
    local tmp
    tmp=$(mktemp -d /var/tmp/devbox-vscode.XXXXXX)
    tar -xzf "$tarball" -C "$tmp" --no-same-owner --wildcards '*/product.json' 2>/dev/null ||
        die 1 "$(basename "$tarball"): not a VS Code Server tarball (no product.json)"
    commit=$("${PYLIB[@]}" json-field "$(find "$tmp" -name product.json | head -n1)" commit) ||
        die 1 "$(basename "$tarball"): product.json has no commit"
    [[ $commit =~ ^[0-9a-f]{40}$ ]] || die 1 "$(basename "$tarball"): unexpected commit id '$commit'"
    rm -rf "$tmp"

    dest=$home/.vscode-server/bin/$commit
    marker=$dest/.devbox-staged
    sha=$(sha256sum < "$tarball" | cut -d' ' -f1)
    if [[ ! -f $marker || $(cat "$marker") != "$sha" ]]; then
        tmp=$(mktemp -d "$home/.devbox-vscode.XXXXXX")
        tar -xzf "$tarball" -C "$tmp" --strip-components=1 --no-same-owner || die 1 "cannot extract $(basename "$tarball")"
        [[ -x $tmp/bin/code-server && -x $tmp/node ]] || die 1 "$(basename "$tarball"): bin/code-server or node missing"
        echo "$sha" > "$tmp/.devbox-staged"
        install -d -o "$user" -g "$group" -m 0755 "$home/.vscode-server" "$home/.vscode-server/bin"
        rm -rf "$dest"
        mv "$tmp" "$dest"
        chown -R "$user:$group" "$dest"
        CHANGED+=("VS Code Server $commit in $dest")
    fi
    # Newer clients look for the server under cli/servers/Stable-<commit>/server.
    install -d -o "$user" -g "$group" "$home/.vscode-server/cli/servers/Stable-$commit"
    ln -sfn "$dest" "$home/.vscode-server/cli/servers/Stable-$commit/server"
    chown -h "$user:$group" "$home/.vscode-server/cli/servers/Stable-$commit/server"
    # Machine settings of the server: no telemetry, no extension auto-update (offline).
    local mset=$home/.vscode-server/data/Machine/settings.json
    if [[ ! -f $mset ]]; then
        install -d -o "$user" -g "$group" "$home/.vscode-server/data" "$home/.vscode-server/data/Machine"
        printf '{\n  "telemetry.telemetryLevel": "off",\n  "extensions.autoUpdate": false,\n  "extensions.autoCheckUpdates": false,\n  "update.mode": "none"\n}\n' > "$mset"
        chown "$user:$group" "$mset"
        CHANGED+=("$mset")
    fi

    # Script-less start-up (interop off) does not run a login shell for the server itself:
    # source the Kilo offline environment explicitly (docs/poc/vscode.md).
    local envsetup=$home/.vscode-server/server-env-setup
    if [[ ! -f $envsetup ]] || ! grep -q devbox-kilo.sh "$envsetup"; then
        printf '# devbox: Kilo offline environment for the VS Code Server\n[ -r /etc/profile.d/devbox-kilo.sh ] && . /etc/profile.d/devbox-kilo.sh\n' >> "$envsetup"
        chown "$user:$group" "$envsetup"
        CHANGED+=("$envsetup")
    fi

    local v id installed
    installed=$(as_user "$user" "$dest/bin/code-server" --list-extensions --show-versions 2>/dev/null || true)
    for v in "${vsix[@]}"; do
        id=$("${PYLIB[@]}" vsix-id "$v") || die 1 "$(basename "$v"): not a valid VSIX"
        if grep -qixF "$id" <<<"$installed"; then
            continue
        fi
        tmp=$(mktemp -d /var/tmp/devbox-vsix.XXXXXX)
        install -m 0644 "$v" "$tmp/"
        chmod 0755 "$tmp"
        as_user "$user" "$dest/bin/code-server" --install-extension "$tmp/$(basename "$v")" --force >/dev/null 2>"$tmp/err" ||
            die 1 "installing $(basename "$v") failed: $(tail -n3 "$tmp/err" | tr '\n' ' ')"
        rm -rf "$tmp"
        CHANGED+=("VS Code extension $id")
    done
}

stage_jetbrains() {
    local dir=$1 user=$2 home group
    home=$(user_home "$user")
    group=$(user_group "$user")
    shopt -s nullglob
    local tars=("$dir"/*.tar.gz) zips=("$dir"/plugins/*.zip)
    shopt -u nullglob
    [[ ${#tars[@]} -le 1 ]] || die 1 "ide/jetbrains: expected one IDE tarball, found ${#tars[@]}"
    if [[ ${#tars[@]} -eq 0 ]]; then
        [[ ${#zips[@]} -eq 0 ]] || die 1 "ide/jetbrains/plugins needs the IDE backend tarball in ide/jetbrains/"
        return 0
    fi
    local tarball=${tars[0]} top tmp info datadir build dest sha
    top=$(tar -tzf "$tarball" | head -n1 | cut -d/ -f1)
    [[ -n $top && $top != . && $top != .. ]] || die 1 "$(basename "$tarball"): unexpected layout"
    tmp=$(mktemp -d /var/tmp/devbox-jb.XXXXXX)
    tar -xzf "$tarball" -C "$tmp" --no-same-owner "$top/product-info.json" 2>/dev/null ||
        die 1 "$(basename "$tarball"): not a JetBrains IDE tarball (no $top/product-info.json)"
    info=$tmp/$top/product-info.json
    datadir=$("${PYLIB[@]}" json-field "$info" dataDirectoryName) || die 1 "product-info.json has no dataDirectoryName"
    build=$("${PYLIB[@]}" json-field "$info" buildNumber) || build=unknown
    [[ $datadir =~ ^[A-Za-z0-9._-]+$ ]] || die 1 "unexpected dataDirectoryName '$datadir'"
    rm -rf "$tmp"

    dest=$home/.cache/JetBrains/RemoteDev/dist/$top
    sha=$(sha256sum < "$tarball" | cut -d' ' -f1)
    if [[ ! -f $dest/.devbox-staged || $(cat "$dest/.devbox-staged") != "$sha" ]]; then
        install -d -o "$user" -g "$group" "$home/.cache" "$home/.cache/JetBrains" "$home/.cache/JetBrains/RemoteDev" \
            "$home/.cache/JetBrains/RemoteDev/dist"
        tmp=$(mktemp -d "$home/.cache/JetBrains/RemoteDev/.devbox.XXXXXX")
        tar -xzf "$tarball" -C "$tmp" --strip-components=1 --no-same-owner || die 1 "cannot extract $(basename "$tarball")"
        echo "$sha" > "$tmp/.devbox-staged"
        rm -rf "$dest"
        mv "$tmp" "$dest"
        chown -R "$user:$group" "$dest"
        CHANGED+=("JetBrains backend $build in $dest")
        # Let Gateway / the IDE list it as an installed backend (no download).
        if [[ -x $dest/bin/remote-dev-server.sh ]]; then
            as_user "$user" "$dest/bin/remote-dev-server.sh" registerBackendLocationForGateway >/dev/null 2>&1 ||
                warn "registerBackendLocationForGateway failed for $dest: register it from the IDE (Remote Development > WSL)"
        fi
    fi

    local plugdir=$home/.local/share/JetBrains/$datadir z name psha
    for z in "${zips[@]}"; do
        name=$("${PYLIB[@]}" zip-topdir "$z") || die 1 "$(basename "$z"): not a plugin archive"
        psha=$(sha256sum < "$z" | cut -d' ' -f1)
        [[ -f $plugdir/$name/.devbox-staged && $(cat "$plugdir/$name/.devbox-staged") == "$psha" ]] && continue
        install -d -o "$user" -g "$group" "$home/.local" "$home/.local/share" "$home/.local/share/JetBrains" "$plugdir"
        tmp=$(mktemp -d "$plugdir/.devbox.XXXXXX")
        unzip -q "$z" -d "$tmp" || die 1 "cannot extract $(basename "$z")"
        echo "$psha" > "$tmp/$name/.devbox-staged"
        rm -rf "${plugdir:?}/$name"
        mv "$tmp/$name" "$plugdir/$name"
        rm -rf "$tmp"
        chown -R "$user:$group" "$plugdir/$name"
        CHANGED+=("JetBrains plugin $name in $plugdir")
    done
}

stage_ide() {
    local ide=$1 user=$2
    [[ -d $ide/vscode ]] && stage_vscode "$ide/vscode" "$user"
    [[ -d $ide/jetbrains ]] && stage_jetbrains "$ide/jetbrains" "$user"
    return 0
}
