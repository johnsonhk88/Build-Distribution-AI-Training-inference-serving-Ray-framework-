"""Remote API bearer authentication tests."""

from __future__ import annotations

import unittest

from ray_ai_platform.auth import AuthError, require_remote_api_key


class AuthTests(unittest.TestCase):
    def test_accepts_valid_bearer_token(self) -> None:
        require_remote_api_key("Bearer secret-token", "secret-token")

    def test_rejects_missing_header(self) -> None:
        with self.assertRaises(AuthError) as ctx:
            require_remote_api_key(None, "secret-token")
        self.assertEqual(ctx.exception.status_code, 401)

    def test_rejects_wrong_scheme(self) -> None:
        with self.assertRaises(AuthError) as ctx:
            require_remote_api_key("Basic secret-token", "secret-token")
        self.assertEqual(ctx.exception.status_code, 401)

    def test_rejects_invalid_token(self) -> None:
        with self.assertRaises(AuthError) as ctx:
            require_remote_api_key("Bearer wrong-token", "secret-token")
        self.assertEqual(ctx.exception.status_code, 401)

    def test_rejects_empty_expected_key(self) -> None:
        with self.assertRaises(AuthError):
            require_remote_api_key("Bearer secret-token", "")


if __name__ == "__main__":
    unittest.main()
