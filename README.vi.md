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
  <strong><a href="https://github.com/xnpty/mirrorgiacay/releases/download/v3.7/MirrorGiaCay-3.7.dmg">Tải MirrorGiaCay 3.7 (25) cho Mac</a></strong>
  · <a href="https://github.com/xnpty/mirrorgiacay/releases/tag/v3.7">Thông tin bản phát hành</a>
</p>

## Giới thiệu

- **Xem video có tiếng trên Mac.** AirPlay truyền hình H.264 và âm thanh qua Wi-Fi. Trên Mac Intel, CPU giải mã video. Ứng dụng hướng tới 60 khung hình/giây với cạnh dài tối đa 1920 pixel. Tốc độ thực tế phụ thuộc vào iPhone, mạng và máy Mac.
- **Chạm và gõ.** Bấm để chạm, kéo để vuốt, giữ để nhấn lâu. Bàn phím Mac hỗ trợ nhập văn bản và soạn tiếng Việt.
- **Xoay theo iPhone.** Cửa sổ chuyển giữa chiều ngang và chiều dọc. Rê chuột lên mép trên để hiện các nút điều khiển bên ngoài hình.
- **Chỉnh độ nét.** Mở **Xem → Độ nét** để chọn mức phù hợp. Khi một khung hình lỗi, ứng dụng giữ khung hình hoàn chỉnh gần nhất trong lúc chờ dữ liệu mới.

## Cài từ DMG

1. Tải tệp **MirrorGiaCay-3.7.dmg** theo liên kết ở đầu trang và mở tệp.
2. Thoát **MirrorGiaCay** nếu ứng dụng đang chạy. Kéo bản mới vào thư mục **Applications** và chọn **Thay thế** nếu được hỏi.
3. Đóng cửa sổ cài đặt, tháo ổ đĩa ảo và mở **MirrorGiaCay** từ thư mục Ứng dụng.

Bản 3.7 (25) được ký bằng chứng chỉ Apple Development và chưa được Apple công chứng. macOS có thể cảnh báo hoặc chặn khi mở tệp. Bạn có thể đối chiếu mã SHA-256 với mã trên trang phát hành trước khi cài.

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

### Điều khiển không dây

**Lần đầu dùng trên máy Mac này, hãy cắm từng iPhone qua USB một lần để thiết lập điều khiển không dây.** Nếu chỉ xem hình và nghe tiếng qua AirPlay, bạn có thể bỏ qua bước USB.

1. Chỉ cắm iPhone bạn muốn điều khiển, mở khóa và chọn **Tin cậy** nếu được hỏi. Xác nhận trên Mac nếu có yêu cầu.
2. Trong MirrorGiaCay, chọn **Thiết bị → Kết nối qua Wi-Fi**. Nếu đang phản chiếu, nhấn **⌘K** để mở bảng điều khiển. Bấm **Bật Wi-Fi** nếu được hỏi. Bạn cũng có thể bật **Hiển thị iPhone này khi dùng Wi-Fi** trong phần đồng bộ của iPhone đó trên Mac rồi bấm **Áp dụng**.
3. Giữ iPhone mở khóa và cắm cáp. Nếu MirrorGiaCay gửi công cụ nhà phát triển, hãy chờ iPhone xác nhận sau khi tiến độ đạt 100%. Thử cuộn từ Mac trước khi rút cáp.

**Từ lần sau**, chỉ cần mở khóa iPhone đã ghép đôi và dùng chung mạng Wi-Fi với Mac để điều khiển không dây. Khi đổi iPhone hoặc Mac, hãy thiết lập lại cho cặp thiết bị mới.

Để dùng tính năng điều khiển tích hợp, iPhone cần chạy iOS 17 trở lên và bật **Cài đặt → Quyền riêng tư & Bảo mật → Chế độ nhà phát triển**. Khởi động lại và xác nhận nếu được yêu cầu. Nếu Mac có tùy chọn **Ghép đôi không dây** cho iOS 27 trở lên, bạn cũng có thể chọn **+ → Ghép đôi thiết bị ở gần** rồi xác nhận trên iPhone.

Máy Mac có thể cần Internet để chuẩn bị công cụ nhà phát triển cho từng iPhone. Bạn vẫn xem được video trong lúc chờ hoặc có thể chọn **Chỉ xem**. Ứng dụng tự kết nối lại với đúng iPhone đã ghép đôi đang gửi hình.

### USB

Chọn **Để sau → Kết nối qua USB**, cắm cáp và mở khóa iPhone. macOS có thể yêu cầu quyền camera để nhận hình và quyền micrô để nhận âm thanh.

Khi dữ liệu màu qua USB bị lỗi, MirrorGiaCay giữ khung hình tốt gần nhất. Nếu nhiều khung hình liên tiếp bị lỗi hoặc bị mất, ứng dụng sẽ mở lại riêng luồng hình, giữ kết nối âm thanh và điều khiển. Nếu hình vẫn đứng, nhấn **⌘R** để kết nối lại.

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

- **iPhone thứ hai có hình nhưng không bấm được.** Mỗi iPhone cần [thiết lập điều khiển không dây](#điều-khiển-không-dây) riêng. Cắm USB cho iPhone đó, nhấn **⌘K** khi đang phản chiếu rồi bấm **Bật Wi-Fi** nếu được hỏi. Xem thêm [cách thiết lập Wi-Fi trên Mac](https://support.apple.com/vi-vn/102471).
- **Video báo lỗi phát.** Bật [Phản chiếu màn hình trong Trung tâm điều khiển](https://support.apple.com/vi-vn/102661) trên iPhone rồi mở video. MirrorGiaCay nhận hình và tiếng từ màn hình iPhone. Nút AirPlay trong trình phát có thể yêu cầu Mac phát video trực tiếp, chế độ mà MirrorGiaCay chưa hỗ trợ.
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
