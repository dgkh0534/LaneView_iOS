# LaneView 5.0.0 — Field-test candidate

Cumulative source patch for the working `LaneView_iOS_Fixed` repository. Applies to the successful 4.3 build (with NuGet/GZIP and deployment-target fixes) or the 4.4 ADAS patch. Does not replace `.git`, GitHub Actions workflow, ONNX model, or NuGet download script. Podfile retains the known successful iOS 26 deployment settings. Bundle ID `vn.laneview.ios` unchanged. No demo, CarPlay, WidgetKit, or new Apple App IDs intentionally added.

## Apply from Windows

Save the ZIP in Downloads. In PowerShell:

```powershell
cd "$env:USERPROFILE\Downloads\LaneView_iOS_Fixed"
git status
Expand-Archive -LiteralPath "$env:USERPROFILE\Downloads\LaneView_5_0_Field_Test_Patch.zip" -DestinationPath "." -Force
git add .
git commit -m "LaneView 5.0 field test"
git push
```

Open https://github.com/dgkh0534/LaneView_iOS/actions. Only download `LaneView-iOS-unsigned` from the new successful run matching this commit. Extract the IPA and install over the existing app with the same Apple account and same effective Bundle ID in Sideloadly. Do not uninstall the working version before testing; keep its IPA. If using GitHub CLI, optional `Scripts/Get-LatestIPA.ps1` downloads the artifact for the exact local commit after successful build. It never signs or installs the app.

## Power and recognition

- Default Eco: phone AI request interval >= 0.30 s (up to ~3.3 Hz); RTSP >= 0.65 s (up to ~1.5 Hz, timer and snapshot overhead can reduce this). Balanced: 0.20 s and 0.45 s. Adaptive duty cycle also depends on actual inference duration. At serious thermal state, interval >= 1 s; critical stops camera and AI. Low Power Mode uses Eco. No promise of 60 FPS AI or a fixed phone temperature.
- Phone camera preview remains independent of inference; 720p and requests 24 FPS when active format supports it. Two ONNX CPU threads, no thread spinning, model unchanged, smaller image conversion. Releases engines when sources stop. No new Core ML backend, no retraining. No duplicate inference queue.
- Lane pair follows near-to-far traces and can cross image center on bends. Partial observations remain dashed, no fabricated lane. NMS and confidence filtering plus frame matching suppress weak single-frame detections; matched positions and lane geometry are smoothed. No claim of travel direction or exact classification (YOLOP model unchanged).
- JASSO RTSP uses existing MobileVLCKit decoder snapshots via its documented `saveVideoSnapshotAt:withWidth:andHeight:` API, samples actual decoded images into the same YOLOP engine. Asynchronous bounded wait, no synthetic image, no stale frame on disconnect, no overlay on RTSP preview because exact displayed-frame synchronization not established. A snapshot is not a direct continuous frame callback; this integration requires hardware validation. If the camera does not support the configured RTSP stream, no AI results are displayed.

## Honda City RS calibration — only while parked

Honda Vietnam reference (City RS 2023 variant): overall length 4589 mm, width 1748 mm, height 1467 mm, wheelbase 2600 mm. Newer City RS 2026 launch adds 5 mm to length. Actual model year unknown. Sources: https://www.honda.com.vn/o-to/san-pham/honda-city/index.html and https://www.honda.com.vn/o-to/tin-tuc/honda-viet-nam-chinh-thuc-ra-mat-honda-city-moi-dien-mao-the-thao-di-cung-trang-bi-tien-ich-hien-dai-chat-the-thao-net-ca-tinh . Neither provides the installed camera-to-bumper distance. Do not guess it from vehicle length.

1. Park in a closed flat area, fixed camera mount, with a helper. No markers on a live road. Measure horizontal setback from camera ground projection to front bumper in metres; measure three ground points along vehicle centerline from bumper (for example 5, 10, 20 m) using a tape.
2. Connect the correct source, keep the same orientation, resolution and angle. Info > Honda City RS > calibration from current image. Confirm parked, enter measured setback, tap each ground marker in the frozen image and enter its measured distance. Save after the middle point passes the consistency check (max 0.75 m or 12%).
3. Profile stored per camera source/RTSP identity, aspect and orientation. Fit `y = horizon + scale/(distance + setback)` on the near/far points, check middle. Interpolate only, no extrapolation. Require sufficiently straight observed lane pair, high-confidence central vehicle ground contact, matching orientation/aspect. It cannot reliably distinguish oncoming from preceding vehicles or detect grades/occlusion; the number is an experimental estimate, not a verified vehicle gap. A mount change requires recalibration. Verify on additional measured targets before enabling any experimental alert. Do not use on bends, grades, rain or when ground contact is obscured; never use for braking or safety decisions.
4. Experimental advisory toggle defaults OFF. Only if explicitly enabled will a low estimate relative to reference speed be indicated; no safe-distance assurance and no vehicle control. Keep it off for first test.

## Capture a log without reinstalling

Info > Nhật ký kiểm thử > Bắt đầu ghi nhật ký. Test parked with iPhone camera first, then connect JASSO Wi-Fi in iOS Settings, enter the full verified RTSP URL and test. Camera model/firmware/RTSP path not verified. `rtsp://192.168.1.1:554/...` is only a placeholder; use confirmed path, not a guessed URL. App logs status, thermal state, AI processing and sampled normalized detections/lanes, GPS speed (no coordinates), available estimated range. Up to 2 MB per session and 5 files. No URL, credentials, video or audio recorded by default. Stop/save, use Share to export JSONL via Files. Optional button saves a single current frame to share explicitly. This is app diagnostics, not JASSO internal firmware logs or SD-card footage. Export any private images only if intended.

## Verification scope

51 synthetic/pure-Swift regression checks on Linux; Swift syntax parse only for all iOS files. Ruby Podfile syntax checked. Logo RGB 1024x1024. No Apple SDK available in this environment; new SwiftUI, Objective-C VLC snapshot integration, runtime thermal behavior, live RTSP compatibility, device latency and physical ranging are not yet verified. Build PASS on 4.3 is not proof of 5.0 build or road accuracy. Test parked first, then a passenger can collect data while the driver focuses on the road; do not rely on the app for driving decisions. Avoid direct sunlight/charging if phone becomes hot.
