import SwiftUI

struct TVSettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var confirmsSignOut = false
    @State private var confirmsClearing = false
    @State private var confirmsNeteaseSignOut = false
    @State private var cacheBytes: Int64?

    var body: some View {
        @Bindable var store = store
        List {
            Section("连接信息") {
                row("类型", store.session?.kind.title ?? "")
                row("服务器", store.session?.serverURL.absoluteString ?? "")
                row("用户", store.session?.username ?? "")
                row("资料库", store.libraryStatus)
                Button(store.isLoading ? "正在刷新资料库…" : "刷新资料库") { Task { await store.refreshLibrary() } }
                    .disabled(store.isLoading)
            }
            Section {
                Picker("局域网音质", selection: $store.localNetworkOnlineQuality) { qualities }
                Picker("外网音质", selection: $store.wifiOnlineQuality) { qualities }
            } header: {
                Text("播放音质")
            } footer: {
                Text("服务器在家里的网络上时按局域网音质播放，否则按外网音质。本机不能解码的格式由服务器转码。")
            }
            Section("云音乐") {
                if store.netease.isSignedIn {
                    row("账号", store.netease.profile?.nickname ?? "云音乐用户")
                    Toggle("VIP 歌曲用资料库音源", isOn: Bindable(store.netease).playsVIPLikesFromLibrary)
                    Button("退出云音乐", role: .destructive) { confirmsNeteaseSignOut = true }
                } else {
                    row("账号", "未登录，在「云音乐」页扫码登录")
                }
            }
            Section("存储空间") {
                Button { confirmsClearing = true } label: {
                    LabeledContent("清理缓存", value: cacheBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
                }
                .disabled(cacheBytes == nil || cacheBytes == 0)
            }
            Section {
                row("主屏幕推荐", TopShelfPublisher.status)
            } footer: {
                Text("把私音放在主屏幕最上面一排，选中它时上方会显示这些歌曲。")
            }
            Section {
                Button("断开连接", role: .destructive) { confirmsSignOut = true }
            } footer: {
                Text("私音 Apple TV \(Self.version)")
            }
        }
        // In a row of its own each, with its name; the default lines the choices up without one.
        .pickerStyle(.navigationLink)
        .task { await updateCache(clear: false) }
        .confirmationDialog("清理缓存？", isPresented: $confirmsClearing, titleVisibility: .visible) {
            Button("清理缓存", role: .destructive) { Task { await updateCache(clear: true) } }
        } message: {
            Text("封面和资料库缓存会按需重新下载。播放队列、历史记录和有声书进度会保留。")
        }
        .confirmationDialog("退出云音乐账号？", isPresented: $confirmsNeteaseSignOut, titleVisibility: .visible) {
            Button("退出登录", role: .destructive) { store.netease.signOut() }
        } message: {
            Text("会删除本机保存的云音乐登录信息。")
        }
        .confirmationDialog("断开连接？", isPresented: $confirmsSignOut, titleVisibility: .visible) {
            Button("断开连接", role: .destructive) { store.signOut() }
        } message: {
            Text("断开后会停止播放，并清除此账号的本地队列、播放记录、资料库快照和封面缓存。")
        }
    }

    private var qualities: some View {
        ForEach(OnlinePlaybackQuality.allCases) { Text($0.displayTitle).tag($0) }
    }

    /// Focusable, so the list scrolls to it.
    private func row(_ title: String, _ value: String) -> some View {
        LabeledContent(title, value: value).focusable()
    }

    private func updateCache(clear: Bool) async {
        do {
            let library = try await store.libraryCacheBytes(clear: clear)
            cacheBytes = try await ArtworkDiskCache.diskUsage(clear: clear) + library
        } catch {
            cacheBytes = nil
        }
    }

    static var version: String {
        let info = Bundle.main.infoDictionary
        return "\(info?["CFBundleShortVersionString"] as? String ?? "") (\(info?["CFBundleVersion"] as? String ?? ""))"
    }
}

struct TVSignInView: View {
    @Environment(AppStore.self) private var store
    @State private var kind = ServerKind.fnos
    @State private var server = ""
    @State private var username = ""
    @State private var password = ""

    private var isComplete: Bool { !server.isEmpty && !username.isEmpty && !password.isEmpty }

    var body: some View {
        HStack(spacing: 120) {
            VStack(spacing: 28) {
                Image(systemName: "music.note.house.fill")
                    .font(.system(size: 150))
                    .foregroundStyle(LinearGradient(colors: [.musicRed, ThemeRed.coral], startPoint: .topLeading, endPoint: .bottomTrailing))
                Text("私音").font(.largeTitle.bold())
                Text("连接自己的音乐服务器，在电视上听整个资料库。")
                    .font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
            .frame(maxWidth: 560)
            VStack(alignment: .leading, spacing: 28) {
                Picker("服务器类型", selection: $kind) {
                    ForEach(ServerKind.allCases) { Text($0.title).tag($0) }
                }
                .pickerStyle(.segmented)
                TextField("服务器，例如 \(kind.addressExample)", text: $server)
                    .keyboardType(.URL).textContentType(.URL).autocorrectionDisabled()
                TextField("用户名", text: $username).textContentType(.username).autocorrectionDisabled()
                SecureField("密码", text: $password).textContentType(.password)
                if let error = store.errorMessage {
                    Label(error, systemImage: "exclamationmark.triangle.fill").font(.callout).foregroundStyle(.red)
                }
                HStack(spacing: 28) {
                    Button(store.isLoading ? "连接中…" : "连接") {
                        Task { await store.signIn(kind: kind, server: server, username: username, password: password) }
                    }
                    .disabled(!isComplete || store.isLoading)
                    if store.isReauthenticating { Button("取消") { store.cancelReauthentication() } }
                }
                Text(kind.addressNote).font(.caption).foregroundStyle(.secondary)
            }
            .frame(maxWidth: 820)
            .focusSection()
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .onAppear(perform: fillIn)
    }

    private func fillIn() {
        if let session = store.session {
            kind = session.kind
            server = session.serverURL.absoluteString
            username = session.username
        }
        #if DEBUG
        // Typing on the TV's keyboard is slow going for a UI test.
        let environment = ProcessInfo.processInfo.environment
        if let address = environment["PRIVSONG_TEST_SERVER"] {
            kind = environment["PRIVSONG_TEST_KIND"].flatMap(ServerKind.init(rawValue:)) ?? .fnos
            server = address
            username = "demo"
            password = "demo-pass"
        }
        #endif
    }
}
