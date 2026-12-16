"""Lightweight async HTTP endpoint health monitor (60s checks from Oracle)."""

from __future__ import annotations

import time
from typing import Any

import httpx


async def probe_http_endpoint(
    *,
    url: str,
    method: str = "GET",
    expected_status: int = 200,
    timeout_seconds: float = 8.0,
) -> dict[str, Any]:
    """Perform a single non-intrusive HTTP health check and return status + latency."""
    start = time.monotonic()
    clean_method = method.strip().upper()
    if clean_method not in {"GET", "HEAD"}:
        clean_method = "GET"
    try:
        async with httpx.AsyncClient(
            timeout=timeout_seconds,
            follow_redirects=True,
        ) as client:
            resp = await client.request(clean_method, url.strip())
        latency_ms = int(round((time.monotonic() - start) * 1000))
        ok = resp.status_code == expected_status or (
            expected_status == 200 and 200 <= resp.status_code < 400
        )
        return {
            "ok": ok,
            "status_code": resp.status_code,
            "latency_ms": latency_ms,
            "error": "" if ok else f"Unexpected HTTP {resp.status_code}",
        }
    except Exception as exc:
        latency_ms = int(round((time.monotonic() - start) * 1000))
        return {
            "ok": False,
            "status_code": 0,
            "latency_ms": latency_ms,
            "error": str(exc)[:200],
        }
