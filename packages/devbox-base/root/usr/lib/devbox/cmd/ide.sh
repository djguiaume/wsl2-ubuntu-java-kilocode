# shellcheck shell=bash
# Pre-seeding of IDE payloads from the bundle ide/ folder (issues #18, #19).
# Layout (docs/ide-staging.md):
#   ide/vscode/vscode-server-linux-x64*.tar.gz   official VS Code Server tarball (any commit)
#   ide/vscode/extensions/*.vsix                 extensions installed into that server (Kilo Code)
#   ide/jetbrains/*.tar.gz                       JetBrains IDE for Linux x64 (remote dev backend)
#   ide/jetbrains/plugins/*.zip                  plugins installed for that backend (Kilo Code)

# Everything below the user's home is written as the user (as_user, user_* helpers of common.sh,
# audit M1 / issue #58): root only reads the bundle and streams it to processes of the user.

# user_put <user> <file> <text>: write <text> to <file> as <user> (files in a fresh temp folder).
user_put() {
    printf '%s\n' "$3" | as_user "$1" sh -c 'cat > "$1"' sh "$2"
}

# readable_copy <file>: copy <file> into a new root-owned folder that every user can read and
# print the path of the copy (for tools that cannot read stdin, such as unzip).
readable_copy() {
    local d
    d=$(mktemp -d /var/tmp/devbox-ro.XXXXXX)
    install -m 0644 "$1" "$d/"
    chmod 0755 "$d"
    printf '%s/%s\n' "$d" "$(basename "$1")"
}

stage_vscode() {
    local dir=$1 user=$2 home tarball commit dest marker sha
    home=$(user_home "$user")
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

    local vs=$home/.vscode-server
    dest=$vs/bin/$commit
    marker=$dest/.devbox-staged
    sha=$(sha256sum < "$tarball" | cut -d' ' -f1)
    user_path_safe "$user" "$marker" || return 0
    if [[ $(user_read "$user" "$marker") != "$sha" ]]; then
        user_mkdir "$user" 0755 "$vs" "$vs/bin" || return 0
        tmp=$(as_user "$user" mktemp -d "$vs/bin/.devbox.XXXXXX") || die 1 "cannot create a folder in $vs/bin as $user"
        as_user "$user" tar -xzf - -C "$tmp" --strip-components=1 --no-same-owner < "$tarball" ||
            { as_user "$user" rm -rf "$tmp"; die 1 "cannot extract $(basename "$tarball")"; }
        as_user "$user" test -x "$tmp/bin/code-server" -a -x "$tmp/node" ||
            { as_user "$user" rm -rf "$tmp"; die 1 "$(basename "$tarball"): bin/code-server or node missing"; }
        user_put "$user" "$tmp/.devbox-staged" "$sha"
        as_user "$user" rm -rf "$dest"
        as_user "$user" mv "$tmp" "$dest" || die 1 "cannot move the VS Code Server to $dest"
        CHANGED+=("VS Code Server $commit in $dest")
    fi
    # Newer clients look for the server under cli/servers/Stable-<commit>/server (a link we own).
    local link=$vs/cli/servers/Stable-$commit/server
    if user_mkdir "$user" 0755 "$vs/cli" "$vs/cli/servers" "${link%/server}"; then
        as_user "$user" ln -sfn "$dest" "$link" || warn "cannot create $link"
    fi

    # Machine settings of the server: no telemetry, no extension auto-update (offline).
    local mset=$vs/data/Machine/settings.json
    if user_path_safe "$user" "$mset" && [[ ! -e $mset ]]; then
        tmp=$(mktemp /var/tmp/devbox-mset.XXXXXX)
        printf '{\n  "telemetry.telemetryLevel": "off",\n  "extensions.autoUpdate": false,\n  "extensions.autoCheckUpdates": false,\n  "update.mode": "none"\n}\n' > "$tmp"
        if user_install "$user" "$tmp" "$mset" 0644; then CHANGED+=("$mset"); fi
        rm -f "$tmp"
    fi

    # Script-less start-up (interop off) does not run a login shell for the server itself:
    # source the Kilo offline environment explicitly (docs/poc/vscode.md).
    local envsetup=$vs/server-env-setup content
    if user_path_safe "$user" "$envsetup"; then
        content=$(user_read "$user" "$envsetup") || content=""
        if ! grep -q devbox-kilo.sh <<<"$content" && user_mkdir "$user" 0755 "$vs"; then
            if printf '# devbox: Kilo offline environment for the VS Code Server\n[ -r /etc/profile.d/devbox-kilo.sh ] && . /etc/profile.d/devbox-kilo.sh\n' |
                as_user "$user" sh -c 'cat >> "$1"' sh "$envsetup"; then
                CHANGED+=("$envsetup")
            else
                refuse_path "$envsetup" "append as $user failed"
            fi
        fi
    fi

    local v id installed
    installed=$(as_user "$user" "$dest/bin/code-server" --list-extensions --show-versions 2>/dev/null || true)
    for v in "${vsix[@]}"; do
        id=$("${PYLIB[@]}" vsix-id "$v") || die 1 "$(basename "$v"): not a valid VSIX"
        if grep -qixF "$id" <<<"$installed"; then
            continue
        fi
        local copy
        copy=$(readable_copy "$v")
        tmp=$(mktemp /var/tmp/devbox-vsix-err.XXXXXX)
        as_user "$user" "$dest/bin/code-server" --install-extension "$copy" --force >/dev/null 2>"$tmp" ||
            die 1 "installing $(basename "$v") failed: $(tail -n3 "$tmp" | tr '\n' ' ')"
        rm -rf "$(dirname "$copy")" "$tmp"
        CHANGED+=("VS Code extension $id")
    done
}

stage_jetbrains() {
    local dir=$1 user=$2 home
    home=$(user_home "$user")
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
    [[ $top =~ ^[A-Za-z0-9._+-]+$ && $top != . && $top != .. ]] || die 1 "$(basename "$tarball"): unexpected layout"
    tmp=$(mktemp -d /var/tmp/devbox-jb.XXXXXX)
    tar -xzf "$tarball" -C "$tmp" --no-same-owner "$top/product-info.json" 2>/dev/null ||
        die 1 "$(basename "$tarball"): not a JetBrains IDE tarball (no $top/product-info.json)"
    info=$tmp/$top/product-info.json
    datadir=$("${PYLIB[@]}" json-field "$info" dataDirectoryName) || die 1 "product-info.json has no dataDirectoryName"
    build=$("${PYLIB[@]}" json-field "$info" buildNumber) || build=unknown
    [[ $datadir =~ ^[A-Za-z0-9._-]+$ ]] || die 1 "unexpected dataDirectoryName '$datadir'"
    rm -rf "$tmp"

    local rd=$home/.cache/JetBrains/RemoteDev
    dest=$rd/dist/$top
    sha=$(sha256sum < "$tarball" | cut -d' ' -f1)
    if user_path_safe "$user" "$dest/.devbox-staged" &&
        [[ $(user_read "$user" "$dest/.devbox-staged") != "$sha" ]] &&
        user_mkdir "$user" 0755 "$home/.cache" "$home/.cache/JetBrains" "$rd" "$rd/dist"; then
        tmp=$(as_user "$user" mktemp -d "$rd/.devbox.XXXXXX") || die 1 "cannot create a folder in $rd as $user"
        as_user "$user" tar -xzf - -C "$tmp" --strip-components=1 --no-same-owner < "$tarball" ||
            { as_user "$user" rm -rf "$tmp"; die 1 "cannot extract $(basename "$tarball")"; }
        user_put "$user" "$tmp/.devbox-staged" "$sha"
        as_user "$user" rm -rf "$dest"
        as_user "$user" mv "$tmp" "$dest" || die 1 "cannot move the JetBrains backend to $dest"
        CHANGED+=("JetBrains backend $build in $dest")
        # Let Gateway / the IDE list it as an installed backend (no download).
        if as_user "$user" test -x "$dest/bin/remote-dev-server.sh"; then
            as_user "$user" "$dest/bin/remote-dev-server.sh" registerBackendLocationForGateway >/dev/null 2>&1 ||
                warn "registerBackendLocationForGateway failed for $dest: register it from the IDE (Remote Development > WSL)"
        fi
    fi

    local plugdir=$home/.local/share/JetBrains/$datadir z name psha copy
    for z in "${zips[@]}"; do
        name=$("${PYLIB[@]}" zip-topdir "$z") || die 1 "$(basename "$z"): not a plugin archive"
        [[ $name =~ ^[A-Za-z0-9._+-]+$ && $name != . && $name != .. ]] || die 1 "$(basename "$z"): unexpected plugin folder '$name'"
        psha=$(sha256sum < "$z" | cut -d' ' -f1)
        user_path_safe "$user" "$plugdir/$name/.devbox-staged" || continue
        [[ $(user_read "$user" "$plugdir/$name/.devbox-staged") == "$psha" ]] && continue
        user_mkdir "$user" 0755 "$home/.local" "$home/.local/share" "$home/.local/share/JetBrains" "$plugdir" || continue
        tmp=$(as_user "$user" mktemp -d "$plugdir/.devbox.XXXXXX") || die 1 "cannot create a folder in $plugdir as $user"
        copy=$(readable_copy "$z")
        as_user "$user" unzip -q "$copy" -d "$tmp" ||
            { rm -rf "$(dirname "$copy")"; as_user "$user" rm -rf "$tmp"; die 1 "cannot extract $(basename "$z")"; }
        rm -rf "$(dirname "$copy")"
        user_put "$user" "$tmp/$name/.devbox-staged" "$psha"
        as_user "$user" rm -rf "$plugdir/$name"
        as_user "$user" mv "$tmp/$name" "$plugdir/$name" || die 1 "cannot move the plugin to $plugdir/$name"
        as_user "$user" rm -rf "$tmp"
        CHANGED+=("JetBrains plugin $name in $plugdir")
    done
}

stage_ide() {
    local ide=$1 user=$2
    [[ -d $ide/vscode ]] && stage_vscode "$ide/vscode" "$user"
    [[ -d $ide/jetbrains ]] && stage_jetbrains "$ide/jetbrains" "$user"
    return 0
}
