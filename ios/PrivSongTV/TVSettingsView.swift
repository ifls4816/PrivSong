import SwiftUI

/// What can be set on the right, and on the left the app with a word on the setting that has the focus, as in the
/// system's own settings. Only what does something when pressed takes the focus.
struct TVSettingsView: View {
    private enum Setting: Hashable {
        case refresh, localQuality, remoteQuality, vipSource, neteaseSignOut, cache, signOut
    }

    @Environment(AppStore.self) private var store
    @FocusState private var focused: Setting?
    @State private var confirmsSignOut = false
    @State private var confirmsClearing = false
    @State private var confirmsNeteaseSignOut = false
    @State private var cacheBytes: Int64?

    var body: some View {
        TVSettingsColumns { about } rows: { rows }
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

    // MARK: The app

    private var about: some View {
        VStack(spacing: 32) {
            Spacer(minLength: 0)
            TVAppBadge()
            VStack(spacing: 6) {
                Text([store.session?.kind.title, store.session?.username].compactMap(\.self).joined(separator: " · "))
                Text(store.session?.serverURL.absoluteString ?? "").lineLimit(1).truncationMode(.middle)
                Text(store.libraryStatus)
                if let problem = TopShelfPublisher.problem { Text(problem) }
            }
            .font(.callout)
            .foregroundStyle(.secondary)
            // As tall for every setting, so that nothing above it moves with the focus.
            Text(explanation)
                .font(.callout)
                .frame(maxWidth: .infinity, minHeight: 160, alignment: .top)
                .contentTransition(.opacity)
                .animation(.easeInOut(duration: 0.2), value: focused)
            Spacer(minLength: 0)
            Text("版本 \(Self.version)").font(.caption2).foregroundStyle(.secondary)
        }
        .multilineTextAlignment(.center)
    }

    private var explanation: String {
        switch focused {
        case .refresh: "从服务器重新读取歌曲、专辑、歌单和有声书。"
        case .localQuality: Self.localQualityNote
        case .remoteQuality: Self.remoteQualityNote
        case .vipSource: "需要会员的歌曲，资料库里有同一首时播放资料库里的文件。"
        case .neteaseSignOut: "删除本机保存的云音乐登录信息。"
        case .cache: "删除封面和资料库缓存，需要时会重新下载。播放队列、历史记录和有声书进度会保留。"
        case .signOut: "停止播放，并清除此账号在本机的队列、播放记录和缓存。"
        case nil: ""
        }
    }

    private static let localQualityNote = "服务器在家里的网络上时按此音质播放。本机不能解码的格式由服务器转码。"
    private static let remoteQualityNote = "从外面连接服务器时按此音质播放。本机不能解码的格式由服务器转码。"

    // MARK: The settings

    @ViewBuilder
    private var rows: some View {
        @Bindable var store = store
        Section {
            // Stays enabled while it runs: a row that is disabled loses the focus.
            Button(store.isLoading ? "正在刷新资料库…" : "刷新资料库") { Task { await store.refreshLibrary() } }
                .focused($focused, equals: .refresh)
            Button { confirmsClearing = true } label: {
                LabeledContent("清理缓存", value: cacheBytes.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "—")
            }
            .focused($focused, equals: .cache)
        } header: {
            header("资料库")
        }
        Section {
            quality("局域网音质", note: Self.localQualityNote, selection: $store.localNetworkOnlineQuality)
                .focused($focused, equals: .localQuality)
            quality("外网音质", note: Self.remoteQualityNote, selection: $store.wifiOnlineQuality)
                .focused($focused, equals: .remoteQuality)
        } header: {
            header("播放音质")
        }
        if store.netease.isSignedIn {
            Section {
                Toggle("VIP 歌曲用资料库音源", isOn: Bindable(store.netease).playsVIPLikesFromLibrary)
                    .focused($focused, equals: .vipSource)
                Button(role: .destructive) { confirmsNeteaseSignOut = true } label: { TVDestructiveLabel(title: "退出云音乐") }
                    .focused($focused, equals: .neteaseSignOut)
            } header: {
                header(["云音乐", store.netease.profile?.nickname].compactMap(\.self).joined(separator: " · "))
            }
        }
        Section {
            Button(role: .destructive) { confirmsSignOut = true } label: { TVDestructiveLabel(title: "断开连接") }
                .focused($focused, equals: .signOut)
        } header: {
            header("服务器")
        }
    }

    /// Smaller than the rows it stands over, where the list's own is larger. The list dims what a header has in it,
    /// so the color is one that stays as it is. The row below reaches up into it when it has the focus.
    private func header(_ title: String) -> some View {
        Text(title)
            .font(.caption.weight(.medium))
            .foregroundStyle(Color(uiColor: .secondaryLabel))
            .padding(.top, 12)
            .padding(.bottom, 16)
    }

    private func quality(_ title: String, note: String, selection: Binding<OnlinePlaybackQuality>) -> some View {
        NavigationLink { TVQualityView(title: title, note: note, selection: selection) } label: {
            LabeledContent(title, value: selection.wrappedValue.displayTitle)
        }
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

/// What the rows are about beside the rows themselves.
private struct TVSettingsColumns<About: View, Rows: View>: View {
    @ViewBuilder let about: About
    @ViewBuilder let rows: Rows

    var body: some View {
        HStack(spacing: 40) {
            about.frame(width: 680)
            // The row with the focus is wider than the list, which cuts off what goes past its own edge.
            List { rows }.safeAreaPadding(.leading, 40)
        }
    }
}

/// The qualities to choose from. A picker that opens a page shows an empty one here.
private struct TVQualityView: View {
    @Environment(\.dismiss) private var dismiss
    @FocusState private var focused: OnlinePlaybackQuality?
    let title: String
    let note: String
    @Binding var selection: OnlinePlaybackQuality

    var body: some View {
        TVSettingsColumns {
            VStack(spacing: 28) {
                Image(systemName: "waveform").font(.system(size: 120)).foregroundStyle(Color.musicRed)
                Text(title).font(.title2.bold())
                Text(note).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
            }
        } rows: {
            ForEach(OnlinePlaybackQuality.allCases) { quality in
                Button {
                    selection = quality
                    dismiss()
                } label: {
                    LabeledContent(quality.displayTitle) {
                        if quality == selection { Image(systemName: "checkmark") }
                    }
                }
                .focused($focused, equals: quality)
                .accessibilityAddTraits(quality == selection ? .isSelected : [])
            }
        }
        .defaultFocus($focused, selection)
        .toolbar(.hidden, for: .tabBar)
    }
}

/// A destructive row's title. The list gives a row with the focus a white ground, on which the system's red for dark
/// screens is a faint pink.
private struct TVDestructiveLabel: View {
    @Environment(\.isFocused) private var isFocused
    let title: String

    var body: some View {
        Text(title).foregroundStyle(isFocused ? Color(uiColor: .musicRed.resolvedColor(with: .init(userInterfaceStyle: .light))) : .musicRed)
    }
}

/// The app's mark over its name.
private struct TVAppBadge: View {
    var body: some View {
        VStack(spacing: 28) {
            Image(systemName: "music.note.house.fill")
                .font(.system(size: 150))
                .foregroundStyle(LinearGradient(colors: [.musicRed, ThemeRed.coral], startPoint: .topLeading, endPoint: .bottomTrailing))
            Text("私音").font(.largeTitle.bold())
        }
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
                TVAppBadge()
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
