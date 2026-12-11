# shellcheck shell=bash
# devbox apply-config [--dir DIR] [--source NAME]
# Applies a bundle config/ folder (and an optional ide/ folder) read as a tar on stdin, or from
# DIR (issue #24). Accepted tar layouts: config/... and ide/... at the root, the content of
# config/ at the root (devbox.json, certs/, maven/, kilo/), or one devbox-bundle-*/ folder.
# Idempotent: applying the same input twice leaves the system unchanged.

# shellcheck source=packages/devbox-base/root/usr/lib/devbox/cmd/ide.sh
. "$DEVBOX_LIB/cmd/ide.sh"

CHANGED=()

apply_certs() {
    local src=$1 stage=$2 f n=0 dest=/usr/local/share/ca-certificates/devbox
    mkdir -p "$stage/certs"
    shopt -s nullglob nocaseglob
    for f in "$src"/*.crt "$src"/*.pem; do
        local base
        base=$(basename "$f")
        base=${base%.*}
        base=$(tr -c 'A-Za-z0-9._\n-' '_' <<<"${base,,}")
        grep -q -- '-----BEGIN CERTIFICATE-----' "$f" || die 1 "certs/$(basename "$f"): not a PEM certificate"
        # One file per certificate (a .crt may hold a chain).
        awk -v out="$stage/certs/devbox-$base" '
            /-----BEGIN CERTIFICATE-----/ {n++; file=sprintf("%s-%d.crt", out, n); inside=1}
            inside {print > file}
            /-----END CERTIFICATE-----/ {inside=0; close(file)}' "$f"
    done
    shopt -u nullglob nocaseglob
    for f in "$stage"/certs/*.crt; do
        [[ -e $f ]] || continue
        openssl x509 -noout -in "$f" 2>/dev/null || die 1 "invalid certificate in certs/: $(basename "$f")"
        n=$((n + 1))
    done

    # System store.
    if ! diff -rq "$stage/certs" "$dest" >/dev/null 2>&1; then
        rm -rf "$dest"
        mkdir -p "$dest"
        cp "$stage"/certs/*.crt "$dest"/ 2>/dev/null || true
        chmod 0644 "$dest"/*.crt 2>/dev/null || true
        update-ca-certificates --fresh >/dev/null 2>&1 || die 1 "update-ca-certificates failed"
        CHANGED+=("system CA store ($n certificates)")
    fi

    # Every JDK truststore: aliases devbox-*, replaced as a set.
    local jdk store keytool want have
    want=$(for f in "$stage"/certs/*.crt; do
        [[ -e $f ]] || continue
        printf '%s %s\n' "$(basename "${f%.crt}")" \
            "$(openssl x509 -noout -fingerprint -sha256 -in "$f" | cut -d= -f2 | tr -d ':' | tr 'a-f' 'A-F')"
    done | sort)
    for jdk in /usr/lib/jvm/temurin-*; do
        [[ -d $jdk && ! -L $jdk ]] || continue
        store=$jdk/lib/security/cacerts
        [[ -f $store ]] || store=$jdk/jre/lib/security/cacerts
        [[ -f $store ]] || { warn "no cacerts in $jdk"; continue; }
        keytool=$jdk/bin/keytool
        have=$("$keytool" -list -v -keystore "$store" -storepass changeit 2>/dev/null | awk '
            /^Alias name: / {alias=$3}
            /SHA256: / && alias ~ /^devbox-/ {fp=$2; gsub(":", "", fp); print alias, toupper(fp); alias=""}' | sort)
        [[ $want == "$have" ]] && continue
        local a
        while read -r a _; do
            [[ -n $a ]] || continue
            "$keytool" -delete -noprompt -alias "$a" -keystore "$store" -storepass changeit >/dev/null
        done <<<"$have"
        for f in "$stage"/certs/*.crt; do
            [[ -e $f ]] || continue
            "$keytool" -importcert -noprompt -trustcacerts -alias "$(basename "${f%.crt}")" -file "$f" \
                -keystore "$store" -storepass changeit >/dev/null || die 1 "keytool import into $store failed"
        done
        CHANGED+=("truststore $(basename "$jdk") ($n certificates)")
    done
}

apply_maven() {
    local src=$1 user=$2
    "${PYLIB[@]}" xml-check "$src" || die 1 "maven/settings.xml is not well-formed XML"
    grep -q '<settings' "$src" || die 1 "maven/settings.xml has no <settings> element"
    if install_file "$src" /etc/maven/settings.xml 0644; then
        CHANGED+=("/etc/maven/settings.xml")
    fi
    [[ -n $user ]] || { info "no default user yet: ~/.m2/settings.xml is created by devbox create-user"; return 0; }
    local home dest last cur rc=0
    home=$(user_home "$user")
    dest=$home/.m2/settings.xml
    # Written as the user, never through a symbolic link (audit M1, issue #58).
    user_path_safe "$user" "$dest" || return 0
    last=$(cat "$DEVBOX_STATE/m2-settings.sha256" 2>/dev/null || true)
    # Replace the user copy unless the user edited it since devbox last wrote it.
    if [[ -e $dest ]]; then
        cur=$({ user_read "$user" "$dest" || true; } | sha256sum | cut -d' ' -f1)
    fi
    if [[ -e $dest ]] && [[ $cur != "$(sha256sum < "$src" | cut -d' ' -f1)" && $cur != "$last" ]]; then
        warn "$dest was modified by the user: left unchanged (global /etc/maven/settings.xml was updated)"
    else
        user_mkdir "$user" 0700 "$home/.m2" || return 0
        user_install "$user" "$src" "$dest" 0600 || rc=$?
        case $rc in
            0) CHANGED+=("$dest") ;;
            2) return 0 ;;
        esac
    fi
    sha256sum < "$src" | cut -d' ' -f1 > "$DEVBOX_STATE/m2-settings.sha256"
}

apply_kilo() {
    local src=$1 stage=$2
    if [[ -f $src/kilo.jsonc || -f $src/kilo.json ]]; then
        local in=$src/kilo.jsonc
        [[ -f $in ]] || in=$src/kilo.json
        "${PYLIB[@]}" kilo-render "$DEVBOX_SHARE/kilo-baseline.jsonc" "$in" > "$stage/kilo.jsonc" ||
            die 1 "kilo/$(basename "$in") is invalid"
        if install_file "$stage/kilo.jsonc" "$KILO_ETC/kilo.jsonc" 0644; then CHANGED+=("$KILO_ETC/kilo.jsonc"); fi
        local ref
        while read -r ref; do
            [[ -n $ref ]] || continue
            [[ -f $ref ]] || warn "kilo.jsonc references $ref, which does not exist yet: store it with 'devbox set-secret $(basename "$ref")' (Kilo refuses to start without it)"
        done < <("${PYLIB[@]}" kilo-file-refs "$KILO_ETC/kilo.jsonc")
    fi
    if [[ -d $src/rules ]]; then
        mkdir -p "$stage/rules"
        local f
        for f in "$src"/rules/*.md; do
            [[ -e $f ]] && cp "$f" "$stage/rules/"
        done
        if ! diff -rq "$stage/rules" "$KILO_ETC/rules" >/dev/null 2>&1; then
            rm -rf "$KILO_ETC/rules"
            install -d -m 0755 "$KILO_ETC/rules"
            for f in "$stage"/rules/*.md; do
                [[ -e $f ]] && install -m 0644 "$f" "$KILO_ETC/rules/"
            done
            CHANGED+=("$KILO_ETC/rules ($(find "$KILO_ETC/rules" -name '*.md' | wc -l) files)")
        fi
    fi
}

apply_proxy() {
    local json=$1 stage=$2 lines
    lines=$("${PYLIB[@]}" devbox-proxy "$json") || die 1 "devbox.json: invalid proxy settings"
    # /etc/environment: managed block between markers.
    awk '/^# BEGIN devbox proxy/{skip=1} !skip{print} /^# END devbox proxy/{skip=0}' /etc/environment > "$stage/environment"
    local profile="$stage/devbox-proxy.sh" apt="$stage/95devbox-proxy"
    : > "$profile"
    : > "$apt"
    if [[ -n $lines ]]; then
        {
            echo "# BEGIN devbox proxy (devbox apply-config, from devbox.json)"
            while IFS='=' read -r k v; do echo "$k=$v"; echo "${k^^}=$v"; done <<<"$lines"
            echo "# END devbox proxy"
        } >> "$stage/environment"
        {
            echo "# Proxy from devbox.json (devbox apply-config)"
            while IFS='=' read -r k v; do echo "export $k=$v ${k^^}=$v"; done <<<"$lines"
        } > "$profile"
        while IFS='=' read -r k v; do
            case $k in
                http_proxy) echo "Acquire::http::Proxy \"$v\";" ;;
                https_proxy) echo "Acquire::https::Proxy \"$v\";" ;;
            esac
        done <<<"$lines" > "$apt"
    fi
    if install_file "$stage/environment" /etc/environment 0644; then CHANGED+=("/etc/environment (proxy)"); fi
    if [[ -s $profile ]]; then
        if install_file "$profile" /etc/profile.d/devbox-proxy.sh 0644; then CHANGED+=("/etc/profile.d/devbox-proxy.sh"); fi
        if install_file "$apt" /etc/apt/apt.conf.d/95devbox-proxy 0644; then CHANGED+=("apt proxy"); fi
    else
        if [[ -e /etc/profile.d/devbox-proxy.sh || -e /etc/apt/apt.conf.d/95devbox-proxy ]]; then
            rm -f /etc/profile.d/devbox-proxy.sh /etc/apt/apt.conf.d/95devbox-proxy
            CHANGED+=("proxy removed")
        fi
    fi
}

# --- optional per-distro egress restriction (audit H3, issue #56) -----------------------------
EGRESS_DROPIN=/etc/systemd/system/user-.slice.d/50-devbox-egress.conf
EGRESS_ROOT_DROPIN=/etc/systemd/system/user-0.slice.d/60-devbox-egress-root.conf

systemd_reload() {
    if [[ -d /run/systemd/system ]]; then
        systemctl daemon-reload 2>/dev/null || warn "systemctl daemon-reload failed"
    fi
}

apply_egress() {
    local json=$1 stage=$2 changed=0
    "${PYLIB[@]}" egress-dropin "$json" > "$stage/egress.conf" || die 1 "devbox.json: invalid network.egressAllow"
    if [[ -s $stage/egress.conf ]]; then
        printf '%s\n' \
            "# Managed by \`devbox apply-config\` (devbox.json network.egressAllow). Do not edit." \
            "# Root sessions (wsl -u root: IT, installer, apt) are not restricted by" \
            "# user-.slice.d/50-devbox-egress.conf: an empty assignment resets both lists." \
            "[Slice]" "IPAddressDeny=" "IPAddressAllow=" > "$stage/egress-root.conf"
        if install_file "$stage/egress.conf" "$EGRESS_DROPIN" 0644; then changed=1; fi
        if install_file "$stage/egress-root.conf" "$EGRESS_ROOT_DROPIN" 0644; then changed=1; fi
        if [[ $changed == 1 ]]; then
            CHANGED+=("egress restriction $EGRESS_DROPIN ($(grep -c '^IPAddressAllow=' "$stage/egress.conf") allowed networks incl. loopback; effective after: wsl --terminate <distro>)")
            systemd_reload
        fi
    elif [[ -e $EGRESS_DROPIN || -e $EGRESS_ROOT_DROPIN ]]; then
        rm -f "$EGRESS_DROPIN" "$EGRESS_ROOT_DROPIN"
        rmdir "$(dirname "$EGRESS_DROPIN")" "$(dirname "$EGRESS_ROOT_DROPIN")" 2>/dev/null || true
        CHANGED+=("egress restriction removed (effective after: wsl --terminate <distro>)")
        systemd_reload
    fi
}

# --- optional internal apt mirror (audit M8, issue #65) -----------------------------------------
APT_MIRROR_SOURCES=/etc/apt/sources.list.d/devbox-mirror.sources
APT_STOCK_SOURCES=/etc/apt/sources.list.d/ubuntu.sources
APT_MIRROR_KEY_PREFIX=/etc/apt/keyrings/devbox-mirror
UBUNTU_KEYRING=/usr/share/keyrings/ubuntu-archive-keyring.gpg

apply_apt_mirror() {
    local json=$1 cfg=$2 stage=$3 keyfile codename signed=$UBUNTU_KEYRING ext=""
    keyfile=$("${PYLIB[@]}" apt-mirror-keyfile "$json") || die 1 "devbox.json: invalid apt.mirror"
    if [[ -n $keyfile ]]; then
        [[ -f $cfg/$keyfile && ! -L $cfg/$keyfile ]] || die 1 "devbox.json: apt.mirror.keyFile $keyfile not found in the config folder"
        ext=${keyfile##*.}
        if [[ $ext == asc ]]; then
            grep -q -- '-----BEGIN PGP PUBLIC KEY BLOCK-----' "$cfg/$keyfile" ||
                die 1 "$keyfile: not an ASCII-armored OpenPGP public key"
        else
            [[ -s $cfg/$keyfile ]] || die 1 "$keyfile is empty"
        fi
        signed=$APT_MIRROR_KEY_PREFIX.$ext
    fi
    codename=$(. /etc/os-release && printf '%s' "${VERSION_CODENAME:-}")
    "${PYLIB[@]}" apt-mirror-sources "$json" "${codename:-unknown}" "$signed" > "$stage/devbox-mirror.sources" ||
        die 1 "devbox.json: invalid apt.mirror"
    if [[ -s $stage/devbox-mirror.sources ]]; then
        if [[ -z $codename ]] && grep -q '^Suites: .*unknown' "$stage/devbox-mirror.sources"; then
            die 1 "apt.mirror: no VERSION_CODENAME in /etc/os-release; set apt.mirror.suites"
        fi
        if [[ -n $ext ]]; then
            if install_file "$cfg/$keyfile" "$signed" 0644; then CHANGED+=("apt mirror key $signed"); fi
        fi
        local k
        for k in "$APT_MIRROR_KEY_PREFIX".asc "$APT_MIRROR_KEY_PREFIX".gpg; do
            [[ $k == "$signed" || ! -e $k ]] || rm -f "$k"
        done
        if install_file "$stage/devbox-mirror.sources" "$APT_MIRROR_SOURCES" 0644; then
            CHANGED+=("$APT_MIRROR_SOURCES ($(sed -n 's/^URIs: //p' "$stage/devbox-mirror.sources"))")
        fi
        # Disable the stock public archive: apt silently ignores *.disabled files.
        if [[ -e $APT_STOCK_SOURCES ]]; then
            mv -f "$APT_STOCK_SOURCES" "$APT_STOCK_SOURCES.disabled"
            CHANGED+=("stock $APT_STOCK_SOURCES disabled")
        fi
    elif [[ -e $APT_MIRROR_SOURCES ]]; then
        rm -f "$APT_MIRROR_SOURCES" "$APT_MIRROR_KEY_PREFIX".asc "$APT_MIRROR_KEY_PREFIX".gpg
        CHANGED+=("apt mirror removed")
        if [[ -e $APT_STOCK_SOURCES.disabled && ! -e $APT_STOCK_SOURCES ]]; then
            mv -f "$APT_STOCK_SOURCES.disabled" "$APT_STOCK_SOURCES"
            CHANGED+=("stock $APT_STOCK_SOURCES restored")
        fi
    fi
}

main_apply_config() {
    local dir="" source=stdin
    while [[ $# -gt 0 ]]; do
        case $1 in
            --dir) [[ $# -ge 2 ]] || die 2 "--dir needs a value"; dir=$2; source=dir:$2; shift ;;
            --source) [[ $# -ge 2 ]] || die 2 "--source needs a value"; source=$2; shift ;;
            *) die 2 "apply-config: unknown option $1" ;;
        esac
        shift
    done
    need_root apply-config

    mkdir -p "$DEVBOX_STATE" /run/lock
    exec 9>/run/lock/devbox-apply-config.lock
    flock -w 300 9 || die 1 "another apply-config is running"

    local work
    work=$(mktemp -d /var/tmp/devbox-apply.XXXXXX)
    # shellcheck disable=SC2064
    trap "rm -rf '$work'" EXIT
    mkdir -p "$work/in" "$work/stage"

    if [[ -n $dir ]]; then
        [[ -d $dir ]] || die 2 "$dir is not a directory"
        cp -a "$dir/." "$work/in/"
    else
        [[ ! -t 0 ]] || die 2 "expected a tar archive on stdin (e.g. tar -cf - config | wsl -u root -- devbox apply-config)"
        tar -x -C "$work/in" --no-same-owner --no-same-permissions -f - 2>"$work/tar.err" ||
            die 2 "stdin is not a valid tar archive: $(head -n3 "$work/tar.err" | tr '\n' ' ')"
    fi
    local bad
    bad=$(find "$work/in" -mindepth 1 ! -type f ! -type d | head -n5)
    [[ -z $bad ]] || die 2 "the archive may only contain regular files and directories (found: ${bad//$work\/in\//})"

    # Locate config/ and ide/.
    local root=$work/in cfg="" ide=""
    if [[ ! -d $root/config && ! -d $root/ide ]]; then
        local sub
        sub=$(find "$root" -mindepth 1 -maxdepth 1 -type d -name 'devbox-bundle-*' | head -n1)
        [[ -n $sub ]] && root=$sub
    fi
    if [[ -d $root/config ]]; then
        cfg=$root/config
    elif [[ -e $root/devbox.json || -d $root/kilo || -d $root/maven || -d $root/certs ]]; then
        cfg=$root
    fi
    [[ -d $root/ide ]] && ide=$root/ide
    [[ -n $cfg || -n $ide ]] || die 2 "no config/ or ide/ folder found in the input"

    local user
    user=$(default_user)
    if [[ -n $cfg ]]; then
        [[ -d $cfg/certs ]] && apply_certs "$cfg/certs" "$work/stage"
        [[ -f $cfg/maven/settings.xml ]] && apply_maven "$cfg/maven/settings.xml" "$user"
        [[ -d $cfg/kilo ]] && apply_kilo "$cfg/kilo" "$work/stage"
        if [[ -f $cfg/devbox.json ]]; then
            apply_proxy "$cfg/devbox.json" "$work/stage"
            apply_apt_mirror "$cfg/devbox.json" "$cfg" "$work/stage"
            apply_egress "$cfg/devbox.json" "$work/stage"
        fi
    fi
    if [[ -n $ide ]]; then
        [[ -n $user ]] || die 1 "ide/ needs the default user: run 'devbox create-user <name>' first"
        stage_ide "$ide" "$user"
    fi

    {
        echo "source=$source"
        echo "date=$(date -u +%Y-%m-%dT%H:%M:%SZ)"
        echo "sha256=$(cd "$work/in" && find . -type f -print0 | sort -z | xargs -0 -r sha256sum | sha256sum | cut -d' ' -f1)"
    } > "$DEVBOX_STATE/applied-config"

    if [[ ${#CHANGED[@]} -eq 0 ]]; then
        info "apply-config: nothing changed (already applied)"
    else
        info "apply-config: updated:"
        printf '  - %s\n' "${CHANGED[@]}" >&2
    fi
    if [[ ${#REFUSED[@]} -gt 0 ]]; then
        die 1 "apply-config: ${#REFUSED[@]} path(s) in the home directory refused (symbolic links): ${REFUSED[*]}"
    fi
}
