"""Where fleet sync may install vendor CLIs so a runner recreate keeps them.

Stdlib only: deploy/discover-vendor-clis.py imports this even without pydantic.
``/usr/local/bin/<name>`` is stored in the runner's vendor-bin mount and symlinked
back on start; the host volumes below are mounted as-is (docker-compose.runner.yml).
"""

from __future__ import annotations

import re

# Paths are interpolated into remote shell commands by provision-vendor-clis.sh.
_SAFE_PATH = re.compile(r"/[A-Za-z0-9._+/-]+")

# Same host path inside and outside the runner; fixed in docker-compose.runner.yml.
VENDOR_BIN = "/var/lib/portunus/vendor-bin/"
LINKED_DIR = "/usr/local/bin/"
# Code mounts only: skill-state is writable by the child uid and must not hold binaries.
MOUNTED_DIRS = (
    "/var/lib/portunus/skills/",
    VENDOR_BIN,
)


def host_install_path(dest: str) -> str | None:
    """Host path fleet sync writes ``dest`` to, or None if the runner would not see it."""
    parts = dest.split("/")
    if not _SAFE_PATH.fullmatch(dest) or ".." in parts or parts[-1] in ("", "."):
        return None
    name = dest.removeprefix(LINKED_DIR)
    if name != dest:
        return None if "/" in name else VENDOR_BIN + name
    return dest if dest.startswith(MOUNTED_DIRS) else None
