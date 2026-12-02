#!/usr/bin/env python3
# Copyright 2026, GenieTerm. Apache-2.0.
"""Run the native integration binary against a private loopback OpenSSH instance."""

import contextlib
import http.server
import json
import os
from pathlib import Path
import pwd
import re
import shutil
import signal
import socket
import subprocess
import sys
import tempfile
import threading
import time
import uuid


class Probe(http.server.BaseHTTPRequestHandler):
    def do_POST(self):
        request = self.rfile.read(int(self.headers["Content-Length"]))
        if self.path != "/v1/chat/completions" or b"private-marker" in request:
            self.send_error(400)
            return
        self.send_response(200)
        self.end_headers()
        content = json.dumps({"summary": "Current directory", "proposals": [
            {"command": "pwd", "explanation": "Show the working directory."}
        ]})
        held = False
        if b"command not found: hi" in request and b"127" in request:
            hold = self.server.fix_received.with_suffix(".hold")
            held = hold.exists()
            self.server.fix_received.touch()
            until = time.monotonic() + 10
            while held and hold.exists() and time.monotonic() < until:
                time.sleep(0.01)
            content = json.dumps({"summary": "zsh could not find a command named hi.", "proposals": [
                {"command": "printf 'hello\\n'", "explanation": "Print a greeting."}
            ]})
        with contextlib.suppress(BrokenPipeError, ConnectionResetError):
            self.wfile.write(json.dumps({"choices": [{"message": {"content": content}}]}).encode())
        if held:
            self.server.fix_received.with_suffix(".done").touch()

    def do_GET(self):
        self.send_response(200)
        self.end_headers()
        self.wfile.write(b"GenieTerm loopback")

    def log_message(self, *_args):
        pass


def clean_helpers(remote):
    # Durable jobs survive client shutdown, even when a test assertion fails.
    helper = str(remote / ".genieterm/bin/genie")
    for sig in (signal.SIGTERM, signal.SIGKILL):
        rows = subprocess.check_output(["/bin/ps", "-axo", "pid=,comm="], text=True)
        for row in rows.splitlines():
            pid, _, name = row.strip().partition(" ")
            if name.strip() == helper:
                with contextlib.suppress(ProcessLookupError):
                    os.kill(int(pid), sig)
        time.sleep(0.15)
    for path in (remote / ".genieterm/jobs").glob("*.log"):
        try:
            job = uuid.UUID(path.stem)
        except ValueError:
            continue
        Path(f"/tmp/genieterm-{os.getuid()}/{job}.sock").unlink(missing_ok=True)


def run(root, service, public_key):
    home, remote, config = root / "home", root / "r", root / "native/config"
    for location in (home, config, remote / ".genieterm/bin"):
        location.mkdir(parents=True)
    (home / ".zshrc").write_text("PROMPT='%F{cyan}%~%f  %F{magenta}❯%f '")
    helper = Path(os.environ["GENIETERM_TEST_HELPER"])
    shutil.copy2(helper, remote / ".genieterm/bin/genie")
    identity, host = root / "client", root / "host"
    for key in (identity, host):
        subprocess.run(["/usr/bin/ssh-keygen", "-q", "-t", "ed25519", "-N", "", "-f", key], check=True)
    public_key.write_bytes(identity.with_suffix(".pub").read_bytes())
    with socket.socket() as reserve:
        reserve.bind(("127.0.0.1", 0))
        port = reserve.getsockname()[1]
    known = root / "known_hosts"
    known.write_text(f"[127.0.0.1]:{port} " + host.with_suffix(".pub").read_text())
    name = "gt-native-loopback"
    username = pwd.getpwuid(os.getuid()).pw_name
    # wavesrv prefers the account's login shell over SHELL on macOS.
    (config / "settings.json").write_text(json.dumps({"term:localshellpath": "/bin/zsh"}))
    (config / "connections.json").write_text(json.dumps({name: {
        "conn:ignoresshconfig": True,
        "ssh:hostname": "127.0.0.1", "ssh:port": str(port), "ssh:user": username,
        "ssh:userknownhostsfile": [str(known)], "ssh:globalknownhostsfile": [str(known)],
        "ssh:batchmode": True, "ssh:preferredauthentications": ["publickey"],
        "ssh:identityfile": [str(identity)], "ssh:identitiesonly": True, "ssh:identityagent": "none",
        "ssh:addkeystoagent": False, "conn:wshenabled": True, "conn:shellpath": "/bin/zsh",
    }}))
    runner = root / "command"
    runner.write_text(f"""#!/bin/sh
export HOME={remote} ZDOTDIR={remote} SHELL=/bin/zsh
cd "$HOME" || exit 1
exec /bin/sh -c "$SSH_ORIGINAL_COMMAND"
""")
    runner.chmod(0o700)
    sshd = root / "sshd_config"
    sshd.write_text(f"""ListenAddress 127.0.0.1:{port}
PidFile {root}/sshd.pid
HostKey {host}
AuthorizedKeysFile {public_key}
AuthenticationMethods publickey
PasswordAuthentication no
KbdInteractiveAuthentication no
AllowAgentForwarding no
AllowUsers {username}
LogLevel ERROR
PermitUserRC no
SetEnv HOME={remote} ZDOTDIR={remote}
ForceCommand {runner}
PermitOpen 127.0.0.1:{service}
AllowTcpForwarding yes
AllowStreamLocalForwarding yes
""")
    env = dict(os.environ, HOME=str(home), ZDOTDIR=str(home), SHELL="/bin/zsh",
               CFFIXED_USER_HOME=str(home), GENIETERM_NATIVE_HOME=str(root / "native"),
               GENIETERM_TEST_SECRETS="1", GENIETERM_TEST_SSH="1",
               GENIETERM_TEST_FILE_CONNECTION=name, GENIETERM_TEST_FILE_DIRECTORY=str(remote),
               GENIETERM_TEST_FIX_ACK=str(root / "fix-received"), GENIETERM_TEST_PORT=str(service))
    env.pop("SSH_AUTH_SOCK", None)
    sockets = set()
    def remember_sockets():
        for link in (remote / ".genieterm/client").glob("*/*"):
            with contextlib.suppress(OSError):
                path = os.readlink(link)
                if re.fullmatch(r"/tmp/genieterm-[0-9a-f]{16}\.sock", path):
                    sockets.add(Path(path))

    with subprocess.Popen(["/usr/sbin/sshd", "-D", "-e", "-f", sshd], env=env) as daemon:
        try:
            for _ in range(50):
                if daemon.poll() is not None:
                    raise RuntimeError("The loopback sshd failed to start.")
                if (root / "sshd.pid").exists():
                    break
                time.sleep(0.1)
            with subprocess.Popen(sys.argv[1:], env=env) as test:
                until = time.monotonic() + 300
                try:
                    while test.poll() is None:
                        remember_sockets()
                        if time.monotonic() >= until:
                            raise TimeoutError("Native SSH test timed out.")
                        time.sleep(0.1)
                    return test.returncode
                finally:
                    if test.poll() is None:
                        test.kill()
                    remember_sockets()
        finally:
            daemon.terminate()
            clean_helpers(remote)
            for path in sockets:
                path.unlink(missing_ok=True)


if __name__ == "__main__":
    if not sys.argv[1:] or not os.getenv("GENIETERM_TEST_HELPER"):
        sys.exit("Set GENIETERM_TEST_HELPER and supply the integration executable.")
    with tempfile.TemporaryDirectory(prefix="gt-", dir="/private/tmp") as root:
        with http.server.ThreadingHTTPServer(("127.0.0.1", 0), Probe) as httpd:
            httpd.fix_received = Path(root) / "fix-received"
            threading.Thread(target=httpd.serve_forever, daemon=True).start()
            try:
                # sshd requires every parent of this public file to have owner-only write access.
                cache = Path(pwd.getpwuid(os.getuid()).pw_dir) / "Library/Caches"
                with tempfile.NamedTemporaryFile(prefix="gt-ssh-", dir=cache) as public:
                    sys.exit(run(Path(root), httpd.server_port, Path(public.name)))
            finally:
                httpd.shutdown()
