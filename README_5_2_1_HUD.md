# LaneView 5.2.1 (Build 58) — HUD, Apple Maps, Tự dò RTSP JASSO & Honda SENSING ACC 3D

Bản cập nhật **LaneView 5.2.1 (build 58)** giữ nguyên toàn bộ Bundle ID (`vn.laneview.ios`, `vn.laneview.ios.widget`), mô hình `yolop.onnx`, hiệu chuẩn `RangeValidation.swift`, và 95 bài test gốc `Tests/main.swift`.

## Điểm mới chính

1. **Giao diện cụm đồng hồ Honda SENSING ACC 3D tối giản (`LaneView/HondaSensingView.swift`)**
   - **Icon 3D tối giản kiểu Honda SENSING**: xe chủ **Honda City RS (`CityRSEgo3D`)** luôn hiển thị cố định ở trung tâm (kể cả khi đường trống hoặc camera đang tắt ở chế độ `P`), kết hợp xe trước **3D clay xanh băng (`LeadSedan3D`)** khi khóa bám.
   - **Sóng radar ACC đồng tâm & tia chữ V**: phát ra từ mũi xe Honda City RS hướng về đúng xe gần nhất phía trước đang khóa bám; hiển thị khoảng cách `m` chỉ khi có hồ sơ hiệu chuẩn `RangeProfile` hợp lệ.
   - **Đèn pha & tông ánh sáng tự động theo thời gian trong ngày (`AmbientLighting`)**: ban ngày (`07:15–16:30`) nền xám slate gọn gàng, chiều tối & ban đêm (`16:30–07:15`) tự chuyển mượt sang nền đêm cùng vệt đèn pha LED lan tự nhiên trên mặt đường.
   - **Cụm đồng hồ siêu sạch**: tốc độ GPS căn giữa phía trên, chữ số **`P` / `N` / `D`** ở góc dưới bên phải (không có `R`: chạy GPS >= 2 km/h hiện `D`, dừng đèn đỏ hiện `N`, tắt/ngắt camera hiện `P`). Đã bỏ toàn bộ cảnh báo phanh (`PHANH`, viền cam) và các chữ kỹ thuật góc màn hình (`Kalman`, `60fps`, `LKAS`, `Cốt`, `SENSING`).

2. **Thuật toán ADAS bám xe gần nhất liên tục & nội suy mượt 60fps (`LaneView/ADASTracker.swift`, `RoadDisplayAnimator`)**
   - **Khóa duy nhất 1 xe gần nhất trong làn (`LeadVehicleTracker`)**: lọc bỏ xe ở xa và xe làn bên cạnh, kết hợp vùng chết vi mô (`deadband = 0.008`), ước lượng vận tốc có giảm chấn và giữ bám liên tục lên tới `2,0 giây / 6 khung AI` khi YOLOP rớt khung tạm ở tốc độ Eco/RTSP 2–3 Hz.
   - **Nội suy hiển thị 60fps (`RoadDisplayAnimator`)**: làm mượt chuyển động xe trước và vạch làn ở 60fps giữa các lần cập nhật AI, dừng hoàn toàn khi camera tắt (`P`) hoặc ở tab HUD để giữ mát máy.
   - **Làm mượt làn đường (`LaneStabilizer`)**: khớp cong bậc 2 có chính quy hóa + lọc điểm nhiễu IRLS trong đúng phạm vi quan sát được (không bịa vạch làn), giữ mượt qua vạch đứt lên tới `1,8 giây / 5 khung`.
   - **An toàn cự ly hiệu chuẩn**: gắn cờ `leadCoasted` và `laneCoasted` trên `RoadFrame` — `RangeProfile.reading` chỉ tính khoảng cách mét từ khung đo thật mới nhất, không tính từ khung giữ tạm.

3. **Tự dò RTSP & xuất nhật ký camera JASSO (`LaneView/RTSPDiscovery.swift`)**
   - Mở **Nguồn camera** → bấm **Tự dò RTSP & lấy log cam** khi iPhone đang kết nối Wi-Fi camera JASSO.
   - Tự quét nhanh cổng `554 / 8554 / 80 / 8080 / 1935` trên gateway Wi-Fi `en0`, thử `OPTIONS` + `DESCRIBE` với các đường dẫn RTSP phổ biến, tự điền URL & kết nối ngay khi thấy luồng `200 OK`, đồng thời hỗ trợ **Sao chép** hoặc **Chia sẻ log dò cam**.

4. **HUD CarPlay song song Waze & Bản đồ Apple Maps**
   - 4 tab: **HUD** / **Bản đồ** / **ADAS** / **Camera** (khởi tạo lười VLC, Camera và MapKit để mát máy).
   - Nút chính nền trắng chữ đen (`.tint(.white).foregroundStyle(.black)`), phần hạn ký cuối trang tối giản không khung viền.

## Kiểm thử trên macOS / CI

```bash
bash Scripts/test_hud.sh
```

> Lưu ý: Bản đóng gói được kiểm tra tĩnh, kiểm tra cân bằng cú pháp Swift và mô phỏng thuật toán trên Linux sandbox; biên dịch Xcode 27 và chạy thực tế trên iPhone 16 Pro / CarPlay / camera JASSO được thực hiện qua GitHub Actions và kiểm thử thực tế trên máy.
