# LaneView 5.1 — CarPlay Companion (experimental source)

Base: 4.3 clean source + 4.3 ONNX build/gzip fixes + 5.0.1 field-test patch. Main bundle ID `vn.laneview.ios` unchanged; new widget extension `vn.laneview.ios.widget`. iOS 26+. Existing YOLOP ONNX weights retained; no new model conversion or FP16 quantization.

## Update on Windows

Download `LaneView_5_1_CarPlay_Companion_Patch.zip`. In PowerShell:

```powershell
cd "$env:USERPROFILE\Downloads\LaneView_iOS_Fixed"
git status --short
# Commit or back up any existing local changes before applying.
Expand-Archive -LiteralPath "$env:USERPROFILE\Downloads\LaneView_5_1_CarPlay_Companion_Patch.zip" -DestinationPath . -Force
git status --short
git diff --stat
git add .
git commit -m "LaneView 5.1 experimental CarPlay companion"
git push
```

The patch replaces the matching source/config files; inspect the diff first if the repository has independent edits. Do not delete the existing `LaneView/Resources/yolop.onnx`, or signing files. The full source archive is a separate clean fallback, not needed for a normal update. GitHub Actions must build the unsigned IPA successfully; check `LaneView.app/PlugIns/LaneViewWidget.appex` and the main Info.plist in the artifact. Install using the same Apple ID and main Bundle ID in Sideloadly. Do not select an option to remove app extensions. Free signing might fail for the widget or use another App ID; if necessary keep 5.0.1 and diagnose the actual signing log. No CarPlay app entitlement or App Groups added.

## Test on iPhone 16 Pro / Honda City RS (parked)

1. Connect wired CarPlay by USB; connect iPhone Wi-Fi to JASSO. Launch Waze on CarPlay and LaneView on the phone. Confirm camera and GPS data independently. Keep LaneView visible and phone unlocked. It stops processing on background/critical thermal state, as before. Do not use the phone while driving.
2. Select JASSO or the phone camera. Open the information sheet, calibration. In a closed level area, camera fixed, measure setback and six ground marks from the front bumper. Add three fit marks first, then three distinct held-out check marks, e.g. 5/15/30 m then 8/20/26 m. Long-range support accepts marks up to 150 m, but strict geometry/pixel gates may reject them. Do not extrapolate; old profiles must be recalibrated.
3. Compare against independent physical measurements of an actual parked vehicle, at different distances, lighting, slopes and camera mounting conditions. Ground-mark checks do not validate detection or establish a statistical confidence bound. The displayed margin includes held-out ground error plus a two-model-input-pixel sensitivity scenario; it is NOT a measured vehicle error bound. Do not rely on it to brake or establish compliance. A low-confidence, clipped, ambiguous, out-of-range or stale observation yields no numerical range. RTSP snapshot acquisition time is local, not a verified sensor exposure timestamp; end-to-end delay must be measured separately.
4. Start camera, tap Bật Live. Enable Live Activities for LaneView in iOS if necessary. In CarPlay Dashboard try the small Live Activity alongside Waze, or add LaneView's static system-small widget in CarPlay settings on iPhone. Static widget only shows launch instructions; it intentionally never caches cự ly. Actual placement/refresh is system-controlled; Waze full-screen cannot have an arbitrary overlay. Live Activity submits valid updates at most roughly once per second (validity transitions may update sooner); staleDate is 1.5 s after local capture, the widget suppresses numbers when iOS reports stale. This is not a real-time display or guaranteed stale deadline. Test loss of camera and background while parked; stop button ends the activity. No collision alarms or braking control.
5. AI backend text / diagnostic log: CPU or Core ML EP · ANE chưa xác minh. Optional legacy ORT CoreML EP registration is attempted first (default Core ML compute units, not ANE-exclusive); if absent, session initialization fails or inference returns an error, the code falls back to CPU. Provider registration is not proof of offloaded nodes. Profile CPU/GPU/ANE with Xcode Instruments on device; no measured performance improvements are claimed. Preserve thermal throttling and critical stop. Compare CPU/EP output numerically on real frames before relying on either. 
6. Record logs and export: backend, inference ms, age, thermal state, range and detections. Test 15–30 min parked with Waze and CarPlay connected, confirm disconnect recovery and temperature. Reference distance uses nominal GPS speed and the existing Vietnam reference table (not automatic traffic-law compliance; road signs and actual road/weather conditions govern).

## Validation status

Linux Swift unit/regression tests and Swift syntax parse passed; YAML and shell checks passed. Apple SDK compilation, IPA signing, WidgetKit rendering, real-time refresh, JASSO stream, ANE, speed/range accuracy and Waze coexistence are not verified here. Xcode and the physical devices are required. Do not call this a production safety system. See TEST_RESULTS_5_1.txt.
