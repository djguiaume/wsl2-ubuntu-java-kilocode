# shellcheck shell=sh
# devbox-node: Node.js trusts the system CA store (with the certificates of config/certs), and
# global npm installs (prefix=${HOME}/.local in /etc/npmrc) are on the PATH.
NODE_EXTRA_CA_CERTS=/etc/ssl/certs/ca-certificates.crt
export NODE_EXTRA_CA_CERTS
case ":$PATH:" in
    *":$HOME/.local/bin:"*) ;;
    *) [ -n "${HOME:-}" ] && PATH="$HOME/.local/bin:$PATH" && export PATH ;;
esac
