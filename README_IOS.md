# LibriRead cho iOS (SwiftUI)

Mã nguồn iOS gốc được tạo sẵn tương đương với bản Android **LibriRead**.

> Lưu ý: Windows không có Xcode/macOS nên không thể biên dịch trực tiếp file `.ipa` tại máy này. Bạn cần mở dự án này trên **macOS (Xcode 15+)** hoặc chạy build qua **GitHub Actions (macOS runner)**.

## Tính năng đã chuyển sẵn sang SwiftUI
- **Thư viện sách** (`LibraryView`): nhập nhiều file (`PDF`, `EPUB`, `TXT`, `MD`, `HTML`), tìm kiếm, yêu thích, thanh tiến độ.
- **Trình đọc ReadEra** (`ReaderView`):
  - **Cuộn dọc liên mạch** nối toàn bộ các chương & tự cập nhật tên chương trên thanh tiêu đề.
  - **Lật ngang (`TabView(.page)`)** vuốt trái/phải chuyển chương mượt.
  - Tự động lưu vị trí đọc (`BookStore` + `UserDefaults`).
  - 5 chủ đề màu (`Ngày`, `Sepia`, `E-ink`, `Đêm`, `Console`), font `Serif`/`Sans`.
- **Đọc thành tiếng nền khi tắt màn hình** (`TtsManager`):
  - Dùng `AVSpeechSynthesizer` + `AVAudioSession (.playback)` + điều khiển màn hình khóa (`MPNowPlayingInfoCenter` / `MPRemoteCommandCenter`).
  - Có **Chế độ màn hình đen** tiết kiệm pin và chọn giọng Tiếng Việt (`vi-VN`).

## Cách build & cài lên iPhone
1. Mở **Xcode** trên Mac → **Create a new Xcode Project** → chọn **iOS → App (SwiftUI)**, đặt tên `LibriRead`.
2. Kéo toàn bộ các file `.swift` trong thư mục `LibriRead/` vào project mới tạo (ghi đè `ContentView.swift` / `LibriReadApp.swift`).
3. Vào **Signing & Capabilities** → bật **Background Modes** → tích chọn **Audio, AirPlay, and Picture in Picture**.
4. Chọn **Apple ID** của bạn trong **Team**, cắm iPhone và bấm **Run (▶)**.
