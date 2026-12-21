#!/usr/bin/env python3
"""Exercise a private, loopback-only orca serve instance, without a desktop window."""

import json
import os
from pathlib import Path
import shutil
import signal
import socket
import subprocess
import tempfile
import time


def read_runtime(directory, child, port):
    """Trust a newly created local server only after verifying its process group."""
    marker = directory / "orca-runtime.json"
    deadline = time.monotonic() + 90
    while time.monotonic() < deadline:
        if child.poll() is not None:
            raise SystemExit(f"Private orca serve exited with status {child.returncode}")
        try:
            data = json.loads(marker.read_bytes())
        except (FileNotFoundError, json.JSONDecodeError):
            time.sleep(0.2)
            continue
        pid = data.get("pid")
        if not isinstance(pid, int) or pid <= 1 or os.getpgid(pid) != child.pid:
            raise SystemExit("Refusing an Orca instance outside the private process group")
        endpoints = data.get("transports", [])
        if not any(t.get("kind") == "unix" and t.get("endpoint") for t in endpoints):
            raise SystemExit("Private runtime has no Unix transport")
        if not any(t.get("kind") == "websocket" and t.get("endpoint", "").rstrip("/") ==
                   f"ws://127.0.0.1:{port}" for t in endpoints):
            raise SystemExit("Private runtime did not bind the requested loopback endpoint")
        return pid
    raise SystemExit("Timed out waiting for the private runtime")


def make_workspace(home, env):
    """Provide a known baseline and two local changes only in this temporary directory."""
    project = home / "Fixture"
    sources = project / "Sources"
    sources.mkdir(parents=True)
    feature = sources / "Feature.swift"
    feature.write_text("let probe = 1\n", encoding="utf-8")
    git = [
        "/usr/bin/git", "-c", "core.hooksPath=/dev/null", "-c", "user.name=Forcas",
        "-c", "user.email=forcas@example.invalid", "-c", "commit.gpgSign=false",
    ]
    for args in (["init", "-q", "--initial-branch=main"], ["add", "Sources/Feature.swift"],
                 ["commit", "-q", "-m", "Fixture"]):
        subprocess.run(git + args, cwd=project, env=env, check=True, timeout=10)
    feature.write_text("let probe = 2\n", encoding="utf-8")
    (sources / "Added.swift").write_text("let added = true\n", encoding="utf-8")


def stop_private_daemons(profile):
    """A worktree's PTY daemon can outlive serve. Match only this disposable runtime's executable."""
    prefix = str(profile / "orcad-artifacts") + "/"

    def owned():
        rows = subprocess.check_output(["/bin/ps", "-axo", "pid=,comm="], text=True)
        for row in rows.splitlines():
            fields = row.split(None, 1)
            if len(fields) == 2 and fields[1].startswith(prefix) and fields[1].endswith("/bin/node"):
                yield int(fields[0])

    for pid in owned():
        try:
            os.kill(pid, signal.SIGTERM)
        except ProcessLookupError:
            pass
    deadline = time.monotonic() + 6
    while any(owned()):
        if time.monotonic() >= deadline:
            raise SystemExit("Private PTY daemon did not stop")
        time.sleep(0.1)


def main():
    cli = os.environ.get("ORCA_CLI_COMMAND") or shutil.which("orca")
    if not cli:
        raise SystemExit("Orca CLI unavailable")
    repo = Path(__file__).resolve().parent.parent
    with tempfile.TemporaryDirectory(prefix="forcas-pty-", dir="/tmp") as temporary:
        root = Path(temporary).resolve()
        profile, home, scratch = (root / name for name in ("profile", "home", "tmp"))
        for folder in (profile, home, scratch):
            folder.mkdir(mode=0o700)
        with socket.socket() as local:
            local.bind(("127.0.0.1", 0))
            port = local.getsockname()[1]
        # Do not inherit caller identity, preferred server, agents, provider credentials
        # or agent startup files. Never capture the server's pairing output.
        host = {
            "HOME": str(home), "TMPDIR": str(scratch), "ZDOTDIR": str(home),
            "SHELL": "/bin/zsh", "LANG": "en_US.UTF-8",
            "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null",
            "PATH": "/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
            "ORCA_USER_DATA_PATH": str(profile), "ORCA_SERVE_RUNTIME": "orcad",
            "USER": os.environ.get("USER", ""), "LOGNAME": os.environ.get("LOGNAME", ""),
        }
        make_workspace(home, host)
        child = subprocess.Popen(
            [cli, "serve", "--port", str(port), "--bind", "127.0.0.1",
             "--pairing-address", "127.0.0.1", "--refuse-public", "--no-pairing"],
            env=host, cwd=home, start_new_session=True, stdin=subprocess.DEVNULL,
            stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
        )
        try:
            pid = read_runtime(profile, child, port)
            test = dict(os.environ, ORCA_USER_DATA_PATH=str(profile),
                        FORCAS_TEST_SERVER_PID=str(pid), FORCAS_TEST_SERVER_PORT=str(port))
            subprocess.run(
                ["swift", "test", "-Xswiftc", "-warnings-as-errors", "--filter", "IsolatedRuntimeProbe"],
                env=test, cwd=repo, check=True, timeout=150,
            )
        finally:
            try:
                if child.poll() is None:
                    child.send_signal(signal.SIGINT)
                    try:
                        child.wait(timeout=12)
                    except subprocess.TimeoutExpired:
                        child.terminate()
                        child.wait(timeout=8)
            finally:
                stop_private_daemons(profile)


if __name__ == "__main__":
    main()
