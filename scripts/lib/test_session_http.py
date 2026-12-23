"""Regression checks for the session fixture and native HTTP observer."""
import socket
import ssl
import unittest
from urllib.parse import urlsplit

from session_http import check_key_edges, check_offer, native_http


class OfferTest(unittest.TestCase):
    def test_prediction_leak(self):
        offer = b'{"layers":[{"layer":"C"},{"layer":"B"},{"layer":"A"}]}'
        with self.assertRaisesRegex(ValueError, "HTTP offer includes A"):
            check_offer(offer, secure=False, profile=True)
        check_offer(offer, secure=True, profile=True)

    def test_prediction_missing(self):
        offer = b'{"layers":[{"layer":"C"},{"layer":"B"}]}'
        check_offer(offer, secure=False, profile=True)
        with self.assertRaisesRegex(ValueError, "Unexpected offer layers"):
            check_offer(offer, secure=True, profile=True)


class NativeTest(unittest.TestCase):
    def test_tls_rejected_and_recorded(self):
        with self.assertRaisesRegex(ValueError, "1 TLS attempt"):
            with native_http(0, profile=False) as address:
                target = urlsplit(address)
                with socket.create_connection((target.hostname, target.port), timeout=2) as client:
                    context = ssl.create_default_context()
                    with self.assertRaises((ssl.SSLEOFError, ConnectionResetError)):
                        context.wrap_socket(client, server_hostname="localhost")

    def test_key_release_required(self):
        down = 'session delivered {"kind":"key","key":"KeyC","pressed":true}\n'
        up = 'session delivered {"kind":"key","key":"KeyC","pressed":false}\n'
        check_key_edges(down + up, "KeyC", [True, False])
        for invalid in (down + down, up + down, down):
            with self.assertRaisesRegex(ValueError, "KeyC"):
                check_key_edges(invalid, "KeyC", [True, False])


if __name__ == "__main__":
    unittest.main()
