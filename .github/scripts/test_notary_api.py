"""Offline checks. Use an ephemeral test key and never contact Apple or S3."""
import hashlib
import io
import os
import plistlib
import tempfile
import unittest
import uuid
import zipfile
from contextlib import redirect_stdout
from pathlib import Path
from unittest.mock import Mock, patch

from cryptography.hazmat.primitives import serialization
from cryptography.hazmat.primitives.asymmetric import ec

import notary_api as api

JOB = str(uuid.uuid4())
DIGEST = "a" * 64


class NotaryTests(unittest.TestCase):
    def setUp(self):
        self.enterContext(patch.dict(os.environ, {}, clear=True))
        self.enterContext(redirect_stdout(io.StringIO()))

    def test_signed_bundle_and_hash(self):
        path = Path(self.enterContext(tempfile.TemporaryDirectory())) / "test.zip"
        with zipfile.ZipFile(path, "w") as out:
            out.writestr("Leaf.app/Contents/Info.plist", plistlib.dumps({
                "CFBundleIdentifier": "leaf.frad.me", "CFBundleShortVersionString": "1.2.3"}))
            out.writestr("Leaf.app/Contents/MacOS/Leaf", b"fixture")
            out.writestr("Leaf.app/Contents/_CodeSignature/CodeResources", b"fixture")
        sha = hashlib.sha256(path.read_bytes()).hexdigest()
        api.check_zip(path, "1.2.3", sha)
        with self.assertRaises(SystemExit):
            api.check_zip(path, "1.2.4", sha)
        with self.assertRaises(SystemExit):
            api.check_zip(path, "1.2.3", DIGEST)

    def test_team_token(self):
        with self.assertRaises(SystemExit):
            api.authorization()
        key = ec.generate_private_key(ec.SECP256R1())
        pem = key.private_bytes(serialization.Encoding.PEM, serialization.PrivateFormat.PKCS8,
                                serialization.NoEncryption())
        os.environ.update(APP_STORE_CONNECT_ISSUER_ID=JOB, APP_STORE_CONNECT_KEY_ID="0123456789")
        for field, text in [("APP_STORE_CONNECT_KEY_P8", pem),
                            ("APP_STORE_CONNECT_KEY_P8_BASE64", api.base64.b64encode(pem))]:
            with patch.dict(os.environ, {field: text.decode()}):
                token = api.authorization()["Authorization"].split()[1]
                claims = api.jwt.decode(token, key.public_key(), algorithms=["ES256"],
                                        audience="appstoreconnect-v1", issuer=JOB)
                self.assertEqual(claims["exp"] - claims["iat"], 600)
                self.assertEqual(api.jwt.get_unverified_header(token)["kid"], "0123456789")

    @patch.object(api.boto3, "client")
    @patch.object(api, "apple")
    def test_submission(self, apple, client):
        apple.return_value = {"id": JOB, "attributes": {
            "awsAccessKeyId": "test", "awsSecretAccessKey": "test", "awsSessionToken": "test",
            "bucket": "test-bucket", "object": "upload"}}
        self.assertEqual(api.submit("1.2.3", DIGEST), JOB)
        apple.assert_called_once_with(body={"sha256": DIGEST, "submissionName": "Leaf-1.2.3-arm64-signed.zip"})
        client.return_value.upload_file.assert_called_once_with("signed.zip", "test-bucket", "upload")

    @patch.object(api.time, "sleep")
    @patch.object(api.requests, "get")
    @patch.object(api, "apple")
    def test_accept_only_matching_log(self, apple, download, sleep):
        url = "https://example.invalid/log"
        for status, digest in [("Accepted", DIGEST), ("Invalid", DIGEST), ("Accepted", "b" * 64)]:
            apple.side_effect = [
                {"id": JOB, "attributes": {"status": "In Progress"}},
                {"id": JOB, "attributes": {"status": status}},
                {"attributes": {"developerLogUrl": url}},
            ]
            download.return_value = Mock(status_code=200)
            download.return_value.json.return_value = {"jobId": JOB, "status": status, "sha256": digest}
            if status == "Accepted" and digest == DIGEST:
                api.wait_for_result(JOB, DIGEST)
            else:
                with self.assertRaises(SystemExit):
                    api.wait_for_result(JOB, DIGEST)
            download.assert_called_with(url, timeout=40, allow_redirects=False)

    @patch.object(api, "check_zip")
    @patch.object(api, "wait_for_result")
    @patch.object(api, "submit")
    def test_resume_never_resubmits(self, submit, wait, check):
        os.environ.update(LEAF_VERSION="1.2.3", LEAF_SIGNED_SHA256=DIGEST, SUBMISSION_ID=JOB)
        with patch.object(api.sys, "argv", ["notary_api.py", "--submit"]):
            api.main()
        submit.assert_not_called()
        wait.assert_called_once_with(JOB, DIGEST)


if __name__ == "__main__":
    unittest.main()
