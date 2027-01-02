import Foundation
import Security
import UIKit

/// 软件源解锁码本机存储：只进钥匙串，不进 sources.json、不进导出备份、不上传。
enum UnlockKeychain {
    private static let service = "com.laimao570.source.unlock"

    static func code(forSourceUrl url: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: url,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess,
              let data = item as? Data,
              let code = String(data: data, encoding: .utf8), !code.isEmpty else { return nil }
        return code
    }

    static func setCode(_ code: String?, forSourceUrl url: String) {
        let base: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: url,
        ]
        SecItemDelete(base as CFDictionary)
        guard let code, !code.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(code.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly
        SecItemAdd(add as CFDictionary, nil)
    }
}

/// 设备 UDID：解锁兑换按 UDID 绑定（LC 同款机制）。
/// 公开 API 拿不到真 UDID；先试 MobileGestalt 私有接口（侧载环境 LC 亦走此路，
/// 新系统可能返回空），拿不到就用用户在解锁页手填的 UDID，
/// 再不行退 identifierForVendor（部分源站只作设备标识时够用，绑 UDID 的源会兑换失败并如实提示）。
enum DeviceUDID {
    private static let manualKey = "manualDeviceUDID"

    static var manual: String {
        get { UserDefaults.standard.string(forKey: manualKey) ?? "" }
        set { UserDefaults.standard.set(newValue.trimmingCharacters(in: .whitespacesAndNewlines), forKey: manualKey) }
    }

    static func current() -> String {
        if !manual.isEmpty { return manual }
        if let udid = mobileGestaltUDID(), !udid.isEmpty { return udid }
        return UIDevice.current.identifierForVendor?.uuidString ?? ""
    }

    static var isRealUDID: Bool {
        !manual.isEmpty || mobileGestaltUDID() != nil
    }

    private static func mobileGestaltUDID() -> String? {
        typealias MGCopyAnswer = @convention(c) (CFString) -> CFTypeRef?
        guard let handle = dlopen("/usr/lib/libMobileGestalt.dylib", RTLD_NOW),
              let sym = dlsym(handle, "MGCopyAnswer") else { return nil }
        let fn = unsafeBitCast(sym, to: MGCopyAnswer.self)
        guard let value = fn("UniqueDeviceID" as CFString) as? String,
              value.count >= 20 else { return nil }
        return value
    }
}
