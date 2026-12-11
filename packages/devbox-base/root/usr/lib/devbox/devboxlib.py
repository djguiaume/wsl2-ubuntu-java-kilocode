#!/usr/bin/python3 -I
"""Helpers of the devbox command that are easier in Python than in shell.

Only the Python standard library is used. Sub-commands:
  jsonc-to-json FILE             print FILE (JSON with comments / trailing commas) as JSON
  kilo-render BASELINE [IT_FILE] print the managed Kilo config: baseline <- IT file <- locked keys
  kilo-file-refs FILE            print the {file:...} paths referenced by a JSON/JSONC file
  ini-get FILE SECTION KEY       print a value of an INI file (wsl.conf), exit 1 if absent
  ini-set FILE SECTION KEY VALUE set a value, keeping every other line and comment
  xml-check FILE                 exit 0 if FILE is well-formed XML
  maven-mirror FILE              print the first <mirror><url> of a Maven settings.xml
  devbox-proxy FILE              print http/https/no proxy lines (KEY=value) from devbox.json
  egress-dropin FILE             print the systemd user-slice drop-in for network.egressAllow of
                                 devbox.json (nothing when unset or empty)
  apt-mirror-sources FILE CODENAME SIGNED_BY
                                 print the deb822 sources for apt.mirror of devbox.json (nothing
                                 when apt.mirror.url is unset or empty)
  apt-mirror-keyfile FILE        print apt.mirror.keyFile of devbox.json (validated, may be empty)
  mcp-unmanaged MANAGED FILE...  print the MCP server names defined in the user config FILEs
                                 that the managed config does not define (one per line)
  json-field FILE PATH           print a field (dot path) of a JSON/JSONC file
  vsix-id FILE                   print publisher.name@version of a VS Code extension package
  zip-topdir FILE                print the single top-level folder of a zip (plugin archives)
"""
import json
import re
import sys
import xml.etree.ElementTree as ET


def strip_jsonc(text):
    """Remove // and /* */ comments and trailing commas outside strings."""
    out = []
    i, n = 0, len(text)
    in_str = False
    while i < n:
        c = text[i]
        if in_str:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(text[i + 1])
                i += 2
                continue
            if c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
            out.append(c)
            i += 1
        elif text.startswith("//", i):
            j = text.find("\n", i)
            i = n if j < 0 else j
        elif text.startswith("/*", i):
            j = text.find("*/", i + 2)
            if j < 0:
                raise ValueError("unterminated /* comment")
            i = j + 2
        else:
            out.append(c)
            i += 1
    s = "".join(out)
    # trailing commas before } or ] (strings were already copied verbatim; a comma followed by
    # only whitespace and a closing bracket cannot occur inside a valid JSON string token here
    # because we only rewrite outside strings below)
    return _drop_trailing_commas(s)


def _drop_trailing_commas(s):
    out = []
    in_str = False
    i, n = 0, len(s)
    while i < n:
        c = s[i]
        if in_str:
            out.append(c)
            if c == "\\" and i + 1 < n:
                out.append(s[i + 1])
                i += 2
                continue
            if c == '"':
                in_str = False
            i += 1
            continue
        if c == '"':
            in_str = True
        elif c == ",":
            j = i + 1
            while j < n and s[j] in " \t\r\n":
                j += 1
            if j < n and s[j] in "}]":
                i += 1
                continue
        out.append(c)
        i += 1
    return "".join(out)


def load_jsonc(path):
    with open(path, encoding="utf-8-sig") as f:
        text = f.read()
    try:
        return json.loads(strip_jsonc(text))
    except ValueError as e:
        raise SystemExit("%s: invalid JSON/JSONC: %s" % (path, e))


def deep_merge(base, over):
    if isinstance(base, dict) and isinstance(over, dict):
        res = dict(base)
        for k, v in over.items():
            res[k] = deep_merge(base[k], v) if k in base else v
        return res
    return over


RULES_GLOB = "/etc/kilo/rules/*.md"


def kilo_render(baseline_path, it_path=None):
    cfg = load_jsonc(baseline_path)
    it = {}
    if it_path:
        it = load_jsonc(it_path)
        if not isinstance(it, dict):
            raise SystemExit("%s: top level must be a JSON object" % it_path)
        cfg = deep_merge(cfg, it)
    # Locked keys: whatever IT writes, these stay off.
    cfg["autoupdate"] = False
    cfg["share"] = "disabled"
    cfg.pop("autoshare", None)
    exp = cfg.setdefault("experimental", {})
    exp["openTelemetry"] = False
    instr = [x for x in (cfg.get("instructions") or []) if x != RULES_GLOB]
    cfg["instructions"] = [RULES_GLOB] + instr
    # Provider allowlist: by default exactly the providers IT defined.
    if "enabled_providers" not in it:
        cfg["enabled_providers"] = sorted((cfg.get("provider") or {}).keys())
    if not (it.get("experimental") or {}).get("policies"):
        exp["policies"] = [{"action": "provider.use", "resource": "*", "effect": "deny"}] + [
            {"action": "provider.use", "resource": p, "effect": "allow"}
            for p in cfg["enabled_providers"]
        ]
    model = cfg.get("model")
    if model and "/" in model and model.split("/", 1)[0] not in cfg["enabled_providers"]:
        raise SystemExit("kilo.jsonc: model %r uses a provider that is not in enabled_providers %r"
                         % (model, cfg["enabled_providers"]))
    header = ("// Managed Kilo configuration written by `devbox apply-config`. Do not edit:\n"
              "// it is regenerated from the bundle config/kilo/kilo.jsonc. Locked keys\n"
              "// (autoupdate, share, experimental.openTelemetry, rules instructions) are\n"
              "// always enforced.\n")
    return header + json.dumps(cfg, indent=2) + "\n"


def file_refs(path):
    with open(path, encoding="utf-8-sig") as f:
        text = f.read()
    return sorted(set(re.findall(r"\{file:([^}]+)\}", text)))


def ini_lines(path):
    try:
        with open(path) as f:
            return f.read().splitlines()
    except FileNotFoundError:
        return []


def ini_get(path, section, key):
    cur = None
    val = None
    for line in ini_lines(path):
        s = line.strip()
        if not s or s[0] in "#;":
            continue
        m = re.match(r"^\[([^\]]+)\]$", s)
        if m:
            cur = m.group(1).strip().lower()
            continue
        if cur == section.lower() and "=" in s:
            k, v = s.split("=", 1)
            if k.strip().lower() == key.lower():
                v = v.split("#", 1)[0].strip().strip('"')
                val = v  # last one wins, like WSL
    return val


def ini_set(path, section, key, value):
    lines = ini_lines(path)
    out, cur, done, sec_seen, insert_at = [], None, False, False, None
    for line in lines:
        s = line.strip()
        m = re.match(r"^\[([^\]]+)\]$", s)
        if m:
            if cur == section.lower() and not done:
                insert_at = len(out)
            cur = m.group(1).strip().lower()
            if cur == section.lower():
                sec_seen = True
            out.append(line)
            continue
        if cur == section.lower() and s and s[0] not in "#;" and "=" in s and \
                s.split("=", 1)[0].strip().lower() == key.lower():
            if not done:
                out.append("%s=%s" % (key, value))
                done = True
            continue  # drop duplicates
        out.append(line)
    if not done:
        if sec_seen:
            if insert_at is None:  # section is the last one
                while out and not out[-1].strip():
                    out.pop()
                out.append("%s=%s" % (key, value))
            else:
                j = insert_at
                while j > 0 and not out[j - 1].strip():
                    j -= 1
                out.insert(j, "%s=%s" % (key, value))
        else:
            if out and out[-1].strip():
                out.append("")
            out += ["[%s]" % section, "%s=%s" % (key, value)]
    with open(path, "w") as f:
        f.write("\n".join(out) + "\n")


def maven_mirror(path):
    root = ET.parse(path).getroot()
    for el in root.iter():
        if el.tag.split("}")[-1] == "mirror":
            for c in el:
                if c.tag.split("}")[-1] == "url" and c.text:
                    return c.text.strip()
    return None


def devbox_proxy(path):
    cfg = load_jsonc(path)
    p = cfg.get("proxy")
    if not p:
        return []
    if isinstance(p, str):
        p = {"http": p, "https": p}
    http = p.get("http") or p.get("url") or ""
    https = p.get("https") or p.get("url") or http
    noproxy = p.get("noProxy") or p.get("no_proxy") or p.get("bypass") or ""
    if isinstance(noproxy, list):
        noproxy = ",".join(noproxy)
    for v in (http, https, noproxy):
        if re.search(r"[\s\"'`$\\]", v):
            raise SystemExit("devbox.json: proxy values must not contain spaces, quotes, $ or \\")
    res = []
    if http:
        res.append("http_proxy=" + http)
    if https:
        res.append("https_proxy=" + https)
    if noproxy:
        res.append("no_proxy=" + noproxy)
    return res


EGRESS_HEADER = """\
# Managed by `devbox apply-config` from devbox.json network.egressAllow. Do not edit: the file is
# rewritten or removed on every apply-config.
# Restricts the network egress of every process in the user slices (login sessions and the
# user's systemd manager user@.service, which runs inside user-<uid>.slice) to the listed
# networks plus loopback. Root sessions are exempted by 60-devbox-egress-root.conf.
# UNTESTED on the WSL2 kernel: needs the unified cgroup v2 hierarchy and cgroup BPF support
# (docs/host-policy.md, "Per-distro egress restriction").
"""


def egress_allow(path):
    """Validated, normalised network.egressAllow of devbox.json ([] when unset)."""
    import ipaddress
    cfg = load_jsonc(path)
    net = cfg.get("network") or {}
    if not isinstance(net, dict):
        raise SystemExit("devbox.json: network must be an object")
    allow = net.get("egressAllow")
    if allow is None:
        return []
    if not isinstance(allow, list):
        raise SystemExit("devbox.json: network.egressAllow must be a list of CIDRs")
    res = []
    for a in allow:
        if not isinstance(a, str):
            raise SystemExit("devbox.json: network.egressAllow: %r is not a string" % (a,))
        try:
            n = ipaddress.ip_network(a.strip(), strict=False)
        except ValueError:
            raise SystemExit("devbox.json: network.egressAllow: %r is not an IPv4/IPv6 address or CIDR" % a)
        if str(n) not in res:
            res.append(str(n))
    return res


def egress_dropin(path):
    allow = egress_allow(path)
    if not allow:
        return ""
    lines = [EGRESS_HEADER, "[Slice]", "IPAddressDeny=any", "IPAddressAllow=localhost"]
    lines += ["IPAddressAllow=%s" % a for a in allow]
    return "\n".join(lines) + "\n"


SAFE_WORD = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._/+~-]*$")


def apt_mirror(path):
    cfg = load_jsonc(path)
    apt = cfg.get("apt") or {}
    m = apt.get("mirror") if isinstance(apt, dict) else None
    if not m:
        return None
    if isinstance(m, str):
        m = {"url": m}
    if not isinstance(m, dict):
        raise SystemExit("devbox.json: apt.mirror must be an object")
    url = (m.get("url") or "").strip()
    if not url:
        return None
    if not re.match(r"^https?://[^\s\"'`$\\]+$", url):
        raise SystemExit("devbox.json: apt.mirror.url must be an http(s) URL without spaces, quotes or $")
    out = {"url": url}
    for key in ("suites", "components"):
        v = m.get(key) or []
        if isinstance(v, str):
            v = v.split()
        if not isinstance(v, list) or not all(isinstance(x, str) and SAFE_WORD.match(x) for x in v):
            raise SystemExit("devbox.json: apt.mirror.%s must be a list of names" % key)
        out[key] = v
    kf = (m.get("keyFile") or "").strip()
    if kf and (not re.match(r"^[A-Za-z0-9._-]+(/[A-Za-z0-9._-]+)*\.(gpg|asc)$", kf)
               or ".." in kf.split("/")):
        raise SystemExit("devbox.json: apt.mirror.keyFile must be a relative path inside the config "
                         "folder ending in .gpg or .asc (e.g. apt/mirror-key.asc)")
    out["keyFile"] = kf
    return out


def apt_mirror_sources(path, codename, signed_by):
    m = apt_mirror(path)
    if not m:
        return ""
    if not SAFE_WORD.match(codename):
        raise SystemExit("invalid codename %r" % codename)
    suites = m["suites"] or [codename, codename + "-updates", codename + "-security"]
    comps = m["components"] or ["main", "restricted", "universe", "multiverse"]
    return ("# Managed by `devbox apply-config` from devbox.json apt.mirror. Do not edit: the file is\n"
            "# rewritten or removed on every apply-config. The stock ubuntu.sources is disabled while\n"
            "# this file exists (renamed to ubuntu.sources.disabled).\n"
            "Types: deb\n"
            "URIs: %s\n"
            "Suites: %s\n"
            "Components: %s\n"
            "Signed-By: %s\n" % (m["url"], " ".join(suites), " ".join(comps), signed_by))


def mcp_unmanaged(managed_path, files):
    managed = set(((load_jsonc(managed_path) or {}).get("mcp") or {}).keys())
    extra = []
    for f in files:
        try:
            cfg = load_jsonc(f)
        except (OSError, SystemExit):
            continue
        mcp = cfg.get("mcp") if isinstance(cfg, dict) else None
        if not isinstance(mcp, dict):
            continue
        for name, server in mcp.items():
            # {"enabled": false} alone only switches a server off: harmless.
            if isinstance(server, dict) and set(server) == {"enabled"} and server["enabled"] is False:
                continue
            if name not in managed and name not in extra:
                extra.append(name)
    return extra


def main(argv):
    if len(argv) < 2:
        print(__doc__, file=sys.stderr)
        return 2
    cmd, args = argv[1], argv[2:]
    if cmd == "jsonc-to-json":
        print(json.dumps(load_jsonc(args[0]), indent=2))
    elif cmd == "kilo-render":
        sys.stdout.write(kilo_render(args[0], args[1] if len(args) > 1 else None))
    elif cmd == "kilo-file-refs":
        for r in file_refs(args[0]):
            print(r)
    elif cmd == "ini-get":
        v = ini_get(*args)
        if v is None:
            return 1
        print(v)
    elif cmd == "ini-set":
        ini_set(*args)
    elif cmd == "xml-check":
        try:
            ET.parse(args[0])
        except (ET.ParseError, OSError) as e:
            print("%s: not well-formed XML: %s" % (args[0], e), file=sys.stderr)
            return 1
    elif cmd == "maven-mirror":
        v = maven_mirror(args[0])
        if not v:
            return 1
        print(v)
    elif cmd == "devbox-proxy":
        for line in devbox_proxy(args[0]):
            print(line)
    elif cmd == "egress-dropin":
        sys.stdout.write(egress_dropin(args[0]))
    elif cmd == "apt-mirror-sources":
        sys.stdout.write(apt_mirror_sources(args[0], args[1], args[2]))
    elif cmd == "apt-mirror-keyfile":
        m = apt_mirror(args[0])
        print(m["keyFile"] if m else "")
    elif cmd == "mcp-unmanaged":
        for name in mcp_unmanaged(args[0], args[1:]):
            print(name)
    elif cmd == "json-field":
        v = load_jsonc(args[0])
        for part in args[1].split("."):
            if not isinstance(v, dict) or part not in v:
                return 1
            v = v[part]
        print(v if isinstance(v, str) else json.dumps(v))
    elif cmd == "vsix-id":
        import zipfile
        with zipfile.ZipFile(args[0]) as z:
            pkg = json.loads(z.read("extension/package.json").decode("utf-8-sig"))
        print("%s.%s@%s" % (pkg["publisher"], pkg["name"], pkg["version"]))
    elif cmd == "zip-topdir":
        import zipfile
        with zipfile.ZipFile(args[0]) as z:
            tops = {n.split("/", 1)[0] for n in z.namelist() if n.strip("/")}
            bad = [n for n in z.namelist() if n.startswith("/") or ".." in n.split("/")]
        if bad or len(tops) != 1:
            print("%s: expected exactly one top-level folder and no absolute or '..' paths" % args[0],
                  file=sys.stderr)
            return 1
        print(tops.pop())
    else:
        print("devboxlib: unknown command " + cmd, file=sys.stderr)
        return 2
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv))
