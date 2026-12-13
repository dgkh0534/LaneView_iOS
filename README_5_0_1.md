# LaneView 5.0.1 — Smart Connect / Field Test

Cumulative source patch for `LaneView_iOS_Fixed` **after the successful 4.3 Xcode build** (including NuGet, GZIP, deployment-target fixes). Also applies over 4.4 or 5.0. Do not apply to the original unpatched 4.3 ZIP. Does not change `.git`, existing CI workflow, ONNX download script, model, or Bundle ID (`vn.laneview.ios`). Includes the selected flat logo and all 5.0 source changes. No demo or CarPlay.

## Windows installation
Save the ZIP to Downloads and run:

```powershell
cd "$env:USERPROFILE\Downloads\LaneView_iOS_Fixed"
Expand-Archive -LiteralPath "$env:USERPROFILE\Downloads\LaneView_5_0_1_Field_Test_Patch.zip" -DestinationPath . -Force
git add .
git commit -m "LaneView 5.0.1 Smart Connect field test"
git push
```

Use the new successful GitHub Actions run for that commit, download `LaneView-iOS-unsigned`, extract the IPA. Use the same Apple account and effective Bundle ID in Sideloadly, update over the existing app (keep the old IPA for rollback). Optional `Scripts/Get-LatestIPA.ps1` retrieves the exact commit's successful artifact with GitHub CLI. Build success does not validate device behavior.

## Camera / recovery
- While parked, connect to the actual JASSO Wi-Fi in iOS Settings. In LaneView choose Nguồn camera. Allow Local Network if prompted; Settings > Privacy & Security > Local Network can enable LaneView if denied. This app cannot override the permission or confirm the camera firmware's protocol.
- `Tự động kết nối JASSO` tries an explicit address and port; empty input uses the previous project's unverified default `192.168.1.1:554`. Candidates are the previous confirmed plain URL on that host/port, supplied URL, and `/`, `/live`, `/stream`, deduplicated; at most four URLs × two transports. A custom IP/port can be entered without rebuilding. No subnet scan, no password guessing, no public service required. A manual URL uses exactly one selected transport; URLs containing userinfo, query, fragment are not modified to guess other paths and are not persisted by Smart Connect. Do not place secrets in paths or URLs that should be saved.
- Each candidate gets roughly 15 seconds to produce a decoded snapshot; an in-flight AI job can extend that timeout, and after 20 seconds of pending work the app stops rather than starting more work. Backoff between attempts. On a previously confirmed stream, at most two recovery attempts per user start; retries keep the same URL, alternate transport on the second attempt, increase cache up to 1500 ms. User may stop at any point. No automatic reconnection after stopping/backgrounding. If exposed by VLC, a positive decoded-frame counter that stops advancing for 15 seconds triggers recovery. Missing stats do not prove a freeze. Identical snapshots alone do not prove a freeze and never refresh stale ADAS observations.
- A successful decoded snapshot, not merely `isPlaying`, saves the plain URL in normal mode. View-only mode is a troubleshooting fallback: VLC may report playing even without a visible image, and this mode does not save URL as confirmed or run AI. Check visible video yourself. If video works only in view-only mode, export the log and report the distinction.
- RTSP snapshot sampling is not a continuous decoder callback; actual image latency and compatibility are unverified. Keep Eco enabled, use 350 ms buffer first; if unstable, try 700/1200 ms. Higher buffer increases latency. AI frame freshness remains limited to 1.5 s; unavailable outputs are not fabricated. Critical temperature stops processing. Camera preview and inference have separate scheduling; no fixed FPS guarantee.

## Test / export
Enable `Ghi nhật ký khi mở camera` in Nguồn camera before starting, or start manually in Thông tin > Nhật ký kiểm thử. Logs include connection attempt index, TCP/UDP, buffer, retry reason, decoder-stall event, snapshot/AI status, thermal state, detections and available speed/range. No automatic recording of video/audio/GPS coordinates/URL or credentials; decoded images are temporary for AI, and explicit photo export is optional. When finished choose Thông tin > Nhật ký > Dừng và lưu if recording, then Xuất nhật ký gần nhất. Logs up to 2 MB, five sessions. Firmware/SD-card log is not available. If no RTSP works, obtain actual camera model, Wi-Fi IP/router and documented video protocol; only then can a new adapter be implemented. Do not share passwords.

## Calibration and safety
Park on a flat closed area. Fix mount, measure setback from camera projection to front bumper, place three measured centerline markers (e.g. 5, 10, 20 m) measured from bumper. In Thông tin > Honda City RS > Hiệu chuẩn, use frozen actual image. Verify with independent targets; only interpolate within calibrated range, same camera identity/orientation/aspect, sufficiently straight lane pair and central vehicle. Actual mount, slope, vehicle direction and occlusion cannot be inferred reliably; numbers remain experimental, no safety assurance. Warning defaults off; leave off in field test. No operation while driving; only a passenger may monitor or collect data. Refer to README_5_0.md for model and geometry details; this README supersedes its connection and install steps.

## Validation scope
Linux: 81 deterministic checks (including original 51), Swift frontend parse, Ruby Podfile and bash script syntax, unchanged model/workflow, ZIP integrity. No Xcode SDK or physical iPhone/JASSO here; SwiftUI and MobileVLCKit runtime, actual network recovery, thermal behavior, distance accuracy and installation still require validation. See TEST_RESULTS_5_0_1.txt.
