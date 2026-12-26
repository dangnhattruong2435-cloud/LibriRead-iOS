import Foundation
import Combine
import CryptoKit
import FirebaseCore
import FirebaseAuth
import FirebaseFirestore

/// Đồng bộ tiến độ đọc giữa Android & iOS qua Firebase (Auth + Firestore).
/// Dữ liệu: users/{uid}/progress/{bookKey} = { title, format, currentUnit, currentParagraph, totalUnits, updatedAt }
/// bookKey = 12 byte đầu SHA-256 của "title chuẩn hoá|FORMAT" (giống hệt nhau trên Android & iOS).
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
            let docs = (snap?.documents ?? []).compactMap { $0.data() }
            self.applySnapshot(docs)
            self.message = "Đã đồng bộ"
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
            self.applySnapshot(snapshot.documents.compactMap { $0.data() })
        }
    }

    private func stopListener() {
        listener?.remove()
        listener = nil
        listeningUid = nil
    }

    private func applySnapshot(_ docs: [[String: Any]]) {
        guard let store = store else { return }
        var remoteKeys = Set<String>()
        var applied = false

        for data in docs {
            guard let title = data["title"] as? String, !title.isEmpty else { continue }
            let format = ((data["format"] as? String) ?? "").uppercased()
            let remoteUnit = (data["currentUnit"] as? NSNumber)?.intValue ?? 0
            let remotePara = (data["currentParagraph"] as? NSNumber)?.intValue ?? 0
            let remoteTs = (data["updatedAt"] as? NSNumber)?.doubleValue ?? 0
            let key = Self.bookKey(title: title, format: format)
            remoteKeys.insert(key)

            let local = store.books.first(where: { Self.bookKey(title: $0.title, format: $0.format.rawValue) == key })
                ?? store.books.first(where: {
                    Self.normalizedTitle($0.title) == Self.normalizedTitle(title)
                        && $0.format.rawValue.uppercased() == format
                })
            guard let book = local else { continue }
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
                pushBook(book, timestamp: localTs)
            }
        }

        // Sách đã đọc trên máy này nhưng chưa có trên cloud -> đẩy lên
        for b in store.books {
            let ts = store.positionTimestamp(for: b.id)
            let key = Self.bookKey(title: b.title, format: b.format.rawValue)
            if ts > 0 && !remoteKeys.contains(key) && pushedLocalKeys.insert(key).inserted {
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
        let key = Self.bookKey(title: book.title, format: book.format.rawValue)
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
        let data: [String: Any] = [
            "title": book.title,
            "format": book.format.rawValue,
            "currentUnit": book.currentUnit,
            "currentParagraph": book.currentParagraph,
            "totalUnits": book.totalUnits,
            "updatedAt": ts,
            "device": "ios"
        ]
        Firestore.firestore().collection("users").document(uid).collection("progress")
            .document(Self.bookKey(title: book.title, format: book.format.rawValue))
            .setData(data) { err in
                if let err = err { print("CloudSync push error: \(err.localizedDescription)") }
            }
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
