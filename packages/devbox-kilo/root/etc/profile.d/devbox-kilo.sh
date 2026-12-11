# shellcheck shell=sh
# devbox-kilo: keep the Kilo CLI (and the copies shipped by the IDE extensions) offline.
# The managed /etc/kilo config alone does not stop telemetry, the models catalogue fetch or the
# upgrade check (docs/poc/kilo-cli.md, docs/kilo-config.md). Same values in /etc/environment.
KILO_TELEMETRY_LEVEL=off
KILO_DISABLE_MODELS_FETCH=1
KILO_DISABLE_AUTOUPDATE=1
KILO_DISABLE_SHARE=1
KILO_DISABLE_SESSION_INGEST=1
KILO_DISABLE_LSP_DOWNLOAD=1
KILO_DISABLE_DEFAULT_PLUGINS=1
KILO_DISABLE_EXTERNAL_SKILLS=1
KILO_DISABLE_CLAUDE_CODE=1
KILO_DATA_COLLECTION=deny
# Ignore project configuration (kilo.json[c], .kilo/ in a repository): a cloned repository must
# not be able to define MCP servers (commands Kilo starts) or permissions (audit M2). Team rules
# come from the managed /etc/kilo/rules instead (docs/kilo-config.md).
KILO_DISABLE_PROJECT_CONFIG=1
export KILO_TELEMETRY_LEVEL KILO_DISABLE_MODELS_FETCH KILO_DISABLE_AUTOUPDATE KILO_DISABLE_SHARE \
    KILO_DISABLE_SESSION_INGEST KILO_DISABLE_LSP_DOWNLOAD KILO_DISABLE_DEFAULT_PLUGINS \
    KILO_DISABLE_EXTERNAL_SKILLS KILO_DISABLE_CLAUDE_CODE KILO_DATA_COLLECTION KILO_DISABLE_PROJECT_CONFIG
