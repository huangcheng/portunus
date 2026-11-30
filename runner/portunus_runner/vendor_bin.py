"""Link vendor CLIs from the host's vendor-bin mount into /usr/local/bin.

Manifests and wrappers call vendor CLIs at /usr/local/bin/<name>, but the binaries live
on the host (docker-compose.runner.yml) so a container recreate keeps them. Runs before
the runner starts; a filesystem error is logged and startup continues so it cannot
crash-loop, but a missing CLI then surfaces as "command not found" at tool-call time.
"""

from __future__ import annotations

import os
import sys
from pathlib import Path

# Keep in step with portunus_skill_bridge.provision_paths (VENDOR_BIN, LINKED_DIR), which
# decides where fleet sync installs; a mismatch makes every vendor CLI vanish.
VENDOR_BIN = Path("/var/lib/portunus/vendor-bin")
LINK_DIR = Path("/usr/local/bin")


def _ours(p: Path, vendor_bin: Path) -> bool:
    return p.is_symlink() and os.readlink(p).startswith(f"{vendor_bin}/")


def _path_dirs(link_dir: Path) -> tuple[Path, ...]:
    dirs = [Path(d) for d in os.environ.get("PATH", "").split(os.pathsep) if d]
    return (link_dir, *dirs)


def sync(
    vendor_bin: Path = VENDOR_BIN,
    link_dir: Path = LINK_DIR,
    path_dirs: tuple[Path, ...] | None = None,
) -> list[str]:
    """Make ``link_dir`` mirror ``vendor_bin``; returns warnings for skipped files.

    A vendor file never shadows a command already reachable on ``path_dirs`` (default:
    ``link_dir`` plus the runner's PATH).
    """
    if path_dirs is None:
        path_dirs = _path_dirs(link_dir)
    warnings: list[str] = []
    for p in link_dir.iterdir():
        if _ours(p, vendor_bin) and not p.exists():
            p.unlink()  # its binary was removed; links survive `docker restart`
    if not vendor_bin.is_dir():
        return warnings
    for f in sorted(vendor_bin.iterdir()):
        target = link_dir / f.name
        if not f.is_file() or not os.access(f, os.X_OK):
            if _ours(target, vendor_bin):
                target.unlink()  # non-runnable vendor entry must not keep a live link
            continue
        clash = [d for d in path_dirs if d != link_dir and (d / f.name).exists()]
        if _ours(target, vendor_bin):
            if os.readlink(target) == str(f) and not clash:
                continue
            target.unlink()
        elif target.exists():
            clash.insert(0, link_dir)
        if clash:
            warnings.append(f"vendor-bin/{f.name} would shadow {clash[0] / f.name}; skipped")
            continue
        if target.is_symlink():
            target.unlink()  # dangling, so it shadows nothing
        target.symlink_to(f)
    return warnings


def main() -> int:
    # Linking is best-effort: a permission error must not prevent the runner from starting.
    try:
        for w in sync():
            print(w, file=sys.stderr)
    except OSError as e:
        print(f"vendor-bin: {e} (continuing)", file=sys.stderr)
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
