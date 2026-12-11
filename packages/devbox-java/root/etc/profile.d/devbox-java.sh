# shellcheck shell=sh
# devbox-java: default JAVA_HOME / MAVEN_HOME and the `jdk` shell function.
if [ -z "${JAVA_HOME:-}" ] && [ -d /usr/lib/jvm/devbox-default ]; then
    JAVA_HOME=/usr/lib/jvm/devbox-default
    export JAVA_HOME
fi
MAVEN_HOME=/opt/maven
export MAVEN_HOME
if [ -r /usr/lib/devbox/jdk.sh ]; then
    # shellcheck source=packages/devbox-java/root/usr/lib/devbox/jdk.sh
    . /usr/lib/devbox/jdk.sh
fi
