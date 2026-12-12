"""Build Xcode export options from decoded App Store provisioning profiles."""
import datetime
import os
from pathlib import Path
import plistlib
import sys

team = os.environ["APPLE_TEAM_ID"]
required = {"org.yapperly.Yapperly" + suffix for suffix in ("", ".Keyboard", ".Activity")}
profiles = {}
for path in sys.argv[1:]:
    profile = plistlib.loads(Path(path).read_bytes())
    entitlements = profile["Entitlements"]
    bundle = entitlements["application-identifier"].split(".", 1)[1]
    expiry = profile["ExpirationDate"].replace(tzinfo=datetime.timezone.utc)
    if (team not in profile["TeamIdentifier"]
            or expiry <= datetime.datetime.now(datetime.timezone.utc)
            or "ProvisionedDevices" in profile or profile.get("ProvisionsAllDevices")
            or entitlements.get("get-task-allow") or not entitlements.get("beta-reports-active")
            or bundle not in required or bundle in profiles):
        sys.exit("Invalid, expired or mismatched App Store provisioning profile")
    profiles[bundle] = profile["UUID"]

if profiles.keys() != required:
    sys.exit("Missing provisioning profile for the app or an extension")

plistlib.dump(dict(method="app-store-connect", destination="upload", teamID=team,
                   signingStyle="manual", signingCertificate="Apple Distribution",
                   provisioningProfiles=profiles, manageAppVersionAndBuildNumber=False),
              sys.stdout.buffer)
