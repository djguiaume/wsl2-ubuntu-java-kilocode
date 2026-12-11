"""Create fake IDE payloads with the layout of the real ones (for tests/image only):
  ide/vscode/vscode-server-linux-x64.tar.gz   product.json, node, bin/code-server (fake CLI)
  ide/vscode/extensions/kilo-code.vsix        extension/package.json
  ide/jetbrains/ideaIU-2025.3.tar.gz          idea-IU-253.1.2/product-info.json
  ide/jetbrains/plugins/kilocode.zip          kilocode/lib/kilocode.jar
Usage: make_ide_fixtures.py <out-dir/ide>"""
import io
import json
import os
import sys
import tarfile
import zipfile

COMMIT = "0123456789abcdef0123456789abcdef01234567"

FAKE_CLI = r"""#!/bin/bash
# Fake VS Code Server CLI: --list-extensions [--show-versions], --install-extension <vsix> [--force]
ext="$HOME/.vscode-server/extensions"
case "$1" in
  --list-extensions)
    for d in "$ext"/*/; do [ -f "$d/package.json" ] || continue
      python3 -I -c 'import json,sys; p=json.load(open(sys.argv[1])); print("%s.%s@%s" % (p["publisher"], p["name"], p["version"]))' "$d/package.json"
    done ;;
  --install-extension)
    id=$(python3 -I -c 'import json,sys,zipfile; p=json.loads(zipfile.ZipFile(sys.argv[1]).read("extension/package.json")); print("%s.%s-%s" % (p["publisher"], p["name"], p["version"]))' "$2") || exit 1
    tmp=$(mktemp -d); unzip -q "$2" 'extension/*' -d "$tmp" || exit 1
    mkdir -p "$ext"; rm -rf "$ext/$id"; mv "$tmp/extension" "$ext/$id"; rm -rf "$tmp"
    echo "Extension '$id' was successfully installed." ;;
  *) echo "fake code-server: unsupported $*" >&2; exit 2 ;;
esac
"""


def add(tar, name, data, mode=0o644):
    info = tarfile.TarInfo(name)
    data = data.encode() if isinstance(data, str) else data
    info.size = len(data)
    info.mode = mode
    tar.addfile(info, io.BytesIO(data))


def main(out):
    os.makedirs(os.path.join(out, "vscode", "extensions"), exist_ok=True)
    os.makedirs(os.path.join(out, "jetbrains", "plugins"), exist_ok=True)
    with tarfile.open(os.path.join(out, "vscode", "vscode-server-linux-x64.tar.gz"), "w:gz") as t:
        top = "vscode-server-linux-x64/"
        add(t, top + "product.json", json.dumps({"commit": COMMIT, "quality": "stable", "version": "1.99.0"}))
        add(t, top + "node", "#!/bin/sh\necho v20.0.0\n", 0o755)
        add(t, top + "bin/code-server", FAKE_CLI, 0o755)
    with zipfile.ZipFile(os.path.join(out, "vscode", "extensions", "kilo-code.vsix"), "w") as z:
        z.writestr("extension/package.json", json.dumps({"publisher": "kilocode", "name": "kilo-code", "version": "9.9.9"}))
        z.writestr("extension.vsixmanifest", "<PackageManifest/>")
    with tarfile.open(os.path.join(out, "jetbrains", "ideaIU-2025.3.tar.gz"), "w:gz") as t:
        top = "idea-IU-253.1.2/"
        add(t, top + "product-info.json", json.dumps({"name": "IntelliJ IDEA", "version": "2025.3", "buildNumber": "253.1.2",
                                                      "productCode": "IU", "dataDirectoryName": "IntelliJIdea2025.3"}))
        add(t, top + "bin/remote-dev-server.sh", "#!/bin/sh\nexit 0\n", 0o755)
    with zipfile.ZipFile(os.path.join(out, "jetbrains", "plugins", "kilocode.zip"), "w") as z:
        z.writestr("kilocode/lib/kilocode.jar", b"PK-fake-jar")


if __name__ == "__main__":
    main(sys.argv[1])
