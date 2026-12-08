#!/usr/bin/env python3
"""Start, stop, or inspect the MW4 Fenrir app with the paired Moonlight identity."""

from __future__ import annotations

import base64
import hashlib
import http.client
import json
import os
from pathlib import Path
import secrets
import ssl
import subprocess
import sys
import urllib.parse
import uuid
import xml.etree.ElementTree as ET


DEFAULT_HOST = "192.168.1.221"
DEFAULT_PORT = 47984
DEFAULT_APP_ID = 14


class FenrirResponseError(RuntimeError):
    def __init__(self, status: str):
        super().__init__(status)
        self.status = status


def session_busy() -> None:
    print("a Fenrir session is already active", file=sys.stderr)
    raise SystemExit(75)


def endpoint() -> tuple[str, int]:
    host = os.environ.get("MW4_FENRIR_HOST", DEFAULT_HOST).strip()
    port_text = os.environ.get("MW4_FENRIR_PORT", str(DEFAULT_PORT)).strip()
    try:
        port = int(port_text)
    except ValueError:
        raise SystemExit("MW4_FENRIR_PORT must be an integer") from None
    if not host or not 1 <= port <= 65535:
        raise SystemExit("Fenrir host and port must identify a valid endpoint")
    return host, port


def app_id() -> int:
    text = os.environ.get("MW4_APP_ID", str(DEFAULT_APP_ID)).strip()
    try:
        value = int(text)
    except ValueError:
        raise SystemExit("MW4_APP_ID must be an integer") from None
    if value <= 0:
        raise SystemExit("MW4_APP_ID must be positive")
    return value


def server_pin_path(host: str, port: int) -> Path:
    endpoint_id = hashlib.sha256(f"{host}:{port}".encode()).hexdigest()[:16]
    return (
        Path.home()
        / "Library/Application Support/mw4/playtest/fenrir-certificates"
        / f"{endpoint_id}.sha256"
    )


def verify_or_store_pin(path: Path, observed: str) -> None:
    if len(observed) != 64 or any(character not in "0123456789abcdef" for character in observed):
        raise SystemExit("Fenrir returned an invalid certificate fingerprint")
    try:
        if path.is_symlink():
            raise SystemExit(f"Fenrir certificate pin must not be a symbolic link: {path}")
        expected = path.read_text().strip()
    except FileNotFoundError:
        path.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
        try:
            descriptor = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600)
        except FileExistsError:
            return verify_or_store_pin(path, observed)
        with os.fdopen(descriptor, "w") as output:
            output.write(observed + "\n")
        return
    except OSError as error:
        raise SystemExit(
            f"could not read the Fenrir certificate pin ({type(error).__name__})"
        ) from None
    if expected != observed:
        raise SystemExit(
            "Fenrir server certificate does not match its saved SHA-256 pin. "
            f"After verifying a deliberate server certificate change, remove {path} and retry."
        )


def identity() -> tuple[Path, Path, str]:
    base = Path.home() / "Library/Application Support/moonlight-mcp"
    cert, key = base / "client.crt", base / "client.key"
    if not cert.is_file() or not key.is_file():
        raise SystemExit("the existing paired Moonlight identity is unavailable")
    pem = cert.read_text()
    fingerprint = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest()
    return cert, key, fingerprint


def request_with_curl(path: str, cert: Path, key: Path, host: str, port: int) -> bytes:
    """Make the request when macOS denies Python's process local-network access."""
    try:
        peer = subprocess.run(
            [
                "/usr/bin/openssl",
                "s_client",
                "-connect",
                f"{host}:{port}",
                "-servername",
                host,
                "-showcerts",
            ],
            input="",
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        raise SystemExit("Fenrir certificate check failed") from None
    begin = peer.stdout.find("-----BEGIN CERTIFICATE-----")
    marker = "-----END CERTIFICATE-----"
    end = peer.stdout.find(marker, begin)
    if peer.returncode or begin < 0 or end < 0:
        raise SystemExit("Fenrir certificate check failed")
    pem = peer.stdout[begin : end + len(marker)]
    observed = hashlib.sha256(ssl.PEM_cert_to_DER_cert(pem)).hexdigest()
    verify_or_store_pin(server_pin_path(host, port), observed)
    try:
        public_key = subprocess.run(
            ["/usr/bin/openssl", "x509", "-pubkey", "-noout"],
            input=pem,
            capture_output=True,
            text=True,
            timeout=15,
            check=False,
        )
        public_key_der = subprocess.run(
            ["/usr/bin/openssl", "pkey", "-pubin", "-outform", "DER"],
            input=public_key.stdout.encode(),
            capture_output=True,
            timeout=15,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        raise SystemExit("Fenrir certificate check failed") from None
    if public_key.returncode:
        raise SystemExit("Fenrir certificate check failed")
    if public_key_der.returncode:
        raise SystemExit("Fenrir certificate check failed")
    public_key_pin = base64.b64encode(
        hashlib.sha256(public_key_der.stdout).digest()
    ).decode()
    try:
        response = subprocess.run(
            [
                "/usr/bin/curl",
                "--silent",
                "--show-error",
                "--fail-with-body",
                "--http1.1",
                "--insecure",
                "--pinnedpubkey",
                f"sha256//{public_key_pin}",
                "--cert",
                str(cert),
                "--key",
                str(key),
                "--max-time",
                "100",
                f"https://{host}:{port}{path}",
            ],
            capture_output=True,
            timeout=110,
            check=False,
        )
    except (OSError, subprocess.TimeoutExpired):
        raise SystemExit("Fenrir curl fallback failed") from None
    if response.returncode:
        raise SystemExit("Fenrir curl fallback failed")
    return response.stdout


def request(path: str) -> ET.Element:
    cert, key, _ = identity()
    host, port = endpoint()
    context = ssl.SSLContext(ssl.PROTOCOL_TLS_CLIENT)
    context.check_hostname = False
    context.verify_mode = ssl.CERT_NONE
    context.load_cert_chain(cert, key)
    connection = http.client.HTTPSConnection(host, port, context=context, timeout=100)
    try:
        connection.connect()
        if connection.sock is None:
            raise OSError("TLS connection has no socket")
        peer = connection.sock.getpeercert(binary_form=True)
        if not peer:
            raise OSError("TLS peer did not provide a certificate")
        verify_or_store_pin(server_pin_path(host, port), hashlib.sha256(peer).hexdigest())
        connection.request("GET", path)
        response = connection.getresponse()
        body = response.read(128 * 1024)
    except OSError as error:
        if sys.platform == "darwin":
            body = request_with_curl(path, cert, key, host, port)
        else:
            raise SystemExit(f"Fenrir request failed ({type(error).__name__})") from None
    finally:
        connection.close()
    try:
        root = ET.fromstring(body)
    except ET.ParseError:
        raise SystemExit("Fenrir returned a malformed response") from None
    if root.attrib.get("status_code") != "200":
        raise FenrirResponseError(root.attrib.get("status_code", "unknown"))
    return root


def stream_dimensions(mode: str) -> tuple[int, int, int]:
    if mode != "1920x1080x60":
        raise SystemExit("unsupported playtest stream mode")
    width, height, fps = map(int, mode.split("x"))
    return width, height, fps


def launch(mode: str = "1920x1080x60") -> None:
    _, _, fingerprint = identity()
    host, _ = endpoint()
    width, height, fps = stream_dimensions(mode)
    server = request(f"/serverinfo?{urllib.parse.urlencode({'uniqueid': fingerprint})}")
    if (server.findtext("currentgame") or "").strip():
        session_busy()
    rikey = secrets.token_hex(16).upper()
    rikeyid = secrets.randbits(32)
    fields = {
        "uniqueid": fingerprint,
        "uuid": str(uuid.uuid4()),
        "appid": str(app_id()),
        "mode": mode,
        "additionalStates": "1",
        "sops": "0",
        "rikey": rikey,
        "rikeyid": str(rikeyid),
        "localAudioPlayMode": "0",
        "surroundAudioInfo": "196610",
    }
    try:
        root = request(f"/launch?{urllib.parse.urlencode(fields)}")
    except FenrirResponseError:
        server = request(f"/serverinfo?{urllib.parse.urlencode({'uniqueid': fingerprint})}")
        if (server.findtext("currentgame") or "").strip():
            session_busy()
        raise
    session_url = (root.findtext("sessionUrl0") or "").strip()
    if root.findtext("gamesession") != "1" or not session_url.startswith("rtsp://"):
        raise SystemExit("Fenrir did not return a streaming session")
    print(
        json.dumps(
            {
                "host": host,
                "width": width,
                "height": height,
                "fps": fps,
                "session_url": session_url,
                "rikey": rikey,
                "rikeyid": rikeyid,
                "pairing": fingerprint,
            },
            separators=(",", ":"),
        )
    )


def status() -> None:
    _, _, fingerprint = identity()
    server = request(f"/serverinfo?{urllib.parse.urlencode({'uniqueid': fingerprint})}")
    print("active" if (server.findtext("currentgame") or "").strip() else "idle")


def main() -> None:
    if len(sys.argv) < 2 or sys.argv[1] not in {"launch", "status"}:
        raise SystemExit(f"usage: {Path(sys.argv[0]).name} launch [MODE]|status")
    try:
        if sys.argv[1] == "launch":
            if len(sys.argv) > 3:
                raise SystemExit(f"usage: {Path(sys.argv[0]).name} launch [MODE]")
            launch(sys.argv[2] if len(sys.argv) == 3 else "1920x1080x60")
        else:
            if len(sys.argv) != 2:
                raise SystemExit(f"usage: {Path(sys.argv[0]).name} status")
            status()
    except FenrirResponseError as error:
        raise SystemExit(f"Fenrir returned status {error.status}") from None


if __name__ == "__main__":
    main()
