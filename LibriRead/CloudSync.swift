import Foundation
import Combine
import CryptoKit
import FirebaseCore
import FirebaseAuth
import FirebaseFirestore

extension Notification.Name {
    static let libriReadOpenBook = Notification.Name("libriReadOpenBook")
}

/// Đồng bộ tiến độ đọc giữa Android & iOS qua Firebase (Auth + Firestore).
/// Dữ liệu: users/{uid}/progress/{docId} = { title, format, currentUnit, currentParagraph, totalUnits, updatedAt, fileHash }
/// docId ưu tiên = 12 byte đầu SHA-256 của NỘI DUNG file sách (giống hệt nhau trên Android & iOS dù tên file khác),
/// fallback = SHA-256 của "title chuẩn hoá|FORMAT".
final class CloudSync: ObservableObject {
    @Published var configured: Bool = false
    @Published var signedIn: Bool = false
    @Published var email: String = ""
    @Published var busy: Bool = false
    @Published var lastSyncAt: Date? = nil
    @Published var message: String? = nil

    private weak var store: BookStore?
    private var listener: ListenerRegistration?
    private var listeningUid: String?
    private var pushWorkItems: [String: DispatchWorkItem] = [:]
    private var pushedLocalKeys = Set<String>()
    private var hashCache: [UUID: String] = [:]

    private let lastSyncKey = "libriread_sync_last"

    init(store: BookStore) {
        self.store = store
        let fbReady = FirebaseApp.app() != nil
        configured = fbReady
        if let ms = UserDefaults.standard.object(forKey: lastSyncKey) as? Double {
            lastSyncAt = Date(timeIntervalSince1970: ms / 1000.0)
        }
        store.onPositionSaved = { [weak self] book in
            self?.schedulePush(book)
        }
        if fbReady, let user = Auth.auth().currentUser {
            signedIn = true
            email = user.email ?? ""
            startSyncForUser(user.uid)
        }
    }

    // MARK: - Đăng nhập / Đăng ký

    func signIn(email inputEmail: String, password: String, completion: @escaping (String?) -> Void) {
        guard configured else {
            completion("Chưa cấu hình Firebase (thiếu GoogleService-Info.plist)")
            return
        }
        let cleanEmail = inputEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEmail.isEmpty, !password.isEmpty else {
            completion("Vui lòng nhập email và mật khẩu")
            return
        }
        busy = true
        message = nil
        Auth.auth().signIn(withEmail: cleanEmail, password: password) { [weak self] result, error in
            guard let self = self else { return }
            self.busy = false
            if let error = error {
                completion(Self.friendly(error))
                return
            }
            if let user = result?.user {
                self.signedIn = true
                self.email = user.email ?? cleanEmail
                self.startSyncForUser(user.uid)
            }
            completion(nil)
        }
    }

    func register(email inputEmail: String, password: String, completion: @escaping (String?) -> Void) {
        guard configured else {
            completion("Chưa cấu hình Firebase (thiếu GoogleService-Info.plist)")
            return
        }
        let cleanEmail = inputEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !cleanEmail.isEmpty, password.count >= 6 else {
            completion("Mật khẩu cần tối thiểu 6 ký tự")
            return
        }
        busy = true
        message = nil
        Auth.auth().createUser(withEmail: cleanEmail, password: password) { [weak self] result, error in
            guard let self = self else { return }
            self.busy = false
            if let error = error {
                completion(Self.friendly(error))
                return
            }
            if let user = result?.user {
                self.signedIn = true
                self.email = user.email ?? cleanEmail
                self.startSyncForUser(user.uid)
            }
            completion(nil)
        }
    }

    func signOut() {
        stopListener()
        try? Auth.auth().signOut()
        pushedLocalKeys.removeAll()
        signedIn = false
        email = ""
        busy = false
        message = "Đã đăng xuất"
    }

    func syncNow() {
        guard let uid = Auth.auth().currentUser?.uid else {
            message = "Chưa đăng nhập"
            return
        }
        busy = true
        message = nil
        Firestore.firestore().collection("users").document(uid).collection("progress").getDocuments { [weak self] snap, err in
            guard let self = self else { return }
            self.busy = false
            if let err = err {
                self.message = "Lỗi đồng bộ: \(err.localizedDescription)"
                return
            }
            let docs: [(String, [String: Any])] = (snap?.documents ?? []).compactMap { d in
                guard let data = d.data() else { return nil }
                return (d.documentID, data)
            }
            self.applySnapshot(docs)
            self.message = "Đã đồng bộ"
        }
    }

    // MARK: - Mở file chia sẻ từ app khác (Share Sheet / Open In / AirDrop)

    func importOpenedFile(_ url: URL) {
        guard let store = store else { return }
        let didAccess = url.startAccessingSecurityScopedResource()
        defer { if didAccess { url.stopAccessingSecurityScopedResource() } }

        let incomingHash = Self.computeFileHash(url)
        if !incomingHash.isEmpty,
           let existing = store.books.first(where: { fileHash(for: $0) == incomingHash }) {
            NotificationCenter.default.post(name: .libriReadOpenBook, object: existing)
            return
        }
        do {
            let book = try store.importFile(from: url)
            NotificationCenter.default.post(name: .libriReadOpenBook, object: book)
        } catch {
            message = "Không mở được file: \(error.localizedDescription)"
        }
    }

    // MARK: - Đồng bộ

    private func startSyncForUser(_ uid: String) {
        if listeningUid == uid && listener != nil { return }
        stopListener()
        listeningUid = uid
        pushedLocalKeys.removeAll()
        let col = Firestore.firestore().collection("users").document(uid).collection("progress")
        listener = col.addSnapshotListener { [weak self] snapshot, _ in
            guard let self = self, let snapshot = snapshot else { return }
            let docs: [(String, [String: Any])] = snapshot.documents.compactMap { d in
                guard let data = d.data() else { return nil }
                return (d.documentID, data)
            }
            self.applySnapshot(docs)
        }
    }

    private func stopListener() {
        listener?.remove()
        listener = nil
        listeningUid = nil
    }

    private func applySnapshot(_ docs: [(String, [String: Any])]) {
        guard let store = store else { return }
        let books = store.books
        var byHash: [String: BookItem] = [:]
        for b in books {
            let h = fileHash(for: b)
            if !h.isEmpty && byHash[h] == nil { byHash[h] = b }
        }
        var matchedIds = Set<UUID>()
        var applied = false

        for (docId, data) in docs {
            guard let title = data["title"] as? String, !title.isEmpty else { continue }
            let format = ((data["format"] as? String) ?? "").uppercased()
            let remoteUnit = (data["currentUnit"] as? NSNumber)?.intValue ?? 0
            let remotePara = (data["currentParagraph"] as? NSNumber)?.intValue ?? 0
            let remoteTs = (data["updatedAt"] as? NSNumber)?.doubleValue ?? 0
            let remoteHash = (data["fileHash"] as? String) ?? ""

            // Ưu tiên khớp theo hash nội dung file; fallback theo tên sách/định dạng
            let local = (remoteHash.isEmpty ? nil : byHash[remoteHash])
                ?? books.first(where: { Self.bookKey(title: $0.title, format: $0.format.rawValue) == Self.bookKey(title: title, format: format) })
                ?? books.first(where: {
                    Self.normalizedTitle($0.title) == Self.normalizedTitle(title)
                        && $0.format.rawValue.uppercased() == format
                })
            guard let book = local else { continue }
            matchedIds.insert(book.id)
            let localTs = store.positionTimestamp(for: book.id)
            if remoteTs > localTs + 1 {
                store.applyRemotePosition(
                    bookId: book.id,
                    unit: remoteUnit,
                    paragraph: remotePara,
                    updatedAt: Date(timeIntervalSince1970: remoteTs / 1000.0)
                )
                applied = true
            } else if remoteTs < localTs - 1 {
                if pushedLocalKeys.insert(docId).inserted {
                    pushBook(book, timestamp: localTs)
                }
            }
        }

        // Sách đã đọc trên máy này nhưng chưa có trên cloud -> đẩy lên
        for b in books {
            let ts = store.positionTimestamp(for: b.id)
            if ts > 0 && !matchedIds.contains(b.id) && pushedLocalKeys.insert(docId(for: b)).inserted {
                pushBook(b, timestamp: ts)
            }
        }

        if applied || !docs.isEmpty {
            let now = Date()
            UserDefaults.standard.set(now.timeIntervalSince1970 * 1000, forKey: lastSyncKey)
            lastSyncAt = now
        }
    }

    private func schedulePush(_ book: BookItem) {
        guard signedIn else { return }
        let key = book.id.uuidString
        pushWorkItems[key]?.cancel()
        let work = DispatchWorkItem { [weak self] in
            guard let self = self, let store = self.store else { return }
            let fresh = store.books.first(where: { $0.id == book.id }) ?? book
            self.pushBook(fresh)
        }
        pushWorkItems[key] = work
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5, execute: work)
    }

    private func pushBook(_ book: BookItem, timestamp: Double? = nil) {
        guard let uid = Auth.auth().currentUser?.uid else { return }
        let ts = timestamp ?? Date().timeIntervalSince1970 * 1000
        let hash = fileHash(for: book)
        let id = hash.isEmpty ? Self.bookKey(title: book.title, format: book.format.rawValue) : hash
        let data: [String: Any] = [
            "title": book.title,
            "format": book.format.rawValue,
            "currentUnit": book.currentUnit,
            "currentParagraph": book.currentParagraph,
            "totalUnits": book.totalUnits,
            "updatedAt": ts,
            "device": "ios",
            "fileHash": hash
        ]
        Firestore.firestore().collection("users").document(uid).collection("progress")
            .document(id)
            .setData(data) { err in
                if let err = err { print("CloudSync push error: \(err.localizedDescription)") }
            }
    }

    // MARK: - Hash nội dung file sách

    private func docId(for book: BookItem) -> String {
        let h = fileHash(for: book)
        return h.isEmpty ? Self.bookKey(title: book.title, format: book.format.rawValue) : h
    }

    private func fileHash(for book: BookItem) -> String {
        if let cached = hashCache[book.id] { return cached }
        let key = "libriread_hash_\(book.id.uuidString)"
        if let saved = UserDefaults.standard.string(forKey: key), !saved.isEmpty {
            hashCache[book.id] = saved
            return saved
        }
        guard let store = store else { return "" }
        let h = Self.computeFileHash(store.fileURL(for: book))
        if !h.isEmpty {
            hashCache[book.id] = h
            UserDefaults.standard.set(h, forKey: key)
        }
        return h
    }

    /// 12 byte đầu SHA-256 (hex) của nội dung file — giống hệt nhau trên Android & iOS.
    static func computeFileHash(_ url: URL) -> String {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return "" }
        defer { try? handle.close() }
        var hasher = SHA256()
        while true {
            guard let chunk = try? handle.read(upToCount: 1 << 20), let data = chunk, !data.isEmpty else { break }
            hasher.update(data: data)
        }
        let digest = hasher.finalize()
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }

    private static func friendly(_ error: Error) -> String {
        let ns = error as NSError
        switch ns.code {
        case 17009, 17004: return "Email hoặc mật khẩu không đúng"
        case 17008: return "Email không hợp lệ"
        case 17011: return "Tài khoản này chưa tồn tại. Hãy bấm Tạo tài khoản."
        case 17007: return "Email đã được đăng ký. Hãy bấm Đăng nhập."
        case 17026: return "Mật khẩu quá yếu (tối thiểu 6 ký tự)"
        case 17020: return "Không có mạng. Kiểm tra kết nối rồi thử lại."
        default: return error.localizedDescription
        }
    }

    // MARK: - Khoá sách dùng chung Android/iOS

    static func normalizedTitle(_ title: String) -> String {
        let lowered = title.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        return lowered.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    static func bookKey(title: String, format: String) -> String {
        let raw = normalizedTitle(title) + "|" + format.trimmingCharacters(in: .whitespacesAndNewlines).uppercased()
        let digest = SHA256.hash(data: Data(raw.utf8))
        return digest.prefix(12).map { String(format: "%02x", $0) }.joined()
    }
}
