# LaneView 5.2.1 (Build 58) — HUD, Apple Maps, Tự dò RTSP JASSO & ADAS bám xe chuẩn

Bản cập nhật **LaneView 5.2.1 (build 58)** giữ nguyên toàn bộ Bundle ID (`vn.laneview.ios`, `vn.laneview.ios.widget`), mô hình `yolop.onnx`, hiệu chuẩn `RangeValidation.swift`, và 95 bài test gốc `Tests/main.swift`.

## Điểm mới chính

1. **Tự dò RTSP & xuất nhật ký camera JASSO (`LaneView/RTSPDiscovery.swift`)**
   - Mở **Nguồn camera** → bấm **Tự dò RTSP & lấy log cam** khi iPhone đang kết nối Wi-Fi camera JASSO.
   - Tự đọc địa chỉ Wi-Fi `en0`, quét nhanh cổng `554 / 8554 / 80 / 8080 / 1935` trên gateway camera, thử `OPTIONS` + `DESCRIBE` với các đường dẫn RTSP phổ biến (`/live`, `/stream`, `/livestream/12`, `/livestream/11`, `/live/ch00_0`, `/h264`, `/movie/live`, ...).
   - Khi thấy luồng `200 OK`: tự điền URL và kết nối ngay vào VLC + ADAS.
   - Nếu cam chặn/chỉ mở HTTP: xuất log kỹ thuật gọn, hỗ trợ **Sao chép log dò cam** hoặc **Chia sẻ log dò cam** để phân tích ngay.

2. **Thuật toán ADAS bám xe gần trước mặt nhất & làm mượt làn đường (`LaneView/ADASTracker.swift`)**
   - **Lọc bỏ xe xa và xe khác làn**: loại bỏ khung nhỏ ở xa (`y2 < 0.46`, rộng/cao `< 5.5%`) và xe nằm ngoài hành lang làn đường trước mặt.
   - **Khóa 1 xe gần nhất phía trước (`LeadVehicleTracker`)**: chỉ bám 1 xe gần nhất trong làn, dùng vùng chết vi mô (`deadband = 0.006`) + lọc EMA thích ứng (`alpha = 0.24–0.62`) + trễ chuyển mục tiêu 2 khung liên tiếp (hết giật/nhảy qua lại giữa hai xe) + giữ mượt tối đa 2 khung rớt tạm (`<= 0.65s`).
   - **Làm mượt làn đường (`LaneStabilizer`)**: khớp cong bậc 2 có chính quy hóa + lọc điểm nhiễu IRLS trong đúng phạm vi `[minY, maxY]` quan sát được (không bao giờ bịa vạch làn), chặn nhảy vọt bất thường 1 khung và giữ mượt khi đi qua vạch đứt (`<= 0.60s`).
   - **An toàn cự ly hiệu chuẩn**: gắn cờ `leadCoasted` và `laneCoasted` trên `RoadFrame` — `RangeProfile.reading` chỉ tính khoảng cách mét từ khung đo thật mới nhất, không tính từ khung giữ tạm.

3. **Giao diện ADAS kiểu Honda SENSING / Civic & CR-V (`RoadView`, `CameraDetectionOverlay`)**
   - Nền cụm đồng hồ tối tối giản, xe chủ ở giữa phía dưới, dải làn đường phát sáng mượt, chùm cảm biến hướng về duy nhất xe trước đang bám và bật cảnh báo cam khi khoảng cách hiệu chuẩn thấp hơn mức tối thiểu theo tốc độ.
   - Chế độ Camera vẽ khung góc (corner brackets) quanh duy nhất xe trước đang bám.

4. **HUD CarPlay song song Waze & Bản đồ Apple Maps**
   - 4 tab: **HUD** / **Bản đồ** / **ADAS** / **Camera** (khởi tạo lười VLC, Camera và MapKit để mát máy).
   - Nút chính nền trắng chữ đen (`.tint(.white).foregroundStyle(.black)`), phần hạn ký cuối trang tối giản không khung viền.

## Kiểm thử trên macOS / CI

```bash
bash Scripts/test_hud.sh
```

> Lưu ý: Bản đóng gói được kiểm tra tĩnh và mô phỏng thuật toán trên Linux sandbox; biên dịch Xcode 27 và chạy thực tế trên iPhone 16 Pro / CarPlay / camera JASSO được thực hiện qua GitHub Actions và kiểm thử thực tế trên máy.
