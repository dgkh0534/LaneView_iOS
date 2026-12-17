# LaneView 5.2.1 (Build 58) — HUD Minimalist, Apple Maps, Waze, Widget iPhone & CarPlay Release

Phiên bản hoàn thiện phát triển tiếp từ **LaneView 5.2.0 (build 57)**, giữ nguyên toàn bộ module ADAS, YOLOP (`yolop.onnx`), hiệu chuẩn 6 mốc (`Calibration.swift` + `RangeValidation.swift`), kết nối RTSP/SmartConnect, Bundle ID (`vn.laneview.ios`, `vn.laneview.ios.widget`) và GitHub Actions workflow hiện có.

## 1. Thay đổi chính so với 5.2.0

### Hiệu năng & Giảm nhiệt iPhone 16 Pro
- **Khởi tạo lười phần cứng, VLC & MapKit (`Services.swift`, `RTSP.swift`, `MapHUDView.swift`)**: `VLCMediaPlayer` và `AVCaptureSession` chỉ được khởi tạo khi người dùng chủ động mở camera JASSO hoặc camera sau iPhone; `MapHUDView` (Apple MapKit) chỉ được gắn vào cây giao diện khi chuyển sang tab **Bản đồ**. Ở chế độ HUD-only, ứng dụng hoàn toàn không khởi tạo camera, LibVLC, YOLOP, pipeline inference hay MapKit.
- **Loại bỏ vòng vẽ 2 Hz vô điều kiện (`LaneViewApp.swift`)**: Gỡ bỏ `TimelineView(.periodic(by: 0.5))` và `companionTimer` chạy liên tục kể cả khi rảnh. Giao diện HUD chuyển sang cập nhật theo sự kiện GPS; watchdog 0.5 giây (`.task(id: active)`) chỉ chạy khi camera/RTSP đang hoạt động để xóa khung hình AI quá hạn 1.5 giây.
- **Tự điều tiết tần suất Live Activity (`HUDPolicy.swift`, `Companion.swift`)**: Tần suất tối thiểu 1.0 giây khi có số đo ADAS (tránh nhấp nháy `staleDate` 1.5 giây), 1.5 giây ở chế độ GPS-only, và tự nới lên 2.5 giây khi iPhone ở trạng thái nhiệt `.serious` hoặc bật Chế độ nguồn điện thấp.

### HUD Minimalist, Apple Maps & Chạy song song Waze
- **Tab Bản đồ Apple Maps (`MapHUDView.swift`, `LaneViewApp.swift`)**:
  - Bổ sung tab **Bản đồ** cạnh **HUD / ADAS / Camera**, chạy **Apple MapKit** trực tiếp trên iPhone với nền 2D phẳng (`.elevation(.flat)`) để giảm tải GPU, hỗ trợ bám hướng xe (`followsHeading: true`), bật/tắt lớp giao thông, chuyển chế độ Bản đồ/Vệ tinh và ghim tốc độ GPS thật góc trên.
  - Hỗ trợ tìm điểm đến (`MKLocalSearch`), tính lộ trình ô tô (`MKDirections` + đường tuyến `MapPolyline` kèm cự ly & thời gian dự kiến), mở sang Apple Maps hoặc chuyển thẳng điểm đến đó sang **Waze** (`Đi bằng Waze` dùng `waze://?ll=lat,lon&navigate=yes`).
  - Tự tắt GPS khi rời tab Bản đồ hoặc ra nền nếu chưa bật Live Activity để không hao pin/nóng máy.
  - Ghi rõ Apple Maps chạy trên iPhone (không gồm cảnh báo camera của Waze và không thay thế app dẫn đường CarPlay).
- **Mở Waze chuẩn chính thức (`HUDView.swift`, `MapHUDView.swift`, `HUDPolicy.swift`, `project.yml`)**: Bổ sung `LSApplicationQueriesSchemes: [waze]` trong `Info.plist`. Ưu tiên mở trực tiếp `waze://` (hoặc `waze://?ll=...&navigate=yes` khi đã chọn điểm đến trên Bản đồ), tự động fallback sang App Store (`https://apps.apple.com/app/id323229106`) hoặc Universal Link (`https://waze.com/ul`).
- **Hiển thị độ mới & phân biệt rõ số đo**: HUD hiển thị rõ `Tốc độ GPS · HH:mm:ss` khi fix hợp lệ, tách biệt hoàn toàn với `Khoảng cách ước tính`. Màn hình ADAS cũng dùng `gps.currentSpeed` có kiểm tra độ mới và nhãn `Tốc độ GPS`.
- **Xử lý chặt quyền Vị trí & Live Activities**:
  - `SpeedService` dừng `stopUpdatingLocation()` ngay khi bị chuyển sang `.reducedAccuracy` hoặc `.denied`/`.restricted`, tránh ghi đè thông báo lỗi.
  - Tách trạng thái `hudActive` khỏi `enabled` (Live Activity): nếu người dùng tắt quyền Live Activities, HUD GPS trong app vẫn hoạt động ở foreground (tự tắt GPS khi vào nền để tránh tốn pin/nóng máy) và hiện lối tắt **Cài đặt**.
  - Xóa Live Activity mồ côi (`clearOrphans()`) trước khi tạo mới, tránh nhân đôi Live Activity.
- **Nút màu trắng, chấm trạng thái & Footer gia hạn không khung viền**:
  - Đổi toàn bộ nút chính (`Bật HUD` / `Tắt HUD`, `Mở camera` / `Dừng`) sang nền trắng chữ đen (`.tint(.white).foregroundStyle(.black)`) và các nút phụ (`Mở Waze`, `Đi bằng Waze`, `Nguồn camera`, `Cài đặt`, `Thông tin`) sang chữ trắng trên kính tối.
  - Gỡ bỏ hoàn toàn khung viền, hộp nền và đường kẻ ngang ở footer ngày hết hạn ký trên cả tab HUD và tab Bản đồ (vẫn giữ tách biệt khỏi `ScrollView` để không chồng lấn nội dung).
  - Chấm trạng thái Camera: xanh mint (đang hoạt động), vàng (đang kết nối), xám (đang tắt), không thêm chữ phụ ở góc preview.
  - Nâng cấp bộ giải mã CMS trong `SigningExpiry.swift` hỗ trợ cả **definite-length DER** và **indefinite-length BER / constructed OCTET STRING** trên `embedded.mobileprovision`; vẫn fail-closed và hiển thị đúng `"Hết hạn ký: Không xác định"` khi không đọc được profile.

### Widget iPhone & CarPlay
- **Live Activity (`LaneViewWidget.swift`, `LaneActivity.swift`)**:
  - Xóa lỗi lặp nhãn `"GPS"` / `"Chờ GPS"` 2 lần trên Màn hình khóa; truyền `statusNote` trung thực khi chưa có tín hiệu GPS.
  - Hoàn thiện vùng mở rộng Dynamic Island (`.leading`, `.trailing`, `.center`, `.bottom`) và đặt màu nút hệ thống Live Activity sang trắng.
  - Giữ `.supplementalActivityFamilies([.small])` cho CarPlay Live Activity (tự ẩn số liệu về `—` khi hết hạn hoặc ra nền).
- **Widget mở nhanh (`LaneStatusWidget`)**:
  - Giữ đủ 3 family `[.systemSmall, .systemMedium, .accessoryRectangular]` (CarPlay dùng `.systemSmall`).
  - Hỗ trợ `@Environment(\.showsWidgetContainerBackground)`, `@Environment(\.widgetRenderingMode)` và `.widgetAccentable()` cho StandBy, CarPlay và Home Screen chế độ Tinted/Accented.

---

## 2. Hướng dẫn cập nhật & Build IPA trên Windows + GitHub Actions

> **Lưu ý an toàn**: Sao lưu sẵn một file IPA ổn định (bản cũ đang dùng được) trước khi cài đè để tiết kiệm lượt ký Sideloadly. Không cài lên iPhone trước khi GitHub Actions báo **PASS** và đã kiểm tra `LaneViewWidget.appex` bên trong IPA.

### Bước 1: Áp dụng bản vá trên Windows (PowerShell)
Tải `LaneView_5_2_1_HUD_Patch.zip` và `Push-LaneView-5.2.1.ps1` vào thư mục `Downloads`, rồi chạy:

```powershell
powershell -ExecutionPolicy Bypass -File "$env:USERPROFILE\Downloads\Push-LaneView-5.2.1.ps1"
```

Hoặc giải nén & push thủ công:

```powershell
cd "$env:USERPROFILE\Downloads\LaneView_iOS_Fixed"
Expand-Archive -LiteralPath "$env:USERPROFILE\Downloads\LaneView_5_2_1_HUD_Patch.zip" -DestinationPath . -Force
git add Shared/HUDPolicy.swift Shared/LaneActivity.swift LaneView/SigningExpiry.swift LaneView/Services.swift LaneView/RTSP.swift LaneView/Companion.swift LaneView/HUDView.swift LaneView/MapHUDView.swift LaneView/LaneViewApp.swift LaneView/Diagnostics.swift LaneViewWidget/LaneViewWidget.swift project.yml Scripts/Get-LatestIPA.ps1 Scripts/test_hud.sh Tests/HUD/main.swift README_5_2_1_HUD.md TEST_RESULTS_5_2_1_HUD.txt
git commit -m "LaneView 5.2.1 - Apple Maps tab, Waze companion, white buttons & borderless footer"
git push origin main
```

### Bước 2: Kiểm tra Artifact IPA trước khi cài Sideloadly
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

### Bước 3: Cài đặt / Re-sign bằng Sideloadly
1. Mở **Sideloadly**, chọn `LaneView_unsigned.ipa`.
2. Dùng **đúng Apple ID** đã dùng trước đây; giữ nguyên Bundle ID mặc định (`vn.laneview.ios`).
3. Trong mục **Advanced Options** của Sideloadly: **KHÔNG** bật gỡ bỏ App Extensions / Plugins.
4. Nhấn **Start** để ký và nạp lên iPhone 16 Pro qua cáp USB.

---

## 3. Danh sách kiểm thử bắt buộc trên iPhone 16 Pro & Honda City RS (khi xe đỗ)

1. **Biên dịch Xcode & Test tự động**: Xác nhận GitHub Actions `xcodebuild` PASS cả `LaneView` và `LaneViewWidget`; trên Mac chạy thêm `bash Scripts/test_hud.sh` (36 assertions) và `Tests/main.swift` (95 assertions).
2. **Tab Bản đồ Apple Maps**: Kiểm tra hiển thị vị trí thật, tốc độ GPS góc trên, tìm địa điểm khi xe đỗ, vẽ lộ trình ô tô, nút `Đi bằng Waze` mở đúng tọa độ trên Waze, và GPS tự tắt khi rời tab Bản đồ nếu HUD đang tắt.
3. **Widget iPhone & Live Activity**: Thêm `LaneView HUD` (`systemSmall`, `systemMedium`, `accessoryRectangular`), kiểm tra Dynamic Island & Màn hình khóa, kiểm tra chạy song song với Waze trên CarPlay có dây (Honda City RS).
4. **Nhiệt độ & Hiệu năng**: So sánh 15–20 phút chế độ HUD-only, Bản đồ Apple Maps và ADAS/Camera bằng Xcode Instruments.
5. **Footer gia hạn & Nút trắng**: Kiểm tra nút trắng rõ nét trên nền tối và footer ngày hết hạn không có khung viền.
