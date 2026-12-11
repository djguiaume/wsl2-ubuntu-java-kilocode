#!/bin/bash
# Runs inside toolbox-oci WITH network access to a Maven repository (plugins are downloaded).
# Builds the Java 8 and Java 21 sample projects through the toolchains of /etc/maven/toolchains.xml,
# each time with Maven itself running on a different JDK (issue #13).
# Mounts: /tests, /config-templates, optional /test-ca.crt. Env: TEST_PROXY (http://host:port),
# TEST_MIRROR (default https://repo.maven.apache.org/maven2).
set -uo pipefail
# shellcheck source=tests/image/lib/assert.sh
. /tests/lib/assert.sh

mirror=${TEST_MIRROR:-https://repo.maven.apache.org/maven2}
work=$(mktemp -d)
mkdir -p "$work/config/maven" "$work/config/certs"
python3 -I - "$mirror" "${TEST_PROXY:-}" /config-templates/maven/settings.xml "$work/config/maven/settings.xml" <<'PY'
import re, sys, urllib.parse
mirror, proxy, src, dst = sys.argv[1:5]
s = open(src).read()
s = s.replace("https://nexus.example.internal/repository/maven-public/", mirror)
s = re.sub(r"\s*<servers>.*?</servers>", "", s, flags=re.S)
if proxy:
    u = urllib.parse.urlparse(proxy)
    s = s.replace("<active>false</active>", "<active>true</active>")
    s = s.replace("<host>proxy.example.internal</host>", "<host>%s</host>" % u.hostname)
    s = s.replace("<port>8080</port>", "<port>%d</port>" % (u.port or 3128))
open(dst, "w").write(s)
PY
[[ -s /test-ca.crt ]] && cp /test-ca.crt "$work/config/certs/build-proxy-ca.crt"

section "Maven settings from the template + toolchains samples (#13, #14)"
check "apply-config with the filled-in Maven template" bash -c "tar -C '$work' -cf - config | devbox apply-config"
check_eq "mirror from the template is used" "$mirror" "$(python3 -I /usr/lib/devbox/devboxlib.py maven-mirror /etc/maven/settings.xml)"
cp -R /tests/projects "$work/projects"

build() { # <project> <jdk running maven>
    # Maven Central rate-limits shared CI runners (HTTP 429): retry transfer errors with backoff.
    local out rc attempt
    for attempt in 1 2 3 4; do
        rc=0
        out=$(cd "$work/projects/$1" && JAVA_HOME=/usr/lib/jvm/temurin-$2 mvn -B -q -ntp package 2>&1) || rc=$?
        if [[ $rc -eq 0 ]] || ! grep -qE 'Could not transfer|Too Many Requests|status code: 5[0-9][0-9]' <<<"$out"; then
            break
        fi
        sleep $((attempt * 20))
    done
    printf '%s\n' "$out"
    return "$rc"
}
major() { # <jar> <class>
    unzip -p "$1" "$2" | head -c 8 | od -An -tu1 | awk '{print $8}'
}

out=$(build java8-app 21)
check_eq "java8-app builds (Maven on JDK 21, toolchain 8)" 0 "$?"
[[ $T_FAIL -eq 0 ]] || echo "$out" | tail -n 30
jar8=$work/projects/java8-app/target/java8-app-1.0.0.jar
check_eq "java8-app class file is Java 8 (major 52)" 52 "$(major "$jar8" example/legacy/App.class)"
check_match "java8-app runs on temurin-8" 'java8-app OK java.version=1\.8\.0_' "$(/usr/lib/jvm/temurin-8/bin/java -jar "$jar8")"
check_match "toolchain temurin-8 selected" 'Toolchain|toolchain' "$(cd "$work/projects/java8-app" && JAVA_HOME=/usr/lib/jvm/temurin-21 mvn -B -ntp -X compile 2>&1 | grep -iE 'toolchain.*temurin-8|jdkHome.*temurin-8' | head -n 3)"

out=$(build java21-app 8)
check_eq "java21-app builds (Maven on JDK 8, toolchain 21)" 0 "$?"
[[ $T_FAIL -eq 0 ]] || echo "$out" | tail -n 30
jar21=$work/projects/java21-app/target/java21-app-1.0.0.jar
check_eq "java21-app class file is Java 21 (major 65)" 65 "$(major "$jar21" example/modern/App.class)"
check_match "java21-app runs on temurin-21" 'java21-app OK java.version=21\.' "$(/usr/lib/jvm/temurin-21/bin/java -jar "$jar21")"

out=$(build java21-app 17)
check_eq "java21-app builds with Maven on JDK 17" 0 "$?"

summary "maven-toolchains"
