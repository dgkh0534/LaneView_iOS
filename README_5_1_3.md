# LaneView 5.1.3 — Signing expiry footer

Cumulative UI patch for the 5.1.x source tree. Extract at the repository root. Includes the 5.1.2 ADAS-only UI and simplified labels. No changes to AI, camera pipeline, calibration, Live Activity logic or bundle identifiers.

- Small footer below the camera controls, in both modes.
- Best-effort reads the main app's installed embedded.mobileprovision CMS payload ExpirationDate. Uses iPhone system time, local time zone, Vietnamese date formatting; countdown refreshes every 30 seconds while app is open. Reads the profile at launch and when the app becomes active.
- At 48 hours or less, displays orange "Cắm cáp để gia hạn". If no supported profile is available, displays "Gia hạn: kiểm tra trong Sideloadly" instead of inventing a seven-day expiry.
- Profile inspection is read-only and does not validate the CMS signature, certificate revocation, extension profiles, or actual launch eligibility. Apple may change the profile format; Sideloadly remains the authoritative practical refresh status. No notification outside the app and no automatic signing added.
- On a parked iPhone, install signed IPA, compare expiration with Sideloadly, refresh over USB, reopen app, confirm expiry changes only if the installed profile actually changed. If the countdown is unavailable, check Sideloadly directly. Do not manipulate device time to extend signing.

## Apply (PowerShell)

```powershell
cd "$env:USERPROFILE\Downloads\LaneView_iOS_Fixed"
git status --short
# Back up any local edits first.
Expand-Archive -LiteralPath "$env:USERPROFILE\Downloads\LaneView_5_1_3_Renewal_Patch.zip" -DestinationPath . -Force
git add LaneView/LaneViewApp.swift LaneView/SigningExpiry.swift LaneView/Diagnostics.swift LaneViewWidget/LaneViewWidget.swift project.yml README_5_1_3.md TEST_RESULTS_5_1_3.txt
git commit -m "LaneView 5.1.3 - signing expiry footer"
git push
```

Local Linux Swift tests only. Xcode, Sideloadly signing, and physical iPhone/CarPlay tests still required.
