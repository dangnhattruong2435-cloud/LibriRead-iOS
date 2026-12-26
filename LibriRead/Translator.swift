import Foundation

enum IosTranslator {
    static let supportedLanguages: [(String, String)] = [
        ("vi", "Tiếng Việt"),
        ("en", "English"),
        ("ja", "日本語"),
        ("ko", "한국어"),
        ("zh-CN", "中文"),
        ("fr", "Français")
    ]

    static func translate(_ text: String, targetLang: String = "vi") async -> (translated: String, src: String, offline: Bool) {
        let clean = String(text.trimmingCharacters(in: .whitespacesAndNewlines).prefix(1200))
        guard !clean.isEmpty else { return ("", "auto", false) }
        guard let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) else {
            return ("Lỗi mã hóa văn bản", "auto", true)
        }

        // Primary: Google GTX
        if let url = URL(string: "https://translate.googleapis.com/translate_a/single?client=gtx&sl=auto&tl=\(targetLang)&dt=t&q=\(encoded)") {
            do {
                var req = URLRequest(url: url, timeoutInterval: 6)
                req.setValue("Mozilla/5.0", forHTTPHeaderField: "User-Agent")
                let (data, _) = try await URLSession.shared.data(for: req)
                if let root = try JSONSerialization.jsonObject(with: data) as? [Any],
                   let sentences = root.first as? [[Any]] {
                    let result = sentences.compactMap { $0.first as? String }.joined().trimmingCharacters(in: .whitespacesAndNewlines)
                    let detected = (root.count > 2 ? root[2] as? String : nil) ?? "auto"
                    if !result.isEmpty { return (result, detected, false) }
                }
            } catch {}
        }

        // Fallback: MyMemory
        let src = targetLang == "vi" ? "en" : "vi"
        if let url = URL(string: "https://api.mymemory.translated.net/get?q=\(encoded)&langpair=\(src)|\(targetLang)") {
            do {
                let (data, _) = try await URLSession.shared.data(from: url)
                if let json = try JSONSerialization.jsonObject(with: data) as? [String: Any],
                   let resp = json["responseData"] as? [String: Any],
                   let t = resp["translatedText"] as? String {
                    return (t.trimmingCharacters(in: .whitespacesAndNewlines), src, false)
                }
            } catch {}
        }

        return ("Không có kết nối mạng để dịch. Bạn vẫn có thể tự nhập nghĩa để lưu Flashcard.", "auto", true)
    }
}
