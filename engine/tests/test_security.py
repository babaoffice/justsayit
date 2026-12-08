"""Access-control behaviour of the engine (token, Host, Origin, body limits). Smoke level: the point is that the
normal app path keeps working and the obvious abuse is refused."""

from __future__ import annotations

import socket

import pytest

from helpers import wav_bytes

pytestmark = pytest.mark.usefixtures("engine")

SILENT = wav_bytes(bytes(3200))


def _raw_http(port: int, request: bytes, timeout: float = 10) -> bytes:
    with socket.create_connection(("127.0.0.1", port), timeout=timeout) as s:
        s.sendall(request)
        out = b""
        try:
            while chunk := s.recv(65536):
                out += chunk
        except OSError:
            pass
    return out


def test_health_needs_no_token(engine):
    status, data, _ = engine.request("GET", "/health", headers={})
    assert status == 200 and "llm" in data


def test_transcribe_without_token_is_401(engine):
    status, r, _ = engine.request("POST", "/transcribe", SILENT, headers={})
    assert status == 401 and "error" in r


def test_transcribe_with_wrong_token_is_401(engine):
    status, _, _ = engine.request("POST", "/transcribe", SILENT, headers={"X-JustSayIt-Token": "x" * 64})
    assert status == 401
    status, _, _ = engine.request("POST", "/transcribe", SILENT, headers={"X-JustSayIt-Token": ""})
    assert status == 401


def test_transcribe_with_token_works(engine):
    status, r, _ = engine.request("POST", "/transcribe?mode=raw", SILENT)
    assert status == 200


def test_health_proof_matches_token(engine):
    import hashlib
    import hmac
    status, data, _ = engine.request("GET", "/health?nonce=abc123")
    assert status == 200
    assert data.get("proof") == hmac.new(engine.token.encode(), b"abc123", hashlib.sha256).hexdigest()
    assert "proof" not in engine.request("GET", "/health")[1]


def test_foreign_host_header_is_403(engine):
    h = dict(engine.headers(), Host="evil.example.com")
    assert engine.request("GET", "/health", headers=h)[0] == 403
    h = dict(engine.headers(), Host=f"evil.example.com:{engine.port}")
    assert engine.request("POST", "/transcribe", SILENT, headers=h)[0] == 403


def test_localhost_host_header_is_allowed(engine):
    h = dict(engine.headers(), Host=f"localhost:{engine.port}")
    assert engine.request("GET", "/health", headers=h)[0] == 200


def test_origin_header_is_403(engine):
    h = dict(engine.headers(), Origin="https://evil.example.com")
    assert engine.request("GET", "/health", headers=h)[0] == 403
    assert engine.request("POST", "/transcribe", SILENT, headers=h)[0] == 403


def test_sec_fetch_site_cross_site_is_403(engine):
    h = dict(engine.headers(), **{"Sec-Fetch-Site": "cross-site"})
    assert engine.request("GET", "/health", headers=h)[0] == 403


def test_oversize_body_is_413(engine):
    req = (f"POST /transcribe HTTP/1.1\r\nHost: 127.0.0.1:{engine.port}\r\nX-JustSayIt-Token: {engine.token}\r\n"
           f"Content-Length: {50 * 1024 * 1024}\r\n\r\n").encode()
    assert b" 413 " in _raw_http(engine.port, req).split(b"\r\n")[0] + b" "


def test_missing_content_length_is_411(engine):
    req = (f"POST /transcribe HTTP/1.1\r\nHost: 127.0.0.1:{engine.port}\r\nX-JustSayIt-Token: {engine.token}\r\n"
           f"\r\n").encode()
    assert b" 411 " in _raw_http(engine.port, req).split(b"\r\n")[0] + b" "


def test_chunked_upload_is_refused(engine):
    req = (f"POST /transcribe HTTP/1.1\r\nHost: 127.0.0.1:{engine.port}\r\nX-JustSayIt-Token: {engine.token}\r\n"
           f"Transfer-Encoding: chunked\r\n\r\n0\r\n\r\n").encode()
    assert b" 411 " in _raw_http(engine.port, req).split(b"\r\n")[0] + b" "


def test_body_shorter_than_content_length_is_400(engine):
    req = (f"POST /transcribe HTTP/1.1\r\nHost: 127.0.0.1:{engine.port}\r\nX-JustSayIt-Token: {engine.token}\r\n"
           f"Content-Length: 5000\r\n\r\nabc").encode()
    with socket.create_connection(("127.0.0.1", engine.port), timeout=15) as s:
        s.sendall(req)
        s.shutdown(socket.SHUT_WR)  # EOF before the promised body
        out = s.recv(65536)
    assert b" 400 " in out.split(b"\r\n")[0] + b" "


def test_response_headers_hardened(engine):
    import urllib.request
    r = urllib.request.urlopen(urllib.request.Request(engine.base + "/health", headers=engine.headers()))
    assert r.headers["Cache-Control"] == "no-store"
    assert r.headers["X-Content-Type-Options"] == "nosniff"
    assert "Python" not in (r.headers.get("Server") or "")
