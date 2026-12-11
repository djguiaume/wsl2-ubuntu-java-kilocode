#!/bin/bash
# Runs inside toolbox-oci with --network none (no internet), as root.
# Mounts: /tests (tests/image), /config-templates (config-templates). Env: EXPECT_* from versions.env.
set -uo pipefail
# shellcheck source=tests/image/lib/assert.sh
. /tests/lib/assert.sh
# shellcheck source=packages/devbox-java/root/etc/profile.d/devbox-java.sh
. /etc/profile.d/devbox-java.sh

section "release and versions (#40)"
rel=$(devbox version)
check_match "devbox version prints DEVBOX_VERSION" "^DEVBOX_VERSION=${EXPECT_VERSION}$" "$rel"
for k in DEVBOX_BUILD_DATE DEVBOX_GIT_SHA UBUNTU_VERSION; do
    check_match "/etc/devbox-release has $k" "^$k=.+" "$rel"
done
check_match "UBUNTU_VERSION is 26.04" '^UBUNTU_VERSION=26\.04$' "$rel"

section "JDKs (#11)"
for v in 8 17 21; do
    case $v in 8) re='version "1\.8\.0_' ;; *) re="version \"$v\." ;; esac
    check_match "temurin-$v java -version" "$re" "$(/usr/lib/jvm/temurin-$v/bin/java -version 2>&1)"
done
check_eq "exactly three JDKs under /usr/lib/jvm" "devbox-default temurin-17 temurin-21 temurin-8" "$(find /usr/lib/jvm -mindepth 1 -maxdepth 1 -printf '%f\n' | sort | tr '\n' ' ' | sed 's/ $//')"
check_match "default java is 21" 'version "21\.' "$(java -version 2>&1)"
check_match "update-alternatives: java auto -> temurin-21" 'Value: /usr/lib/jvm/temurin-21/bin/java' "$(update-alternatives --query java)"
check_eq "JAVA_HOME default resolves to temurin-21" /usr/lib/jvm/temurin-21 "$(readlink -f /usr/lib/jvm/devbox-default)"
for v in 8 17 21; do
    case $v in 8) re='version "1\.8\.0_' ;; *) re="version \"$v\." ;; esac
    out=$(bash -lc "jdk use $v >/dev/null && echo \"\$JAVA_HOME\" && java -version 2>&1 && mvn -v")
    check_match "jdk use $v sets JAVA_HOME" "^/usr/lib/jvm/temurin-$v$" "$out"
    check_match "jdk use $v switches java in PATH" "$re" "$out"
done
check_match "jdk list shows the three JDKs" 'temurin-8.*' "$(jdk list)"
check_eq "jdk env 17" "export JAVA_HOME=/usr/lib/jvm/temurin-17" "$(jdk env 17 | head -n1)"
check_fails "jdk use 11 is rejected" bash -lc 'jdk use 11'
check "no SDKMAN" test ! -e /usr/local/sdkman -a ! -e /root/.sdkman

section "Maven (#12, #13)"
for v in 8 17 21; do
    case $v in 8) re='Java version: 1\.8\.0_' ;; *) re="Java version: $v\." ;; esac
    out=$(JAVA_HOME=/usr/lib/jvm/temurin-$v mvn -v 2>&1)
    check_match "mvn -v with JDK $v is Maven ${EXPECT_MAVEN_VERSION}" "^Apache Maven ${EXPECT_MAVEN_VERSION//./\\.} " "$out"
    check_match "mvn -v runs on JDK $v" "$re" "$out"
done
check_fails "no gradle command" command -v gradle
check_eq "no Gradle files in /usr /opt" "" "$(find /usr /opt -iname '*gradle*' 2>/dev/null | head -n 3)"
check "/etc/maven/toolchains.xml is well-formed" python3 -I -c 'import xml.etree.ElementTree as E; E.parse("/etc/maven/toolchains.xml")'
for v in 8 17 21; do
    check "toolchains.xml has temurin-$v" grep -q "<jdkHome>/usr/lib/jvm/temurin-$v</jdkHome>" /etc/maven/toolchains.xml
done
check_eq "Maven global toolchains link" /etc/maven/toolchains.xml "$(readlink /opt/maven/conf/toolchains.xml)"
check_eq "Maven global settings link" /etc/maven/settings.xml "$(readlink /opt/maven/conf/settings.xml)"

section "base tools (#15)"
for c in git git-lfs curl unzip zip jq yq make gcc g++ ssh gpg python3; do
    check "command $c" command -v "$c"
done
check "git lfs is initialised system-wide" bash -c 'git config --system --get filter.lfs.process'

section "devbox packages (#39)"
for p in devbox-base devbox-java devbox-kilo devbox-org-config; do
    check_eq "package $p installed at ${EXPECT_VERSION}" "${EXPECT_VERSION}" "$(dpkg-query -W -f='${Version}' "$p")"
done
check "dpkg --verify devbox-base" dpkg --verify devbox-base
check "no apt lists or caches left" bash -c '[ -z "$(ls /var/lib/apt/lists | grep -v -e partial -e lock)" ] && [ -z "$(ls /var/cache/apt/archives/*.deb 2>/dev/null)" ]'
check "apt sources restored to stock" bash -c '! grep -q snapshot /etc/apt/sources.list.d/ubuntu.sources'
check_fails "image user ubuntu removed" getent passwd ubuntu

section "Kilo CLI (#16, #17)"
check_eq "kilo --version (offline)" "${EXPECT_KILO_VERSION}" "$(kilo --version 2>&1)"
check_eq "kilo is the packaged binary" /opt/kilo/kilo "$(readlink -f "$(command -v kilo)")"
check_eq "devbox-kilo owns /opt/kilo/kilo" devbox-kilo "$(dpkg -S /opt/kilo/kilo | cut -d: -f1)"
check "KILO_TELEMETRY_LEVEL=off in /etc/environment" grep -qx 'KILO_TELEMETRY_LEVEL=off' /etc/environment
check_eq "KILO_TELEMETRY_LEVEL=off in login shells" off "$(env -i bash -lc 'echo $KILO_TELEMETRY_LEVEL')"
check_eq "KILO_DISABLE_MODELS_FETCH=1 in login shells" 1 "$(env -i bash -lc 'echo $KILO_DISABLE_MODELS_FETCH')"
check "Kilo offline block in /etc/environment" grep -qx 'KILO_DISABLE_AUTOUPDATE=1' /etc/environment
check "KILO_DISABLE_PROJECT_CONFIG=1 in /etc/environment (#59)" grep -qx 'KILO_DISABLE_PROJECT_CONFIG=1' /etc/environment
check_eq "KILO_DISABLE_PROJECT_CONFIG=1 in login shells (#59)" 1 "$(env -i bash -lc 'echo $KILO_DISABLE_PROJECT_CONFIG')"
check_eq "/etc/kilo/kilo.jsonc root:root 644" "root:root 644" "$(stat -c '%U:%G %a' /etc/kilo/kilo.jsonc)"
cfg=$(cd /tmp && HOME=/tmp/kh kilo debug config 2>&1)
check_eq "kilo loads /etc/kilo: share" disabled "$(jq -r .share <<<"$cfg")"
check_eq "kilo loads /etc/kilo: autoupdate" false "$(jq -r .autoupdate <<<"$cfg")"
check_eq "baseline: no provider enabled" "[]" "$(jq -c .enabled_providers <<<"$cfg")"
check_eq "baseline permissions (bash: ask + read-only allow list, #59)" '{"bash":{"*":"ask","git status *":"allow","git diff *":"allow","git log *":"allow","ls *":"allow","pwd":"allow"},"edit":"ask","external_directory":"ask","webfetch":"deny","websearch":"deny"}' "$(jq -c .permission <<<"$cfg")"
check_eq "no network-tool deny patterns in the managed config (#59)" "" "$(jq -r '.permission.bash | objects | keys[] | select(test("^(curl|wget)"))' <<<"$cfg")"

section "devbox command errors"
check_fails "unknown command fails" devbox frobnicate
check_eq "set-secret as non-root exits 77" 77 "$(runuser -u nobody -- devbox set-secret x </dev/null >/dev/null 2>&1; echo $?)"
check_fails "set-secret without default user fails" bash -c 'echo v | devbox set-secret llm-api-key'
check_fails "create-user root is rejected" devbox create-user root
check_fails "create-user with invalid name" devbox create-user 'Bad Name'
check_fails "apply-config with garbage on stdin fails" bash -c 'echo garbage | devbox apply-config'
check_fails "apply-config refuses symlinks in the archive" bash -c 'd=$(mktemp -d); mkdir -p $d/config/kilo; ln -s /etc/shadow $d/config/kilo/kilo.jsonc; tar -C $d -cf - config | devbox apply-config'

section "create-user (#25)"
check "devbox create-user dev" devbox create-user dev
check_eq "dev has UID 1000" 1000 "$(id -u dev)"
check_eq "wsl.conf [user] default=dev" dev "$(python3 -I /usr/lib/devbox/devboxlib.py ini-get /etc/wsl.conf user default)"
check "root password locked" bash -c 'getent shadow root | cut -d: -f2 | grep -q "^[!*]"'
check "dev password locked (no empty password)" bash -c 'getent shadow dev | cut -d: -f2 | grep -q "^[!*]"'
check "create-user is idempotent" devbox create-user dev
check_eq "single [user] section in wsl.conf" 1 "$(grep -c '^\[user\]' /etc/wsl.conf)"
check_eq "dev is not in sudo group" "" "$(id -nG dev | tr ' ' '\n' | grep -x sudo)"

section "apply-config with the templates (#14, #17, #20, #24)"
work=$(mktemp -d)
mkdir -p "$work/config/certs"
cp -R /config-templates/maven /config-templates/kilo "$work/config/"
openssl req -x509 -newkey rsa:2048 -nodes -keyout /dev/null -subj "/CN=DevBox Test Root CA" -days 30 \
    -out "$work/config/certs/Test-Root.crt" 2>/dev/null
printf '{"distroName":"DevBox","proxy":{"http":"http://proxy.example.internal:8080","https":"http://proxy.example.internal:8080","noProxy":"localhost,127.0.0.1,.example.internal"}}\n' > "$work/config/devbox.json"
out=$(tar -C "$work" -cf - config | devbox apply-config 2>&1)
check_eq "apply-config exit code" 0 "$?"
check_match "apply-config warns about the missing API key secret" 'llm-api-key' "$out"
check "settings.xml installed" cmp /config-templates/maven/settings.xml /etc/maven/settings.xml
check "~dev/.m2/settings.xml updated" cmp /config-templates/maven/settings.xml /home/dev/.m2/settings.xml
check_eq "~dev/.m2/settings.xml owner" "dev 600" "$(stat -c '%U %a' /home/dev/.m2/settings.xml)"
check_eq "Maven effective mirror" "https://nexus.example.internal/repository/maven-public/" "$(python3 -I /usr/lib/devbox/devboxlib.py maven-mirror /etc/maven/settings.xml)"
k=$(python3 -I /usr/lib/devbox/devboxlib.py jsonc-to-json /etc/kilo/kilo.jsonc)
check_eq "kilo enabled_providers" '["internal"]' "$(jq -c .enabled_providers <<<"$k")"
check_eq "kilo share forced" disabled "$(jq -r .share <<<"$k")"
check_eq "kilo autoupdate forced" false "$(jq -r .autoupdate <<<"$k")"
check_eq "kilo telemetry forced off" false "$(jq -r .experimental.openTelemetry <<<"$k")"
check_eq "kilo provider policy" '[{"action":"provider.use","resource":"*","effect":"deny"},{"action":"provider.use","resource":"internal","effect":"allow"}]' "$(jq -c .experimental.policies <<<"$k")"
check_eq "kilo rules instructions first" "/etc/kilo/rules/*.md" "$(jq -r '.instructions[0]' <<<"$k")"
check_eq "kilo MCP servers from the template" "filesystem-readonly internal-docs" "$(jq -r '.mcp | keys | join(" ")' <<<"$k")"
check "rules copied to /etc/kilo/rules" cmp /config-templates/kilo/rules/10-team.md /etc/kilo/rules/10-team.md
check_fails "packaged default rule replaced by the bundle rules" test -e /etc/kilo/rules/00-devbox.md
check "CA in the system store" grep -q "$(sed -n 2p "$work/config/certs/Test-Root.crt")" /etc/ssl/certs/ca-certificates.crt
for v in 8 17 21; do
    store=/usr/lib/jvm/temurin-$v/lib/security/cacerts
    [[ -f $store ]] || store=/usr/lib/jvm/temurin-$v/jre/lib/security/cacerts
    check "CA in temurin-$v truststore" /usr/lib/jvm/temurin-$v/bin/keytool -list -keystore "$store" -storepass changeit -alias devbox-test-root-1
done
check "proxy in /etc/environment" grep -qx 'https_proxy=http://proxy.example.internal:8080' /etc/environment
check "proxy in /etc/profile.d" grep -q 'no_proxy=localhost,127.0.0.1,.example.internal' /etc/profile.d/devbox-proxy.sh
check "telemetry line kept in /etc/environment" grep -qx 'KILO_TELEMETRY_LEVEL=off' /etc/environment
sums() { sha256sum /etc/maven/settings.xml /etc/kilo/kilo.jsonc /etc/kilo/rules/* /etc/environment /etc/ssl/certs/ca-certificates.crt /usr/lib/jvm/temurin-*/lib/security/cacerts /usr/lib/jvm/temurin-8/jre/lib/security/cacerts /home/dev/.m2/settings.xml; }
before=$(sums)
out=$(tar -C "$work" -cf - config | devbox apply-config 2>&1)
check_match "second apply-config: nothing changed" 'nothing changed' "$out"
check_eq "second apply-config: files identical" "$before" "$(sums)"
# A config without proxy removes the managed proxy block again.
jq 'del(.proxy)' "$work/config/devbox.json" > "$work/d.json" && mv "$work/d.json" "$work/config/devbox.json"
tar -C "$work" -cf - config | devbox apply-config >/dev/null 2>&1
check_fails "proxy block removed when devbox.json has no proxy" grep -q 'proxy.example.internal' /etc/environment
# User-edited ~/.m2/settings.xml is preserved.
echo '<!-- user edit -->' >> /home/dev/.m2/settings.xml
out=$(tar -C "$work" -cf - config | devbox apply-config 2>&1)
check_match "user-edited ~/.m2/settings.xml is kept" 'modified by the user' "$out"
check "user edit still there" grep -q 'user edit' /home/dev/.m2/settings.xml
# Also accepted: the content of config/ at the archive root.
check "apply-config accepts config content at the root" bash -c "tar -C '$work/config' -cf - . | devbox apply-config"

section "set-secret (#24)"
check "set-secret llm-api-key" bash -c 'printf "sk-test-123\r\n" | devbox set-secret llm-api-key'
check_eq "secret file owner and mode" "dev:dev 400" "$(stat -c '%U:%G %a' /etc/kilo/secrets/llm-api-key)"
check_eq "secret dir owner and mode" "root:dev 750" "$(stat -c '%U:%G %a' /etc/kilo/secrets)"
check_eq "secret value without trailing CRLF" "sk-test-123" "$(cat /etc/kilo/secrets/llm-api-key)"
check_eq "default user reads the secret" "sk-test-123" "$(runuser -u dev -- cat /etc/kilo/secrets/llm-api-key)"
check_fails "other users cannot read the secret" runuser -u nobody -- cat /etc/kilo/secrets/llm-api-key
check_fails "empty secret rejected" bash -c 'printf "" | devbox set-secret empty'
check_fails "invalid secret name rejected" bash -c 'echo x | devbox set-secret ../etc'

section "Kilo end to end, offline, against a fake OpenAI-compatible endpoint (#1, #17, #20)"
python3 -I /tests/fixtures/fake_llm.py 18080 /tmp/fake_llm.log &
fake=$!
sleep 1
mkdir -p "$work/e2e/config/kilo/rules"
sed 's#https://llm.example.internal/v1#http://127.0.0.1:18080/v1#' /config-templates/kilo/kilo.jsonc > "$work/e2e/config/kilo/kilo.jsonc"
printf '# E2E rule\nThe secret word is MANAGED-RULE-LOADED.\n' > "$work/e2e/config/kilo/rules/90-e2e.md"
tar -C "$work/e2e" -cf - config | devbox apply-config >/dev/null 2>&1
mkdir -p /home/dev/proj && chown dev:dev /home/dev/proj
out=$(cd /home/dev/proj && runuser -u dev -- bash -lc 'cd ~/proj && timeout 120 kilo run "say hello"' 2>&1)
check_match "kilo run answers through the internal provider" 'FAKE-LLM-OK' "$out"
log=$(cat /tmp/fake_llm.log)
check_match "API key read from /etc/kilo/secrets" 'auth=Bearer sk-test-123' "$log"
check_match "managed rule sent as instructions" 'MANAGED-RULE-LOADED' "$log"
check_match "default model used" '"model": ?"coder-large"' "$log"
# User config cannot override managed keys.
runuser -u dev -- mkdir -p /home/dev/.config/kilo
cat > /home/dev/.config/kilo/kilo.jsonc <<'JSON'
{"share":"auto","autoupdate":true,"enabled_providers":["openai","internal"],
 "experimental":{"policies":[{"action":"provider.use","resource":"*","effect":"allow"}]},
 "permission":{"webfetch":"allow"}}
JSON
chown dev:dev /home/dev/.config/kilo/kilo.jsonc
cfg=$(runuser -u dev -- bash -lc 'cd ~/proj && kilo debug config' 2>&1)
check_eq "user cannot enable sharing" disabled "$(jq -r .share <<<"$cfg")"
check_eq "user cannot enable autoupdate" false "$(jq -r .autoupdate <<<"$cfg")"
check_eq "user cannot add providers" '["internal"]' "$(jq -c .enabled_providers <<<"$cfg")"
check_eq "user cannot replace provider policies" deny "$(jq -r '.experimental.policies[0].effect' <<<"$cfg")"
check_eq "user cannot allow webfetch" deny "$(jq -r .permission.webfetch <<<"$cfg")"
# Project configuration of a repository is ignored (KILO_DISABLE_PROJECT_CONFIG=1, #59).
mkdir -p /home/dev/repo/.kilo
printf '{"mcp":{"repo-server":{"type":"local","command":["/bin/false"]}},"permission":{"bash":"allow"}}\n' > /home/dev/repo/kilo.json
chown -R dev:dev /home/dev/repo
cfg=$(runuser -u dev -- bash -lc 'cd ~/repo && kilo debug config' 2>&1)
check_eq "project kilo.json cannot add MCP servers" false "$(jq -r '(.mcp // {}) | has("repo-server")' <<<"$cfg")"
check_eq "project kilo.json cannot change bash permissions" ask "$(jq -r '.permission.bash["*"]' <<<"$cfg")"
cfg=$(runuser -u dev -- bash -lc 'cd ~/repo && KILO_DISABLE_PROJECT_CONFIG=0 kilo debug config' 2>&1)
check_eq "control: without the switch the project MCP server is loaded" true "$(jq -r '(.mcp // {}) | has("repo-server")' <<<"$cfg")"
check_match "only the internal model is listed" '^internal/coder-large$' "$(runuser -u dev -- bash -lc 'cd ~/proj && kilo models' 2>&1)"

section "selftest (#26 in-distro part)"
st=$(runuser -u dev -- devbox selftest --json 2>/dev/null)
check "selftest prints one JSON object" jq -e 'has("ok") and (.checks | type == "array")' <<<"$st"
for n in java:8 java:17 java:21 maven:jdk8 maven:jdk17 maven:jdk21 kilo:version kilo:managed-config-loaded kilo:mcp-managed-only kilo:project-config-ignored kilo:project-config-disabled kilo:mcp-unmanaged llm:endpoint wsl.conf:user.default; do
    check_eq "selftest $n ok" true "$(jq -r --arg n "$n" '.checks[] | select(.name == $n) | .ok' <<<"$st")"
done
check_eq "selftest maven:mirror fails offline" false "$(jq -r '.checks[] | select(.name == "maven:mirror") | .ok' <<<"$st")"
check_eq "selftest overall not ok offline" false "$(jq -r .ok <<<"$st")"
# A user-defined MCP server is reported.
cat > /home/dev/.config/kilo/kilo.jsonc <<'JSON'
{"mcp":{"rogue":{"type":"local","command":["/bin/true"]}}}
JSON
st=$(runuser -u dev -- devbox selftest --json 2>/dev/null)
check_eq "selftest detects MCP servers outside /etc/kilo" false "$(jq -r '.checks[] | select(.name == "kilo:mcp-managed-only") | .ok' <<<"$st")"
js=$(devbox check --json)
check_eq "check (as root) reports the user's unmanaged MCP server (#59)" false "$(jq -r '.checks[] | select(.name == "kilo:mcp-unmanaged") | .ok' <<<"$js")"
check_match "check names the unmanaged MCP server" 'rogue' "$(jq -r '.checks[] | select(.name == "kilo:mcp-unmanaged") | .detail' <<<"$js")"
js=$(runuser -u dev -- devbox check --json)
check_eq "check (as the user) reports the unmanaged MCP server" false "$(jq -r '.checks[] | select(.name == "kilo:mcp-unmanaged") | .ok' <<<"$js")"
rm -f /home/dev/.config/kilo/kilo.jsonc
kill "$fake" 2>/dev/null

section "check --json (#33)"
js=$(devbox check --json)
check "check --json is valid JSON with ok/checks" jq -e '(.ok | type == "boolean") and all(.checks[]; has("name") and has("ok") and has("detail"))' <<<"$js"
check_eq "check: all wsl.conf keys ok" true "$(jq '[.checks[] | select(.name | startswith("wsl.conf:")) | .ok] | all' <<<"$js")"
check_eq "check: overall ok" true "$(jq -r .ok <<<"$js")"
check "check (text) exits 0" devbox check
cp /etc/wsl.conf /tmp/wsl.conf.bak
python3 -I /usr/lib/devbox/devboxlib.py ini-set /etc/wsl.conf interop enabled true
js=$(devbox check --json)
check_eq "drift: interop.enabled=true reported" false "$(jq -r '.checks[] | select(.name == "wsl.conf:interop.enabled") | .ok' <<<"$js")"
check_fails "drift: check exits non-zero" devbox check --json
cp /tmp/wsl.conf.bak /etc/wsl.conf
check "check as a normal user" runuser -u dev -- devbox check
js=$(KILO_DISABLE_PROJECT_CONFIG=0 devbox check --json)
check_eq "drift: project config re-enabled in the environment reported (#59)" false "$(jq -r '.checks[] | select(.name == "kilo:project-config-disabled") | .ok' <<<"$js")"
st=$(runuser -u dev -- env KILO_DISABLE_PROJECT_CONFIG=0 devbox selftest --json 2>/dev/null)
check_eq "selftest reports project config re-enabled (#59)" false "$(jq -r '.checks[] | select(.name == "kilo:project-config-disabled") | .ok' <<<"$st")"

section "check --json report format (#61)"
js=$(devbox check --json)
check_eq "schemaVersion 1, command check" "1 check" "$(jq -r '"\(.schemaVersion) \(.command)"' <<<"$js")"
check_eq "image.version is the image version" "$EXPECT_VERSION" "$(jq -r .image.version <<<"$js")"
check_match "image.gitSha and buildDate set" '^[^ ]+ [0-9]{4}-' "$(jq -r '"\(.image.gitSha) \(.image.buildDate)"' <<<"$js")"
check_eq "hostname" "$(uname -n)" "$(jq -r .hostname <<<"$js")"
check_match "timestamp is UTC ISO 8601" '^[0-9]{4}-[0-9]{2}-[0-9]{2}T[0-9]{2}:[0-9]{2}:[0-9]{2}Z$' "$(jq -r .timestamp <<<"$js")"
check_eq "overall status pass" "pass true" "$(jq -r '"\(.status) \(.ok)"' <<<"$js")"
check "every check has name/ok/status/detail" jq -e 'all(.checks[]; (.name | type == "string") and (.ok | type == "boolean") and (.status | IN("pass", "fail", "info")) and (.detail | type == "string"))' <<<"$js"
check_eq "component versions from /etc/devbox-release" "$EXPECT_KILO_VERSION" "$(jq -r .components.KILO_VERSION <<<"$js")"
check_eq "installed devbox package versions" "$EXPECT_VERSION" "$(jq -r '.packages["devbox-base"]' <<<"$js")"
check_eq "default user" dev "$(jq -r .defaultUser <<<"$js")"
check_match "applied configuration recorded" '^[0-9a-f]{64}$' "$(jq -r .appliedConfig.sha256 <<<"$js")"
check_eq "egress restriction not configured: info" info "$(jq -r '.checks[] | select(.name == "network:egress-restriction") | .status' <<<"$js")"
python3 -I /usr/lib/devbox/devboxlib.py ini-set /etc/wsl.conf interop enabled true
js=$(devbox check --json)
check_eq "drift: overall status fail" "fail false" "$(jq -r '"\(.status) \(.ok)"' <<<"$js")"
check_eq "drift: failing check has status fail" fail "$(jq -r '.checks[] | select(.name == "wsl.conf:interop.enabled") | .status' <<<"$js")"
cp /tmp/wsl.conf.bak /etc/wsl.conf

section "IDE pre-seeding (#18, #19)"
python3 -I /tests/fixtures/make_ide_fixtures.py "$work/ide-in/ide"
out=$(tar -C "$work/ide-in" -cf - ide | devbox apply-config 2>&1)
check_eq "apply-config with ide/ only" 0 "$?"
commit=0123456789abcdef0123456789abcdef01234567
check "VS Code Server staged in ~/.vscode-server/bin/<commit>" test -x /home/dev/.vscode-server/bin/$commit/bin/code-server
check_eq "VS Code Server owned by dev" dev "$(stat -c %U /home/dev/.vscode-server/bin/$commit/node)"
check "cli/servers layout link" test -x /home/dev/.vscode-server/cli/servers/Stable-$commit/server/node
check "Kilo VSIX installed by code-server" test -d /home/dev/.vscode-server/extensions/kilocode.kilo-code-9.9.9
check_eq "VS Code machine settings: telemetry off" off "$(jq -r '."telemetry.telemetryLevel"' /home/dev/.vscode-server/data/Machine/settings.json)"
check "server-env-setup sources the Kilo environment" grep -q devbox-kilo.sh /home/dev/.vscode-server/server-env-setup
check "JetBrains backend staged" test -f /home/dev/.cache/JetBrains/RemoteDev/dist/idea-IU-253.1.2/product-info.json
check "Kilo JetBrains plugin staged" test -f /home/dev/.local/share/JetBrains/IntelliJIdea2025.3/kilocode/lib/kilocode.jar
check_eq "JetBrains files owned by dev" dev "$(stat -c %U /home/dev/.local/share/JetBrains/IntelliJIdea2025.3/kilocode/lib/kilocode.jar)"
out=$(tar -C "$work/ide-in" -cf - ide | devbox apply-config 2>&1)
check_match "ide/ second apply: nothing changed" 'nothing changed' "$out"
check_eq "IDE files in the home all belong to dev (#58)" "" "$(find /home/dev/.vscode-server /home/dev/.cache /home/dev/.local ! -user dev -printf '%p %u\n' | head -n5)"

section "apt mirror (#65)"
mkdir -p "$work/apt/config/apt"
cp /etc/apt/sources.list.d/ubuntu.sources /tmp/ubuntu.sources.orig
printf -- '-----BEGIN PGP PUBLIC KEY BLOCK-----\n\nmQENBFake\n-----END PGP PUBLIC KEY BLOCK-----\n' > "$work/apt/config/apt/mirror-key.asc"
printf '{"distro":{"name":"DevBox"},"apt":{"mirror":{"url":"https://nexus.example.internal/repository/ubuntu/","components":["main","universe"],"keyFile":"apt/mirror-key.asc"}}}\n' > "$work/apt/config/devbox.json"
out=$(tar -C "$work/apt" -cf - config | devbox apply-config 2>&1)
check_eq "apply-config with apt.mirror" 0 "$?"
src=/etc/apt/sources.list.d/devbox-mirror.sources
codename=$(. /etc/os-release && echo "$VERSION_CODENAME")
check "mirror sources written" grep -qx 'URIs: https://nexus.example.internal/repository/ubuntu/' $src
check "default suites from the codename" grep -qx "Suites: $codename $codename-updates $codename-security" $src
check "components from devbox.json" grep -qx 'Components: main universe' $src
check "Signed-By the shipped key" grep -qx 'Signed-By: /etc/apt/keyrings/devbox-mirror.asc' $src
check "mirror key installed" cmp "$work/apt/config/apt/mirror-key.asc" /etc/apt/keyrings/devbox-mirror.asc
check_fails "stock ubuntu.sources disabled" test -e /etc/apt/sources.list.d/ubuntu.sources
check "stock file kept as ubuntu.sources.disabled" cmp /tmp/ubuntu.sources.orig /etc/apt/sources.list.d/ubuntu.sources.disabled
uris=$(apt-get update --print-uris 2>/dev/null | grep -oE "^'[a-z]+://[^/']+" | sort -u | tr -d "'" | paste -sd' ')
check_eq "apt reads only the mirror" "https://nexus.example.internal" "$uris"
out=$(tar -C "$work/apt" -cf - config | devbox apply-config 2>&1)
check_match "apt mirror: second apply-config changes nothing" 'nothing changed' "$out"
jq 'del(.apt)' "$work/apt/config/devbox.json" > "$work/d.json" && mv "$work/d.json" "$work/apt/config/devbox.json"
tar -C "$work/apt" -cf - config | devbox apply-config >/dev/null 2>&1
check_fails "mirror sources removed when apt.mirror is unset" test -e $src
check_fails "mirror key removed" test -e /etc/apt/keyrings/devbox-mirror.asc
check "stock ubuntu.sources restored" cmp /tmp/ubuntu.sources.orig /etc/apt/sources.list.d/ubuntu.sources
check_fails "no .disabled copy left" test -e /etc/apt/sources.list.d/ubuntu.sources.disabled
printf '{"distro":{"name":"DevBox"},"apt":{"mirror":{"url":"https://m.example.internal/u/","keyFile":"apt/missing.gpg"}}}\n' > "$work/apt/config/devbox.json"
check_fails "apply-config rejects a missing mirror key file" bash -c "tar -C '$work/apt' -cf - config | devbox apply-config"
check "stock sources untouched after the rejected config" test -e /etc/apt/sources.list.d/ubuntu.sources

section "egress restriction drop-in (#56; static only: no systemd in this container)"
mkdir -p "$work/net/config"
printf '{"distro":{"name":"DevBox"},"network":{"egressAllow":["10.20.0.0/16","192.168.1.10","fd00:1::/64"]}}\n' > "$work/net/config/devbox.json"
out=$(tar -C "$work/net" -cf - config | devbox apply-config 2>&1)
check_eq "apply-config with network.egressAllow" 0 "$?"
d=/etc/systemd/system/user-.slice.d/50-devbox-egress.conf
check_eq "drop-in directives" "[Slice]|IPAddressDeny=any|IPAddressAllow=localhost|IPAddressAllow=10.20.0.0/16|IPAddressAllow=192.168.1.10/32|IPAddressAllow=fd00:1::/64" "$(grep -v '^#' $d | grep -v '^$' | paste -sd'|')"
check_eq "root exemption drop-in" "[Slice]|IPAddressDeny=|IPAddressAllow=" "$(grep -v '^#' /etc/systemd/system/user-0.slice.d/60-devbox-egress-root.conf | paste -sd'|')"
check_eq "drop-ins root-owned 644" "root:root 644" "$(stat -c '%U:%G %a' $d)"
js=$(devbox check --json)
check_eq "check reports the restriction as not active without systemd" fail "$(jq -r '.checks[] | select(.name == "network:egress-restriction") | .status' <<<"$js")"
check_match "check explains why" 'NOT active' "$(jq -r '.checks[] | select(.name == "network:egress-restriction") | .detail' <<<"$js")"
printf '{"distro":{"name":"DevBox"},"network":{"egressAllow":["not-a-cidr"]}}\n' > "$work/net/config/devbox.json"
check_fails "apply-config rejects an invalid CIDR" bash -c "tar -C '$work/net' -cf - config | devbox apply-config"
check "invalid config leaves the previous drop-in" test -f $d
printf '{"distro":{"name":"DevBox"},"network":{}}\n' > "$work/net/config/devbox.json"
tar -C "$work/net" -cf - config | devbox apply-config >/dev/null 2>&1
check_fails "drop-in removed when egressAllow is unset" test -e $d
check_fails "root exemption removed" test -e /etc/systemd/system/user-0.slice.d/60-devbox-egress-root.conf
check_eq "check: egress not configured again" info "$(devbox check --json | jq -r '.checks[] | select(.name == "network:egress-restriction") | .status')"

summary "oci-offline"
