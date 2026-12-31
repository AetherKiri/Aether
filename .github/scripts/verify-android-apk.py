"""Check the final APK, independent of Gradle's signing configuration."""
import argparse
import hashlib
from pathlib import Path
import re
import ssl
import subprocess
import zipfile

ROOT = Path(__file__).resolve().parents[2]
DATA = ROOT / "apps/godot_app/data"


def check_identity(badging, certificate_info, expected_sha256, version, code, debug_sha256=None):
    debug = version is None
    package = "com.aetherkiri.aether.debug" if debug else "org.github.krkr2.aetherkiri"
    line = next((line for line in badging.splitlines() if line.startswith("package: ")), "")
    attributes = dict(re.findall(r"(\w+)='([^']*)'", line))
    if attributes.get("name") != package:
        raise ValueError(f"Expected {package}, found {attributes.get('name')}")
    if ("application-debuggable" in badging.splitlines()) != debug:
        raise ValueError("Unexpected Android debuggable flag")
    if not debug and (attributes.get("versionName"), attributes.get("versionCode")) != (version, code):
        raise ValueError(f"Expected APK version {version} ({code})")
    # Build Tools 37 changed the human-readable signer labels. Hash the
    # verified certificate bytes so the check is independent of those labels.
    certificates = re.findall(r"-----BEGIN CERTIFICATE-----.*?-----END CERTIFICATE-----", certificate_info, re.S)
    if len(certificates) != 1:
        raise ValueError(f"Expected one APK signing certificate, got {len(certificates)}")
    if not re.fullmatch(r"[0-9a-f]{64}", expected_sha256):
        raise ValueError("Invalid release certificate fingerprint")
    signer = hashlib.sha256(ssl.PEM_cert_to_DER_cert(certificates[0])).hexdigest()
    if debug_sha256 is not None and (not debug or signer != debug_sha256):
        raise ValueError("Expected the persistent CI debug signing certificate")
    if (signer == expected_sha256) == debug:
        raise ValueError("Unexpected signing certificate for this Android build")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("apk", type=Path)
    parser.add_argument("--version", help="Expected release version. Omit for Debug.")
    parser.add_argument("--code", help="Expected release versionCode")
    parser.add_argument("--debug-sha256", help="Required signer for upgradeable CI Debug builds")
    args = parser.parse_args()
    if bool(args.version) != bool(args.code):
        parser.error("Release builds require both --version and --code")
    cert = subprocess.check_output(["apksigner", "verify", "--print-certs-pem", args.apk], text=True)
    badging = subprocess.check_output(["aapt", "dump", "badging", args.apk], text=True)
    fingerprint = (DATA / "android_release_sha256.txt").read_text().strip()
    check_identity(badging, cert, fingerprint, args.version, args.code, args.debug_sha256)
    head = subprocess.check_output(["git", "-C", ROOT, "rev-parse", "HEAD"]).strip()
    with zipfile.ZipFile(args.apk) as apk:
        if apk.read("assets/data/build_commit.txt").strip() != head:
            raise ValueError("Packaged commit differs from the checked-out revision")
        if apk.read("assets/data/android_release_sha256.txt").decode().strip() != fingerprint:
            raise ValueError("Packaged release certificate fingerprint differs from the checkout")
    print(f"Verified Android build identity in {args.apk}")


if __name__ == "__main__":
    main()
