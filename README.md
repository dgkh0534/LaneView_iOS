# LaneView 4.3.0 — iOS Live Camera / Liquid Glass

Native SwiftUI, iOS 26+, thiết kế kiểm thử trên iOS 27. Không có demo, video mẫu, widget, CarPlay, tài khoản hay PWA trong app. Bundle ID `vn.laneview.ios` giữ như 4.0. Không có IPA đã build sẵn trong bộ mã nguồn.

## Build trên Windows bằng GitHub Actions
1. Giải nén, mở thư mục có `project.yml`, `Podfile`, `.github` và `LaneView`.
2. Tạo repo GitHub private mới (không tạo README). Model ONNX 31,817,335 byte, dưới giới hạn 100 MB/file của GitHub.
3. Mở PowerShell trong thư mục trên. Chạy `git init -b main`, `git add .`, `git commit -m "LaneView 4.3 Live Camera"`, `git remote add origin https://github.com/USERNAME/LaneView-iOS.git`, `git push -u origin main` (thay USERNAME). Nếu Git hỏi identity, đặt `git config user.name "Tên của bạn"` và `git config user.email "email của bạn"`.
4. GitHub > Actions > Build unsigned iOS IPA > Run workflow. Workflow chọn runner xcode-27, tạo Xcode project bằng XcodeGen, cài CocoaPods, chạy kiểm thử Swift, build arm64 iPhone và tạo IPA unsigned. Hạn mức runner tính theo tài khoản. Nếu thất bại, xem bước đỏ/build-log; không phải IPA đã được kiểm thử nếu build chưa xanh.
5. Tải artifact `LaneView-iOS-unsigned`, giải nén thành `LaneView_unsigned.ipa`.
6. Cài Sideloadly từ https://sideloadly.io/ và các phụ thuộc chính thức theo hướng dẫn. Cắm iPhone, mở khóa, tin cậy máy tính. Nạp IPA, chọn iPhone, đăng nhập Apple Account trực tiếp trong công cụ, Start. Bật Developer Mode nếu iPhone yêu cầu sau khi cài. Ký lại sau 7 ngày với tài khoản miễn phí; automatic refresh tùy điều kiện kết nối. Không jailbreak.

## Test khi xe đỗ
- Mở LaneView > Mở camera, cấp Camera và Location. Permission sheet không tự dừng camera (chỉ dừng khi vào background). Không ghi hình và không có truyền ảnh lên server.
- Camera preview AVCaptureSession 720p, inference tách queue, bỏ khung cũ, tối đa 10 yêu cầu inference/giây, không phải cam kết 10 FPS. Mô hình YOLOP 320 từ APK 4.0, CPU ONNX Runtime, letterbox RGB + mean/std, det_out + lane_line_seg. Chưa xác thực hiệu năng và đầu ra trên thiết bị iOS. Không có tracking hướng, không có khoảng cách thực hay cảnh báo an toàn. ADAS vẽ biên làn và box trong tọa độ ảnh, không phải bản đồ mặt đường từ trên xuống. Mô hình có thể sai hoặc bỏ sót.
- Xoay ngang, tắt/mở, khóa màn hình, từ chối quyền, quay lại app và mở lại. Dữ liệu quá 1,5 s bị ẩn; GPS quá 2 s hoặc chất lượng kém để trống. Khi lỗi AI, chờ 3 s trước lần thử tiếp theo. Không tự khởi động camera khi quay lại foreground.
- JASSO: kết nối Wi-Fi LNKJ_26f360 trong Settings, đóng Viidure, bật Local Network nếu được hỏi. Nguồn camera > nhập URL RTSP đầy đủ đã xác minh. Gateway 192.168.1.1, port 554 chỉ là thông tin cũ, chưa có path xác minh. VLC chạy RTSP TCP, xem hình trực tiếp, chưa đưa frame RTSP vào AI; không giả số ADAS. Khi 15 giây chưa phát, hiện lỗi. Không lưu URL/mật khẩu. Không đảm bảo tương thích camera cụ thể.
- Đặt giá đỡ chắc chắn không chắn tầm nhìn, test khi đỗ, không dựa vào app để giữ khoảng cách/phanh. Khi đổi vị trí camera, cần hiệu chuẩn mặt đường trước khi phát triển đo cự ly.

## Trạng thái kiểm thử
`TEST_RESULTS.txt` là kết quả thật của Swift CLI trên Linux. Parse không phải typecheck iOS. Chưa chạy Xcode, chưa tải Pods hoặc test thiết bị, chưa có số FPS hay sai số. Không tuyên bố app hoàn chỉnh hoặc không lỗi. Các dependency được ghim phiên bản và sẽ tải ở CI. Preview HTML/chat tách hoàn toàn khỏi target iOS.

## Thay đổi 4.3
- Dashboard bỏ thời gian inference, dòng biên làn, số đối tượng và thông báo lặp. Chỉ giữ nguồn, camera, ADAS, tốc độ, cự ly, hai nút chính. Thông tin kỹ thuật chuyển vào mục Thông tin.
- Trạng thái kết nối và lỗi hiển thị trong khung tương ứng; cho phép mở lại khi thất bại. Không có demo trong app.
- RTSP chờ tối đa 15 giây kể từ lần cuối phát thay vì tính từ lúc kết nối ban đầu. JASSO vẫn chỉ xem video. Không lưu URL giữa các phiên.
- Không đo cự ly thực, không tự suy diễn hướng xe, không đưa dữ liệu giả lên dashboard.
