# LaneView 5.2.1 (Build 58) — HUD Minimalist, Waze, Widget iPhone & CarPlay Release

Phiên bản hoàn thiện phát triển tiếp từ **LaneView 5.2.0 (build 57)**, giữ nguyên toàn bộ module ADAS, YOLOP (`yolop.onnx`), hiệu chuẩn 6 mốc (`Calibration.swift` + `RangeValidation.swift`), kết nối RTSP/SmartConnect, Bundle ID (`vn.laneview.ios`, `vn.laneview.ios.widget`) và GitHub Actions workflow hiện có.

## 1. Thay đổi chính so với 5.2.0

### Hiệu năng & Giảm nhiệt iPhone 16 Pro
- **Khởi tạo lười phần cứng & VLC (`Services.swift`, `RTSP.swift`)**: `VLCMediaPlayer` và `AVCaptureSession` chỉ được khởi tạo khi người dùng chủ động mở camera JASSO hoặc camera sau iPhone. Ở chế độ HUD-only, ứng dụng hoàn toàn không khởi tạo camera, LibVLC, YOLOP hay pipeline inference.
- **Loại bỏ vòng vẽ 2 Hz vô điều kiện (`LaneViewApp.swift`)**: Gỡ bỏ `TimelineView(.periodic(by: 0.5))` và `companionTimer` chạy liên tục kể cả khi rảnh. Giao diện HUD chuyển sang cập nhật theo sự kiện GPS; watchdog 0.5 giây (`.task(id: active)`) chỉ chạy khi camera/RTSP đang hoạt động để xóa khung hình AI quá hạn 1.5 giây.
- **Tự điều tiết tần suất Live Activity (`HUDPolicy.swift`, `Companion.swift`)**: Tần suất tối thiểu 1.0 giây khi có số đo ADAS (tránh nhấp nháy `staleDate` 1.5 giây), 1.5 giây ở chế độ GPS-only, và tự nới lên 2.5 giây khi iPhone ở trạng thái nhiệt `.serious` hoặc bật Chế độ nguồn điện thấp.

### HUD Minimalist, GPS & Waze
- **Mở Waze chuẩn chính thức (`HUDView.swift`, `HUDPolicy.swift`, `project.yml`)**: Bổ sung `LSApplicationQueriesSchemes: [waze]` trong `Info.plist`. Nút **Mở Waze** ưu tiên mở trực tiếp `waze://` nếu đã cài Waze (không bật trung gian qua Safari), tự động fallback sang App Store (`https://apps.apple.com/app/id323229106`) hoặc Universal Link (`https://waze.com/ul`) nếu chưa cài.
- **Hiển thị độ mới & phân biệt rõ số đo**: HUD hiển thị rõ `Tốc độ GPS · HH:mm:ss` khi fix hợp lệ, tách biệt hoàn toàn với `Khoảng cách ước tính`. Màn hình ADAS cũng dùng `gps.currentSpeed` có kiểm tra độ mới và nhãn `Tốc độ GPS`.
- **Xử lý chặt quyền Vị trí & Live Activities**:
  - `SpeedService` dừng `stopUpdatingLocation()` ngay khi bị chuyển sang `.reducedAccuracy` hoặc `.denied`/`.restricted`, tránh ghi đè thông báo lỗi.
  - Tách trạng thái `hudActive` khỏi `enabled` (Live Activity): nếu người dùng tắt quyền Live Activities, HUD GPS trong app vẫn hoạt động ở foreground (tự tắt GPS khi vào nền để tránh tốn pin/nóng máy) và hiện lối tắt **Cài đặt** ngay trong thẻ HUD.
  - Xóa Live Activity mồ côi (`clearOrphans()`) trước khi tạo mới, tránh nhân đôi Live Activity.
- **Chấm trạng thái & Footer gia hạn**:
  - Chấm trạng thái Camera: xanh mint (đang hoạt động), vàng (đang kết nối), xám (đang tắt), không thêm chữ phụ ở góc preview.
  - Nâng cấp bộ giải mã CMS trong `SigningExpiry.swift` hỗ trợ cả **definite-length DER** và **indefinite-length BER / constructed OCTET STRING** trên `embedded.mobileprovision` thực tế của Apple/Sideloadly; vẫn fail-closed và hiển thị đúng `"Hết hạn ký: Không xác định"` khi không đọc được profile.
  - Bỏ gradient rối ở nền chính; giữ nền tối trung tính, font San Francisco và SF Symbols.

### Widget iPhone & CarPlay
- **Live Activity (`LaneViewWidget.swift`, `LaneActivity.swift`)**:
  - Xóa lỗi lặp nhãn `"GPS"` / `"Chờ GPS"` 2 lần trên Màn hình khóa; truyền `statusNote` trung thực khi chưa có tín hiệu GPS.
  - Hoàn thiện vùng mở rộng Dynamic Island (`.leading`, `.trailing`, `.center`, `.bottom`).
  - Giữ `.supplementalActivityFamilies([.small])` cho CarPlay Live Activity (tự ẩn số liệu về `—` khi hết hạn hoặc ra nền).
- **Widget mở nhanh (`LaneStatusWidget`)**:
  - Giữ đủ 3 family `[.systemSmall, .systemMedium, .accessoryRectangular]` (CarPlay dùng `.systemSmall`).
  - Hỗ trợ `@Environment(\.showsWidgetContainerBackground)`, `@Environment(\.widgetRenderingMode)` và `.widgetAccentable()` cho StandBy, CarPlay và Home Screen chế độ Tinted/Accented.

---

## 2. Hướng dẫn cập nhật & Build IPA trên Windows + GitHub Actions

> **Lưu ý an toàn**: Sao lưu sẵn một file IPA ổn định (bản cũ đang dùng được) trước khi cài đè để tiết kiệm lượt ký Sideloadly. Không cài lên iPhone trước khi GitHub Actions báo **PASS** và đã kiểm tra `LaneViewWidget.appex` bên trong IPA.

### Bước 1: Áp dụng bản vá trên Windows (PowerShell)
Tải `LaneView_5_2_1_HUD_Patch.zip` vào thư mục `Downloads`, sau đó mở PowerShell tại thư mục repo Git của bạn (ví dụ `$env:USERPROFILE\Downloads\LaneView_iOS_Fixed`):

```powershell
cd "$env:USERPROFILE\Downloads\LaneView_iOS_Fixed"
git status --short

# Sao lưu nếu đang có chỉnh sửa cục bộ chưa commit
Expand-Archive -LiteralPath "$env:USERPROFILE\Downloads\LaneView_5_2_1_HUD_Patch.zip" -DestinationPath . -Force

git status --short
git diff --stat
```

### Bước 2: Kiểm tra diff, commit và push để GitHub Actions build IPA
```powershell
git add Shared/HUDPolicy.swift Shared/LaneActivity.swift LaneView/SigningExpiry.swift LaneView/Services.swift LaneView/RTSP.swift LaneView/Companion.swift LaneView/HUDView.swift LaneView/LaneViewApp.swift LaneView/Diagnostics.swift LaneViewWidget/LaneViewWidget.swift project.yml Scripts/Get-LatestIPA.ps1 Scripts/test_hud.sh Tests/HUD/main.swift README_5_2_1_HUD.md TEST_RESULTS_5_2_1_HUD.txt
git commit -m "LaneView 5.2.1 - Minimalist HUD, lazy VLC/Camera, Waze deep link, CarPlay/iPhone widget polish"
git push origin main
```

### Bước 3: Kiểm tra Artifact IPA trước khi cài Sideloadly
1. Mở tab **Actions** trên GitHub repo (`dgkh0534/LaneView_iOS`), chờ workflow **Build unsigned iOS IPA** hoàn tất màu xanh.
2. Tải artifact `LaneView-iOS-unsigned` (hoặc chạy `.\Scripts\Get-LatestIPA.ps1`).
3. Kiểm tra nhanh cấu trúc IPA bằng PowerShell trước khi mở Sideloadly:

```powershell
Add-Type -AssemblyName System.IO.Compression.FileSystem
$ipa = "$env:USERPROFILE\Downloads\LaneView_unsigned.ipa"
$zip = [System.IO.Compression.ZipFile]::OpenRead($ipa)
$entries = $zip.Entries | Select-Object -ExpandProperty FullName
$zip.Dispose()

# Phải có tất cả các mục sau:
$entries | Where-Object { $_ -match 'yolop\.onnx$|LaneViewWidget\.appex/Info\.plist$|LaneView\.app/Info\.plist$' }
```

Xác nhận đủ 3 mục:
- `Payload/LaneView.app/Info.plist`
- `Payload/LaneView.app/yolop.onnx`
- `Payload/LaneView.app/PlugIns/LaneViewWidget.appex/Info.plist`

### Bước 4: Cài đặt / Re-sign bằng Sideloadly
1. Mở **Sideloadly**, chọn `LaneView_unsigned.ipa`.
2. Dùng **đúng Apple ID** đã dùng trước đây; giữ nguyên Bundle ID mặc định (`vn.laneview.ios`).
3. Trong mục **Advanced Options** của Sideloadly:
   - **KHÔNG** bật tùy chọn gỡ bỏ App Extensions (*Remove limitations / Remove plugins / Remove extensions*).
   - Đảm bảo tùy chọn giữ nguyên Bundle ID và ký cả plugin `vn.laneview.ios.widget`.
4. Nhấn **Start** để ký và nạp lên iPhone 16 Pro qua cáp USB.

---

## 3. Danh sách kiểm thử bắt buộc trên iPhone 16 Pro & Honda City RS (khi xe đỗ)

1. **Biên dịch Xcode & Test tự động**: Xác nhận GitHub Actions `xcodebuild` PASS cả `LaneView` và `LaneViewWidget`; trên Mac có Swift chạy thêm `bash Scripts/test_hud.sh` (30 assertions) và `Tests/main.swift` (95 assertions).
2. **Widget iPhone**: Thêm `LaneView HUD` (`systemSmall`, `systemMedium`, và `accessoryRectangular` trên Màn hình khóa); kiểm tra chế độ Dark, Light, Tinted; nhấn mở đúng tab HUD (`laneview://hud`).
3. **Live Activity**: Test `Bật HUD` -> hiện trên Dynamic Island & Màn hình khóa; thử tắt quyền Live Activities trong Cài đặt iPhone -> HUD vẫn chạy trong app và hiện nút `Cài đặt`; bật lại -> tự nhận Live Activity khi quay lại app; vuốt tắt Live Activity -> GPS nền tự dừng.
4. **GPS & Quyền vị trí**: Thử từ chối vị trí, tắt Vị trí chính xác (Reduced Accuracy), mất tín hiệu trong hầm/nhà (quá 4 giây phải về `—`, không hiện `0` giả), bật HUD và chuyển sang nền.
5. **Waze Deep Link**: Nhấn `Mở Waze` khi đã cài Waze -> mở thẳng app Waze; thử trên máy không cài Waze -> mở App Store / web fallback.
6. **CarPlay có dây (Honda City RS)**: Cắm cáp USB, mở Waze trên CarPlay, kiểm tra thực tế bề mặt Widget (`systemSmall`) và Live Activity (`.small`) mà iOS 27 và đầu xe Honda City RS hỗ trợ; không kỳ vọng HUD phủ lên toàn màn hình Waze.
7. **Nhiệt độ & Hiệu năng**: Chạy 15–20 phút chế độ HUD-only (không bật camera) so với ADAS/Camera; đo bằng Xcode Instruments để kiểm tra thực tế CPU/GPU/ANE và nhiệt độ.
8. **Xác nhận Extension sau Sideloadly**: Sau khi cài bằng Sideloadly, kiểm tra `LaneView HUD` có xuất hiện trong danh sách thêm Widget trên iPhone và mục Live Activities trong Cài đặt.
9. **Dữ liệu ADAS cũ**: Khi đang mở camera/ADAS và chuyển sang nền hoặc bấm Dừng, số đo khoảng cách trên HUD và Live Activity phải xóa ngay về `—` / `Chưa đo`.
10. **Footer gia hạn**: Xác minh footer hiển thị đúng ngày giờ hết hạn đọc từ `embedded.mobileprovision` (và thử trường hợp không có profile -> hiện `"Hết hạn ký: Không xác định"`).
