<p align="center"><strong>Copyright © 2026 xnpty</strong></p>

<p align="center">
  <img src="mirrorgiacay/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" alt="" width="104">
</p>

<h1 align="center">mirrorgiacay</h1>

<p align="center"><a href="README.md">English</a> · <strong>Tiếng Việt</strong></p>

<p align="center">
  Xem và điều khiển iPhone ngay trên Mac qua Wi-Fi hoặc USB.<br>
  <b>macOS 13+</b> · Intel <code>x86_64</code> · Apple silicon <code>arm64</code>
</p>

<p align="center">
  <strong><a href="https://github.com/xnpty/mirrorgiacay/releases/download/v1.0.0/mirrorgiacay-1.0.0.dmg">Tải mirrorgiacay 1.0.0 cho Mac</a></strong>
  · <a href="https://github.com/xnpty/mirrorgiacay/releases/tag/v1.0.0">Thông tin bản phát hành</a>
</p>

## Giới thiệu

- **Xem video có tiếng trên Mac.** Qua Wi-Fi, chọn AirPlay để nhận hình H.264 và âm thanh. Trên Intel, CPU giải mã video với cạnh dài tối đa 1920 pixel tùy nguồn phát.
- **Chạm và gõ.** Bấm để chạm, kéo để vuốt, giữ để nhấn lâu. Bàn phím Mac hỗ trợ nhập văn bản và soạn tiếng Việt.
- **Xoay theo iPhone.** Cửa sổ chuyển giữa chiều ngang và chiều dọc. Rê chuột lên mép trên để hiện các nút điều khiển bên ngoài hình.
- **Chỉnh độ nét.** Mở **Xem → Độ nét** để chọn mức phù hợp. Khi một khung hình lỗi, ứng dụng giữ khung hình hoàn chỉnh gần nhất trong lúc chờ dữ liệu mới.

## Cài từ DMG

1. Tải tệp **mirrorgiacay-1.0.0.dmg** theo liên kết ở đầu trang và mở tệp.
2. Kéo **mirrorgiacay** vào thư mục **Applications**.
3. Đóng cửa sổ cài đặt, tháo ổ đĩa ảo và mở **mirrorgiacay** từ thư mục Ứng dụng.

Bản 1.0.0 được ký bằng chứng chỉ Apple Development và chưa được Apple công chứng. macOS có thể cảnh báo hoặc chặn khi mở tệp. Bạn có thể đối chiếu mã SHA-256 với mã trên trang phát hành trước khi cài.

Mục **mirrorgiacay → About mirrorgiacay** mặc định dùng tiếng Anh. Chọn **Tiếng Việt** trong cửa sổ này để đọc phần giới thiệu và mở hướng dẫn tiếng Việt. Ứng dụng sẽ ghi nhớ lựa chọn.

## Cài đặt từ mã nguồn

Máy cần bộ công cụ phát triển đầy đủ của Apple cho macOS, có `xcodebuild`, `swiftc`, cùng với `nasm`. Lần đầu biên dịch cần Internet để tải các thư viện.

```sh
git clone https://github.com/xnpty/mirrorgiacay.git
cd mirrorgiacay
./scripts/build-native.sh --install
open ~/Applications/mirrorgiacay.app
```

Khi tự biên dịch, ứng dụng được ký cục bộ. Nếu đã có bản cài cùng mã định danh, script chuyển bản đó vào `build/Previous.noindex/` trước khi thay thế. Chạy `./scripts/build-native.sh` để chỉ biên dịch.

## Kết nối

### Wi-Fi

1. Mở khóa iPhone và kết nối hai thiết bị vào cùng mạng Wi-Fi.
2. Chọn **Bật AirPlay** hoặc nhấn **⌘5** trên Mac. Cho phép truy cập mạng cục bộ khi macOS hỏi.
3. Trên iPhone, mở **Trung tâm điều khiển → Phản chiếu màn hình** rồi chọn tên **mirrorgiacay-…** trùng với tên hiển thị trên Mac. Nếu được hỏi, nhập mã hiện trên Mac vào iPhone.

Để điều khiển bằng chuột và bàn phím, iPhone cần tin cậy Mac, bật chế độ nhà phát triển và cho phép kết nối Wi-Fi với Mac. Nếu chưa ghép đôi, hãy dùng USB một lần và chọn **Tin cậy**. Chế độ điều khiển trực tiếp cần iPhone đã mở khóa.

### USB

Chọn **Để sau → Kết nối qua USB**, cắm cáp và mở khóa iPhone. macOS có thể yêu cầu quyền camera để nhận hình và quyền micrô để nhận âm thanh.

## Phím tắt

| Phím | Thao tác |
| --- | --- |
| ⌘1 / ⌘2 | Về màn hình chính / chuyển ứng dụng |
| ⌘3 / ⌘4 | Tìm kiếm / mở Trung tâm điều khiển |
| ⌘5 / ⌥⌘5 | Mở / dừng bộ thu AirPlay |
| ⌘K | Bật hoặc tắt điều khiển |
| ⌘T | Soạn văn bản cho iPhone |
| ⌘R | Kết nối lại |
| ⌘S | Lưu ảnh màn hình vào màn hình nền |

Nếu iOS chưa hỗ trợ gõ trực tiếp, nhấn **⌘T**, soạn văn bản rồi nhấn **⌘Return** để chép sang iPhone. Nhấn giữ ô nhập và chọn **Dán**. Thao tác này thay nội dung bảng nhớ tạm của iPhone.

## Khi gặp sự cố

- **Hình chậm hoặc thiếu tiếng qua Wi-Fi.** Nhấn **⌘5** và kiểm tra đúng tên bộ thu đã được chọn trên iPhone. Chế độ ảnh tương thích có thể chậm và không truyền âm thanh.
- **Mất kết nối.** Bộ thu chờ ba phút nếu iPhone ngắt phiên. Chọn lại tên bộ thu trên iPhone. Sau ba phút, nhấn **⌘5** để bật lại.
- **Không tìm thấy bộ thu.** Kiểm tra quyền **Mạng cục bộ**, quyền nhận kết nối đến và việc hai thiết bị có thể truy cập nhau trên mạng Wi-Fi.
- **Một số video không hiện hình.** Khả năng phản chiếu còn phụ thuộc vào quyền phát của nội dung.

[Báo lỗi](https://github.com/xnpty/mirrorgiacay/issues/new?template=bug_report.yml) · [Góp ý](https://github.com/xnpty/mirrorgiacay/issues/new?template=feedback.yml)

## Kiểm tra và giấy phép

Nếu tự biên dịch, chạy các lệnh sau từ thư mục mã nguồn để kiểm tra xử lý video, giao diện, xoay, thao tác và phục hồi kết nối bằng dữ liệu mô phỏng.

```sh
~/Applications/mirrorgiacay.app/Contents/MacOS/mirrorgiacay --diagnostics
./tools/test-native-ui.sh
```

Xem [bản quyền](COPYRIGHT), [giấy phép GPL-3.0](LICENSE), [thông báo MIT](LICENSES/MIT.txt) và [nguồn các thành phần](LICENSES/NOTICE.md).
