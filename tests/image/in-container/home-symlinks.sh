#!/bin/bash
# Runs inside toolbox-oci with --network none, as root, in a fresh container (issue #58, audit M1).
# The default user plants symbolic links on the paths that `devbox apply-config` and
# `devbox create-user` manage in the home directory, pointing to root-owned system files.
# Before the fix root followed them (append + chown to /etc/shadow, writes into /etc/sudoers.d).
# Mounts: /tests (tests/image), /config-templates (config-templates).
set -uo pipefail
# shellcheck source=tests/image/lib/assert.sh
. /tests/lib/assert.sh

H=/home/dev
# state <file>...: owner, mode and content hash of each file (or "missing")
state() {
    local f
    for f in "$@"; do
        if [[ -e $f ]]; then
            printf '%s %s %s\n' "$f" "$(stat -c '%U:%G %a' "$f")" "$(sha256sum < "$f" | cut -d' ' -f1)"
        else
            printf '%s missing\n' "$f"
        fi
    done
}
as_dev() { runuser -u dev -- "$@"; }

section "setup"
check "devbox create-user dev" devbox create-user dev
printf '# devbox symlink test (must stay root-owned and unchanged)\n' > /etc/sudoers.d/90-devbox-test
chmod 0440 /etc/sudoers.d/90-devbox-test
TARGETS=(/etc/shadow /etc/sudoers /etc/sudoers.d/90-devbox-test)
check "sudoers target exists" test -f /etc/sudoers
initial=$(state /etc/sudoers /etc/sudoers.d/90-devbox-test)
work=$(mktemp -d)
mkdir -p "$work/in/config"
cp -R /config-templates/maven "$work/in/config/"
python3 -I /tests/fixtures/make_ide_fixtures.py "$work/in/ide"
apply() { tar -C "$work/in" -cf - config ide | devbox apply-config 2>&1; }

section "symbolic links on managed files (#58)"
as_dev rm -f $H/.m2/settings.xml
as_dev mkdir -p $H/.m2 $H/.vscode-server/data/Machine
as_dev ln -s /etc/shadow $H/.vscode-server/server-env-setup
as_dev ln -s /etc/sudoers.d/90-devbox-test $H/.vscode-server/data/Machine/settings.json
as_dev ln -s /etc/sudoers $H/.m2/settings.xml
before=$(state "${TARGETS[@]}")
out=$(apply)
rc=$?
check_eq "apply-config fails when managed paths are links" 1 "$rc"
check_match "server-env-setup refused" "refusing to write $H/.vscode-server/server-env-setup: .*symbolic link" "$out"
check_match "Machine/settings.json refused" "refusing to write $H/.vscode-server/data/Machine/settings.json: .*symbolic link" "$out"
check_match "home .m2/settings.xml refused" "refusing to write $H/.m2/settings.xml: .*symbolic link" "$out"
check_eq "targets unchanged (content, owner, mode)" "$before" "$(state "${TARGETS[@]}")"
for t in "${TARGETS[@]}"; do
    check_eq "$t still root-owned" root "$(stat -c %U "$t")"
done
check "the links themselves are left in place" test -L $H/.m2/settings.xml -a -L $H/.vscode-server/server-env-setup
check "the rest of the configuration was applied (global settings.xml)" cmp /config-templates/maven/settings.xml /etc/maven/settings.xml
check "VS Code Server staged next to the refused files" test -x $H/.vscode-server/bin/0123456789abcdef0123456789abcdef01234567/bin/code-server
check_eq "files written in the home belong to dev" "" "$(find $H -xdev ! -user dev -printf '%p %u\n' | head -n5)"

section "symbolic links on managed directories (#58)"
as_dev rm -f $H/.m2/settings.xml $H/.vscode-server/server-env-setup $H/.vscode-server/data/Machine/settings.json
as_dev rm -rf $H/.m2 $H/.vscode-server/data
as_dev ln -s /etc/sudoers.d $H/.m2
as_dev ln -s /etc $H/.vscode-server/data
before=$(state "${TARGETS[@]}" /etc/sudoers.d/settings.xml /etc/Machine)
out=$(apply)
rc=$?
check_eq "apply-config fails when a managed directory is a link" 1 "$rc"
check_match "home .m2 link refused" "refusing to write $H/.m2/settings.xml: $H/.m2 is a symbolic link" "$out"
check_match "home .vscode-server/data link refused" "refusing to write $H/.vscode-server/data/Machine/settings.json: $H/.vscode-server/data is a symbolic link" "$out"
check_eq "nothing created or changed through the links" "$before" "$(state "${TARGETS[@]}" /etc/sudoers.d/settings.xml /etc/Machine)"
check "server-env-setup written (not a link)" grep -q devbox-kilo.sh $H/.vscode-server/server-env-setup
check_eq "server-env-setup belongs to dev" dev "$(stat -c %U $H/.vscode-server/server-env-setup)"

section "create-user with a planted link (#58)"
before=$(state /etc/sudoers.d/settings.xml)
out=$(devbox create-user dev 2>&1)
check_eq "create-user fails on a linked ~/.m2" 1 "$?"
check_match "create-user names the link" "$H/.m2 is a symbolic link" "$out"
check_eq "nothing written into /etc/sudoers.d" "$before" "$(state /etc/sudoers.d/settings.xml)"

section "links removed: apply-config writes as the user"
as_dev rm -f $H/.m2 $H/.vscode-server/data
out=$(apply)
check_eq "apply-config succeeds" 0 "$?"
check "home .m2/settings.xml installed" cmp /config-templates/maven/settings.xml $H/.m2/settings.xml
check_eq "home .m2/settings.xml dev 600" "dev:dev 600" "$(stat -c '%U:%G %a' $H/.m2/settings.xml)"
check_eq "home .m2 dev 700" "dev:dev 700" "$(stat -c '%U:%G %a' $H/.m2)"
check_eq "Machine/settings.json belongs to dev" dev "$(stat -c %U $H/.vscode-server/data/Machine/settings.json)"
check_eq "every file in the home belongs to dev" "" "$(find $H -xdev ! -user dev -printf '%p %u\n' | head -n5)"
out=$(apply)
check_match "second apply-config: nothing changed" 'nothing changed' "$out"
# (create-user rewrites /etc/shadow itself: passwd -l root; checked by owner and content below)
check_eq "sudoers files unchanged at the end" "$initial" "$(state /etc/sudoers /etc/sudoers.d/90-devbox-test)"
for t in "${TARGETS[@]}"; do
    check_eq "$t root-owned at the end" root "$(stat -c %U "$t")"
done
check_eq "/etc/shadow has no devbox line" 0 "$(grep -c devbox /etc/shadow)"

summary "home-symlinks"
