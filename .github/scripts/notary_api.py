"""Submit an already signed Leaf ZIP to Apple's Notary API from Linux."""
import base64
import hashlib
import os
import plistlib
import re
import sys
import time
import uuid
import zipfile
from pathlib import Path

import boto3
import jwt
import requests
from botocore.config import Config

API = "https://appstoreconnect.apple.com/notary/v2/submissions"
ZIP = Path("signed.zip")


def report(message):
    print(message, flush=True)
    if "GITHUB_STEP_SUMMARY" in os.environ:
        with open(os.environ["GITHUB_STEP_SUMMARY"], "a") as summary:
            print(message, file=summary)
            print(file=summary)


def check_zip(path, version, digest):
    if hashlib.sha256(path.read_bytes()).hexdigest() != digest:
        raise SystemExit("Signed archive SHA-256 mismatch")
    with zipfile.ZipFile(path) as archive:
        info = plistlib.loads(archive.read("Leaf.app/Contents/Info.plist"))
        archive.getinfo("Leaf.app/Contents/_CodeSignature/CodeResources")
        archive.getinfo("Leaf.app/Contents/MacOS/Leaf")
    if (info.get("CFBundleIdentifier") != "leaf.frad.me"
            or info.get("CFBundleShortVersionString") != version):
        raise SystemExit("Unexpected app identifier or version")
    report(f"Verified Leaf {version} · leaf.frad.me · SHA-256 `{digest}`")


def authorization():
    key_id = os.environ.get("APP_STORE_CONNECT_KEY_ID", "").strip()
    issuer = os.environ.get("APP_STORE_CONNECT_ISSUER_ID", "").strip()
    key = os.environ.get("APP_STORE_CONNECT_KEY_P8", "").strip()
    if not key:
        key = base64.b64decode(os.environ.get("APP_STORE_CONNECT_KEY_P8_BASE64", ""))
    if not re.fullmatch(r"[A-Z0-9]{10,}", key_id) or not issuer or not key:
        raise SystemExit("Set the App Store Connect team Key ID, Issuer ID and private key in release.")
    now = int(time.time())
    token = jwt.encode({"iss": str(uuid.UUID(issuer)), "aud": "appstoreconnect-v1",
                        "iat": now, "exp": now + 600}, key,
                       algorithm="ES256", headers={"kid": key_id, "typ": "JWT"})
    return {"Authorization": "Bearer " + token}


def apple(path="", body=None):
    # Never repeat a POST on a transient error. A fresh JWT covers long submissions.
    method = "POST" if body else "GET"
    for delay in (2, 5, 10, None):
        try:
            response = requests.request(method, API + path, json=body, headers=authorization(),
                                        timeout=40, allow_redirects=False)
        except (requests.Timeout, requests.ConnectionError):
            if method == "POST" or not delay:
                raise
        else:
            if 200 <= response.status_code < 300:
                return response.json()["data"]
            if method == "POST" or not delay or response.status_code not in (429, 500, 502, 503, 504):
                raise SystemExit(f"Apple Notary API returned HTTP {response.status_code}")
        time.sleep(delay)


def submit(version, digest):
    data = apple(body={"submissionName": f"Leaf-{version}-arm64-signed.zip", "sha256": digest})
    job = str(uuid.UUID(data["id"]))
    report(f"Apple submission ID `{job}`")
    target = data["attributes"]
    client = boto3.client("s3", region_name="us-west-2",
                          aws_access_key_id=target["awsAccessKeyId"],
                          aws_secret_access_key=target["awsSecretAccessKey"],
                          aws_session_token=target["awsSessionToken"],
                          config=Config(s3={"use_accelerate_endpoint": True}))
    client.upload_file(str(ZIP), target["bucket"], target["object"])
    return job


def wait_for_result(job, digest):
    deadline = time.monotonic() + 40 * 60
    while time.monotonic() < deadline:
        data = apple("/" + job)
        if str(uuid.UUID(data["id"])) != job:
            raise SystemExit("Unexpected submission ID")
        status = data["attributes"]["status"]
        if status != "In Progress":
            break
        time.sleep(20)
    else:
        raise SystemExit("Still processing. Resume with this submission ID to avoid a duplicate upload.")
    if status not in ("Accepted", "Invalid", "Rejected"):
        raise SystemExit("Unrecognized notarization status")
    report(f"Apple returned **{status}** for `{job}`.")
    # The temporary URL is private. Never send it the App Store Connect token.
    url = apple(f"/{job}/logs")["attributes"]["developerLogUrl"]
    if not url.startswith("https://"):
        raise SystemExit("Unexpected log URL")
    response = requests.get(url, timeout=40, allow_redirects=False)
    if response.status_code != 200:
        raise SystemExit("Apple log unavailable. Resume with the submission ID.")
    log = response.json()
    report(f"Apple log issues: {len(log.get('issues') or [])}.")
    if (status != "Accepted" or log["status"] != "Accepted"
            or str(uuid.UUID(log["jobId"])) != job or log["sha256"].lower() != digest):
        raise SystemExit("Apple did not confirm acceptance of this exact ZIP.")


def main():
    version, digest = os.environ["LEAF_VERSION"], os.environ["LEAF_SIGNED_SHA256"]
    check_zip(ZIP, version, digest)
    if sys.argv[1:] == ["--check"]:
        return
    if sys.argv[1:] != ["--submit"]:
        raise SystemExit("Expected --check or --submit")
    resume = os.environ.get("SUBMISSION_ID", "").strip()
    job = str(uuid.UUID(resume)) if resume else submit(version, digest)
    wait_for_result(job, digest)


if __name__ == "__main__":
    try:
        main()
    except Exception as error:
        # Signed URLs, S3 credentials and key material must stay out of workflow logs.
        raise SystemExit(f"Notary operation failed ({type(error).__name__}).") from None
