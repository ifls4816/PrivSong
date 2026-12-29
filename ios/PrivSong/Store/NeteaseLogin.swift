import CoreImage
import CoreImage.CIFilterBuiltins
import Observation
import UIKit

/// Signing in to NetEase with a QR code, for the account page on iOS and the 云音乐 tab on Apple TV:
/// a fresh code, then a check every two seconds until it's confirmed or runs out.
@MainActor
@Observable
final class NeteaseLogin {
    private(set) var code: NeteaseStore.LoginQRCode?
    private(set) var image: UIImage?
    private(set) var status: NeteaseStore.LoginStatus?
    private(set) var errorMessage: String?
    /// A check failed on the network; polling continues with the same QR code.
    private(set) var connectionNote: String?
    @ObservationIgnored private var isChecking = false

    /// Nothing more comes of the code showing.
    var needsNewCode: Bool { status == .expired || errorMessage != nil }

    var statusText: String {
        if let errorMessage {
            return errorMessage
        }
        switch status {
        case .waitingForScan, nil:
            return code == nil ? "正在生成二维码" : "等待扫码"
        case .waitingForConfirmation(let nickname):
            if let nickname, !nickname.isEmpty {
                return "\(nickname) 已扫码，请在云音乐中确认登录"
            }
            return "已扫码，请在云音乐中确认登录"
        case .expired:
            return "二维码已过期，请刷新"
        case .signedIn:
            return "登录成功"
        }
    }

    /// Shows a fresh QR code and polls it until it's confirmed, expires, or the page closes.
    func run(in store: NeteaseStore) async {
        code = nil
        image = nil
        status = nil
        errorMessage = nil
        connectionNote = nil
        do {
            let code = try await store.createLoginQRCode()
            self.code = code
            image = Self.image(for: code.url)
            status = .waitingForScan
            while !Task.isCancelled {
                try await Task.sleep(for: .seconds(2))
                if try await check(code, in: store) {
                    return
                }
            }
        } catch is CancellationError {
            return
        } catch {
            guard !Task.isCancelled else { return }
            errorMessage = NeteaseStore.message(for: error)
        }
    }

    /// Checks right away instead of waiting for the next poll, which may also have been cut off
    /// while the app was suspended.
    func checkNow(in store: NeteaseStore) async {
        guard let code, !needsNewCode else { return }
        _ = try? await check(code, in: store)
    }

    /// One status check. Returns true once polling can stop (signed in or expired).
    ///
    /// Network errors don't end the login: iOS suspends this app while the user scans in the
    /// NetEase app, which cuts off the request in flight, and the QR code stays valid meanwhile.
    private func check(_ code: NeteaseStore.LoginQRCode, in store: NeteaseStore) async throws -> Bool {
        // The check made on returning to the app may already have signed in.
        guard !store.isSignedIn else { return true }
        guard !isChecking else { return false }
        isChecking = true
        defer { isChecking = false }
        do {
            let status = try await store.checkLoginQRCode(code)
            guard code == self.code else { return true }
            connectionNote = nil
            self.status = status
            return status == .expired || status == .signedIn
        } catch let error as URLError {
            guard code == self.code, error.code != .cancelled else { return false }
            connectionNote = "网络连接中断，正在重试…"
            return false
        }
    }

    private static func image(for url: URL) -> UIImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(url.absoluteString.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage?.transformed(by: CGAffineTransform(scaleX: 12, y: 12)),
              let cgImage = CIContext().createCGImage(output, from: output.extent) else { return nil }
        return UIImage(cgImage: cgImage)
    }
}
