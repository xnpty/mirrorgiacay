<p align="center"><strong>Copyright © 2026 xnpty</strong></p>

<p align="center">
  <img src="mirrorgiacay/Assets.xcassets/AppIcon.appiconset/icon_128x128@2x.png" alt="" width="104">
</p>

<h1 align="center">MirrorGiaCay</h1>

<p align="center"><a href="README.md">English</a> · <strong>Tiếng Việt</strong></p>

<p align="center">
  Xem và điều khiển iPhone ngay trên Mac qua Wi-Fi hoặc USB.<br>
  <b>macOS 13+</b> · Intel <code>x86_64</code> · Apple silicon <code>arm64</code>
</p>

<p align="center">
  <strong><a href="https://github.com/xnpty/mirrorgiacay/releases/download/v2.3.4%2B23/MirrorGiaCay-2.3.4.dmg">Tải MirrorGiaCay 2.3.4 (23) cho Mac</a></strong>
  · <a href="https://github.com/xnpty/mirrorgiacay/releases/tag/v2.3.4%2B23">Thông tin bản phát hành</a>
</p>

## Giới thiệu

- **Xem video có tiếng trên Mac.** AirPlay truyền hình H.264 và âm thanh qua Wi-Fi. Trên Mac Intel, CPU giải mã video. Ứng dụng hướng tới 60 khung hình/giây với cạnh dài tối đa 1920 pixel. Tốc độ thực tế phụ thuộc vào iPhone, mạng và máy Mac.
- **Chạm và gõ.** Bấm để chạm, kéo để vuốt, giữ để nhấn lâu. Bàn phím Mac hỗ trợ nhập văn bản và soạn tiếng Việt.
- **Xoay theo iPhone.** Cửa sổ chuyển giữa chiều ngang và chiều dọc. Rê chuột lên mép trên để hiện các nút điều khiển bên ngoài hình.
- **Chỉnh độ nét.** Mở **Xem → Độ nét** để chọn mức phù hợp. Khi một khung hình lỗi, ứng dụng giữ khung hình hoàn chỉnh gần nhất trong lúc chờ dữ liệu mới.

## Cài từ DMG

1. Tải tệp **MirrorGiaCay-2.3.4.dmg** theo liên kết ở đầu trang và mở tệp.
2. Kéo **MirrorGiaCay** vào thư mục **Applications**.
3. Đóng cửa sổ cài đặt, tháo ổ đĩa ảo và mở **MirrorGiaCay** từ thư mục Ứng dụng.

Bản 2.3.4 được ký bằng chứng chỉ Apple Development và chưa được Apple công chứng. macOS có thể cảnh báo hoặc chặn khi mở tệp. Bạn có thể đối chiếu mã SHA-256 với mã trên trang phát hành trước khi cài.

Mục **MirrorGiaCay → About MirrorGiaCay** mặc định dùng tiếng Anh. Chọn **Tiếng Việt** trong cửa sổ này để đọc phần giới thiệu và mở hướng dẫn tiếng Việt. Ứng dụng sẽ ghi nhớ lựa chọn.

## Cài đặt từ mã nguồn

Máy cần bộ công cụ phát triển đầy đủ của Apple cho macOS, có `xcodebuild`, `swiftc`, cùng với `nasm`. Lần đầu biên dịch cần Internet để tải các thư viện.

```sh
git clone https://github.com/xnpty/mirrorgiacay.git
cd mirrorgiacay
./scripts/build-native.sh --install
open ~/Applications/MirrorGiaCay.app
```

Khi tự biên dịch, ứng dụng được ký cục bộ. Nếu đã có bản cài cùng mã định danh, script chuyển bản đó vào `build/Previous.noindex/` trước khi thay thế. Chạy `./scripts/build-native.sh` để chỉ biên dịch.

## Kết nối

### Wi-Fi

1. Mở khóa iPhone và kết nối hai thiết bị vào cùng mạng Wi-Fi.
2. Chọn **Bật AirPlay** hoặc nhấn **⌘5** trên Mac. Cho phép truy cập mạng cục bộ khi macOS hỏi.
3. Trên iPhone, mở **Trung tâm điều khiển → Phản chiếu màn hình** rồi chọn tên **MirrorGiaCay-…** trùng với tên hiển thị trên Mac. Nếu được hỏi, nhập mã hiện trên Mac vào iPhone.

### Thiết lập điều khiển cho từng iPhone

AirPlay truyền hình và tiếng. Chuột và bàn phím dùng một kết nối riêng đã ghép đôi. Để dùng tính năng điều khiển tích hợp, iPhone cần chạy iOS 17 trở lên, đang mở khóa và đã bật **Chế độ nhà phát triển** trong **Cài đặt → Quyền riêng tư & Bảo mật**. Khởi động lại và xác nhận nếu được yêu cầu.

1. Nếu iPhone đã ghép đôi với máy Mac này qua Wi-Fi, bạn có thể dùng luôn mà không cần cáp. Khi hình đã hiện, nhấn **⌘K** để xem bước thiết lập còn thiếu.
2. Với iPhone mới chạy iOS 27 trở lên, chọn **Ghép đôi không dây** nếu máy Mac có tùy chọn này. Chọn **+ → Ghép đôi thiết bị ở gần** rồi xác nhận trên iPhone. Nếu chưa có tùy chọn này, hãy cắm đúng iPhone qua USB một lần, mở khóa và chọn **Tin cậy**.
3. Nếu chỉ điều khiển được khi cắm cáp, giữ kết nối USB và chọn **Bật Wi-Fi** trong bảng điều khiển. Bạn cũng có thể bật **Hiển thị iPhone này khi dùng Wi-Fi** trong phần đồng bộ của iPhone đó trên Mac rồi bấm **Áp dụng**. Khi đã kết nối qua Wi-Fi, bạn có thể rút cáp.

Máy Mac có thể cần Internet để chuẩn bị công cụ nhà phát triển cho từng iPhone. Bạn vẫn xem được video trong lúc chờ hoặc có thể chọn **Chỉ xem**. Ứng dụng tự kết nối lại với đúng iPhone đã ghép đôi đang gửi hình.

### USB

Chọn **Để sau → Kết nối qua USB**, cắm cáp và mở khóa iPhone. macOS có thể yêu cầu quyền camera để nhận hình và quyền micrô để nhận âm thanh.

## Phím tắt

| Phím | Thao tác |
| --- | --- |
| ⌘1 / ⌘2 | Về màn hình chính / chuyển ứng dụng |
| ⌘3 / ⌘4 | Tìm kiếm / mở Trung tâm điều khiển |
| ⌘5 / ⌥⌘5 | Mở / dừng bộ thu AirPlay |
| ⌘K | Xem bước thiết lập khi đang kết nối, bật hoặc tắt điều khiển khi đã sẵn sàng |
| ⌘V | Dán văn bản hoặc chép vào bảng nhớ tạm của iPhone |
| ⌘T | Mở bảng soạn văn bản trên iOS dưới 27 |
| ⌘R | Kết nối lại |
| ⌘S | Lưu ảnh màn hình vào màn hình nền |

Bấm vào ô nhập trên iPhone rồi gõ bằng bàn phím Mac nếu thiết bị hỗ trợ. Bảng soạn văn bản không tự hiện khi gõ. Từ iOS 27 trở lên, mục này được ẩn. Trên các phiên bản cũ chỉ hỗ trợ sao chép, nhấn **⌘T** nếu muốn mở bảng soạn rồi nhấn **⌘Return** để chép sang iPhone. Bạn cũng có thể sao chép văn bản trên Mac và nhấn **⌘V** trong cửa sổ iPhone. Nếu máy chưa hỗ trợ gõ trực tiếp, nhấn giữ ô nhập và chọn **Dán**. Cách chuyển văn bản này thay nội dung bảng nhớ tạm của iPhone.

## Khi gặp sự cố

- **iPhone thứ hai có hình nhưng không bấm được.** Kiểm tra phiên bản **2.3.4 (23)** trong **About MirrorGiaCay**. Chỉ cắm USB cho iPhone đó, chọn **Thiết bị → Kết nối qua Wi-Fi** rồi bấm **Bật Wi-Fi**. Nếu AirPlay đang chiếu, nhấn **⌘K** để thấy nút này. Thử cuộn trang rồi rút cáp. Xem thêm [cách thiết lập Wi-Fi trên Mac](https://support.apple.com/vi-vn/102471).
- **Nhạc và hình cùng khựng.** Nếu ở gần bộ phát, hãy thử cho cả hai máy dùng chung mạng Wi-Fi 5 GHz. MirrorGiaCay đệm âm thanh riêng để nhạc vẫn phát khi dữ liệu đến trễ trong thời gian ngắn. Mạng gián đoạn lâu vẫn có thể làm nhạc ngắt.
- **Chữ nhỏ bị mờ.** Thử **Xem → Khớp điểm ảnh màn hình**. Nếu muốn nét chữ rõ hơn, chọn **Xem → Độ nét → Rất nét**.
- **Hình chậm hoặc thiếu tiếng qua Wi-Fi.** Nhấn **⌘5** và kiểm tra đúng tên bộ thu đã được chọn trên iPhone. Chế độ ảnh tương thích có thể chậm và không truyền âm thanh.
- **Mất kết nối.** Bộ thu chờ ba phút nếu iPhone ngắt phiên. Chọn lại tên bộ thu trên iPhone. Sau ba phút, nhấn **⌘5** để bật lại.
- **Không tìm thấy bộ thu.** Kiểm tra quyền **Mạng cục bộ**, quyền nhận kết nối đến và việc hai thiết bị có thể truy cập nhau trên mạng Wi-Fi.
- **Một số video không hiện hình.** Khả năng phản chiếu còn phụ thuộc vào quyền phát của nội dung.

[Báo lỗi](https://github.com/xnpty/mirrorgiacay/issues/new?template=bug_report.yml) · [Góp ý](https://github.com/xnpty/mirrorgiacay/issues/new?template=feedback.yml)

## Kiểm tra và giấy phép

Nếu tự biên dịch, chạy các lệnh sau từ thư mục mã nguồn để kiểm tra xử lý video, giao diện, xoay, thao tác và phục hồi kết nối bằng dữ liệu mô phỏng.

```sh
~/Applications/MirrorGiaCay.app/Contents/MacOS/MirrorGiaCay --diagnostics
./tools/test-native-ui.sh
```

Xem [bản quyền](COPYRIGHT), [giấy phép GPL-3.0](LICENSE), [thông báo MIT](LICENSES/MIT.txt) và [nguồn các thành phần](LICENSES/NOTICE.md).
