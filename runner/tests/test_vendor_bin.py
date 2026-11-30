import os

from portunus_runner import vendor_bin


def _exe(p, body="#!/bin/sh\n"):
    p.write_text(body)
    p.chmod(0o755)
    return p


def _dirs(tmp_path):
    vb, links, usr_bin = (tmp_path / n for n in ("vendor-bin", "local-bin", "usr-bin"))
    for d in (vb, links, usr_bin):
        d.mkdir()
    return vb, links, usr_bin


def test_links_vendor_clis(tmp_path):
    vb, links, usr_bin = _dirs(tmp_path)
    cli = _exe(vb / "cubox-cli")
    (vb / "notes.txt").write_text("not executable")
    assert vendor_bin.sync(vb, links, (links, usr_bin)) == []
    assert os.readlink(links / "cubox-cli") == str(cli)
    assert not (links / "notes.txt").exists()
    # idempotent across restarts
    assert vendor_bin.sync(vb, links, (links, usr_bin)) == []


def test_never_shadows_image_tools(tmp_path):
    vb, links, usr_bin = _dirs(tmp_path)
    _exe(links / "node")
    (links / "python").symlink_to(links / "node")
    _exe(usr_bin / "curl")
    for n in ("node", "python", "curl"):
        _exe(vb / n)
    warnings = vendor_bin.sync(vb, links, (links, usr_bin))
    assert len(warnings) == 3
    assert not (links / "curl").exists()
    assert os.readlink(links / "python") == str(links / "node")


def test_unlinks_when_image_tool_appears_later(tmp_path):
    vb, links, usr_bin = _dirs(tmp_path)
    _exe(vb / "foo")
    assert vendor_bin.sync(vb, links, (links, usr_bin)) == []
    _exe(usr_bin / "foo")
    assert len(vendor_bin.sync(vb, links, (links, usr_bin))) == 1
    assert not (links / "foo").is_symlink()


def test_drops_links_whose_binary_is_gone(tmp_path):
    vb, links, usr_bin = _dirs(tmp_path)
    gone = _exe(vb / "old-cli")
    vendor_bin.sync(vb, links, (links, usr_bin))
    gone.unlink()
    (links / "unrelated").symlink_to(tmp_path / "missing")
    vendor_bin.sync(vb, links, (links, usr_bin))
    assert not (links / "old-cli").is_symlink()
    assert (links / "unrelated").is_symlink()  # not ours: left alone


def test_drops_link_when_vendor_entry_not_executable(tmp_path):
    vb, links, usr_bin = _dirs(tmp_path)
    cli = _exe(vb / "cubox-cli")
    vendor_bin.sync(vb, links, (links, usr_bin))
    cli.chmod(0o644)
    vendor_bin.sync(vb, links, (links, usr_bin))
    assert not (links / "cubox-cli").exists()


def test_replaces_dangling_foreign_link(tmp_path):
    vb, links, usr_bin = _dirs(tmp_path)
    cli = _exe(vb / "lark-cli")
    (links / "lark-cli").symlink_to(tmp_path / "old-install")
    assert vendor_bin.sync(vb, links, (links, usr_bin)) == []
    assert os.readlink(links / "lark-cli") == str(cli)


def test_default_shadow_check_uses_path(tmp_path, monkeypatch):
    vb, links, usr_bin = _dirs(tmp_path)
    venv_bin = tmp_path / "venv-bin"
    venv_bin.mkdir()
    _exe(venv_bin / "python")
    _exe(vb / "python")
    monkeypatch.setenv("PATH", f"{venv_bin}{os.pathsep}{usr_bin}")
    assert len(vendor_bin.sync(vb, links)) == 1
    assert not (links / "python").exists()


def test_missing_vendor_bin_is_a_no_op(tmp_path):
    _, links, usr_bin = _dirs(tmp_path)
    assert vendor_bin.sync(tmp_path / "absent", links, (links, usr_bin)) == []
