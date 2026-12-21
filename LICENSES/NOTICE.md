**Copyright © 2026 xnpty**

# MirrorGiaCay

Bản quyền trên áp dụng cho phần bổ sung và sửa đổi của xnpty trong MirrorGiaCay, ngày 20 và 21 tháng 12 năm 2026. Các thay đổi gồm khung cửa sổ, điều khiển, bàn phím, bộ thu hình và âm thanh, xử lý video trên Intel, công cụ biên dịch và kiểm thử.

- Phần mã nền mang bản quyền © 2026 az-13. Xem [toàn văn giấy phép MIT](MIT.txt).
- Phần tích hợp bộ thu và các bản vá trong `Receiver/` sử dụng [GPL phiên bản 3](../LICENSE). Mã nguồn bộ thu do erniu96 và các tác giả đóng góp được tải từ [bản nguồn cố định](https://api.github.com/repositories/1403346765/tarball/e17abf58a18a1c58daefabedc025aedeb4e0ee1f) khi biên dịch. Các thông báo bản quyền và điều khoản của bộ thu nằm trong `build/Receiver.noindex/Source/ThirdParty/` sau khi tải.
- Bộ giải mã trên Intel sử dụng `libavcodec` và `libavutil` theo LGPL 2.1 hoặc mới hơn. Xem [mã nguồn 6.1.6](https://ffmpeg.org/releases/ffmpeg-6.1.6.tar.xz) và [cấu hình biên dịch](../scripts/build-h264.sh).
- Bộ thu liên kết động với `libcrypto.3.dylib` theo Apache 2.0. Có thể chỉ định thư mục tiêu đề và thư viện hỗ trợ cả hai kiến trúc qua `MIRRORGIACAY_OPENSSL_HEADERS` và `MIRRORGIACAY_LIBCRYPTO`. Nếu không tìm thấy bản phù hợp, script sử dụng bộ công cụ biên dịch đi kèm mã nguồn bộ thu.

Gói mã nguồn trên trang phát hành có kèm ba tệp nén chứa mã nguồn thư viện trong `build/Receiver.noindex/`. Các thông báo giấy phép đi kèm bản biên dịch nằm trong `MirrorGiaCay.app/Contents/Resources/Licenses/`.
