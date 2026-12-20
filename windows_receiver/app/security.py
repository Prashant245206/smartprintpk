"""Authentication and PIN brute-force rate limiting."""

from __future__ import annotations

import secrets
import threading
import time
from collections import defaultdict, deque
from typing import Deque, Dict, Optional

from fastapi import Depends, HTTPException, Request, Security, status
from fastapi.security import HTTPAuthorizationCredentials, HTTPBearer

from .config import ConfigStore, PairedDevice

_bearer_scheme = HTTPBearer(auto_error=False)


class PinRateLimiter:
    """Sliding-window rate limiter per client IP to block PIN brute forcing."""

    def __init__(self, max_attempts: int = 5, window_seconds: int = 60, lockout_seconds: int = 120) -> None:
        self.max_attempts = max_attempts
        self.window_seconds = window_seconds
        self.lockout_seconds = lockout_seconds
        self._failures: Dict[str, Deque[float]] = defaultdict(deque)
        self._locked_until: Dict[str, float] = {}
        self._lock = threading.Lock()

    def check_allowed(self, client_ip: str) -> tuple[bool, int]:
        now = time.monotonic()
        with self._lock:
            unlock_at = self._locked_until.get(client_ip, 0.0)
            if now < unlock_at:
                return False, int(unlock_at - now) + 1
            return True, 0

    def record_failure(self, client_ip: str) -> None:
        now = time.monotonic()
        with self._lock:
            q = self._failures[client_ip]
            q.append(now)
            cutoff = now - self.window_seconds
            while q and q[0] < cutoff:
                q.popleft()
            if len(q) >= self.max_attempts:
                self._locked_until[client_ip] = now + self.lockout_seconds
                q.clear()

    def record_success(self, client_ip: str) -> None:
        with self._lock:
            self._failures.pop(client_ip, None)
            self._locked_until.pop(client_ip, None)


def verify_pin(provided: str, expected: str) -> bool:
    return secrets.compare_digest(provided.strip(), expected.strip())


def extract_token(request: Request) -> Optional[str]:
    auth = request.headers.get("Authorization", "")
    if auth.lower().startswith("bearer "):
        return auth[7:].strip()
    alt = request.headers.get("X-SmartPrint-Token", "").strip()
    return alt or None


def make_auth_dependency(config_store: ConfigStore):
    async def require_paired_device(
        request: Request,
        credentials: Optional[HTTPAuthorizationCredentials] = Security(_bearer_scheme),
    ) -> PairedDevice:
        token = credentials.credentials.strip() if credentials and credentials.credentials else extract_token(request)
        if not token:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Missing pairing token. Pair first via POST /api/pair.",
            )
        device = config_store.verify_token(token)
        if device is None:
            raise HTTPException(
                status_code=status.HTTP_401_UNAUTHORIZED,
                detail="Invalid or revoked pairing token.",
            )
        return device

    return require_paired_device
