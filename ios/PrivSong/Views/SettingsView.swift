import SwiftUI

private struct CacheSettingsRow: View {
    @Environment(AppStore.self) private var store
    @State private var bytes: Int64?
    @State private var confirming = false
    @State private var busy = false
    @State private var failed = false

    private var size: String {
        guard let bytes else { return busy ? "计算中…" : "—" }
        if bytes == 0 { return "0 KB" }
        return ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file)
    }

    var body: some View {
        Button { confirming = true } label: {
            SettingsValueRow(
                title: "清理缓存",
                value: busy && bytes != nil ? "清理中…" : size,
                icon: "trash.fill",
                tint: .gray
            )
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(busy || bytes == 0)
        .task { await update(clear: false) }
        .confirmationDialog("清理缓存？", isPresented: $confirming, titleVisibility: .visible) {
            Button("清理缓存", role: .destructive) {
                Task { await update(clear: true) }
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("封面和资料库缓存会按需重新下载。播放队列、历史记录和有声书进度会保留。")
        }
        .alert("无法清理缓存", isPresented: $failed) {
            Button("好", role: .cancel) {}
        } message: {
            Text("请稍后重试。")
        }
    }

    private func update(clear: Bool) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        do {
            let library = try await store.libraryCacheBytes(clear: clear)
            let covers = try await ArtworkDiskCache.diskUsage(clear: clear)
            bytes = library + covers
        } catch {
            bytes = nil
            failed = clear
        }
    }
}

/// Shown in a sheet from the gear on the 主页 navigation bar; `SheetPage` draws its title.
struct SettingsView: View {
    @Environment(AppStore.self) private var store

    var body: some View {
        Form {
            Section("资料库") {
                libraryRows
                CacheSettingsRow().id(store.session?.account.id)
            }

            Section("播放与启动") {
                playbackRows
            }

            Section("云音乐") {
                NavigationLink {
                    NeteaseAccountView()
                        .navigationTitle("云音乐")
                        .toolbarTitleDisplayMode(.inline)
                } label: {
                    SettingsValueRow(
                        title: "云音乐账号",
                        value: neteaseAccountSummary,
                        icon: "music.note.square.stack.fill",
                        tint: ThemeRed.netease
                    )
                }
            }
        }
        .formStyle(.grouped)
    }

    private var libraryRows: some View {
        Group {
            NavigationLink {
                EditLibrarySettingsView()
            } label: {
                SettingsValueRow(
                    title: "编辑资料库",
                    value: librarySummary,
                    icon: "music.note.list",
                    tint: .blue
                )
            }

            if store.hasFolders {
                NavigationLink {
                    MusicFolderLibraryView()
                } label: {
                    SettingsValueRow(
                        title: "文件夹",
                        value: "按目录浏览",
                        icon: "folder.fill",
                        tint: .indigo
                    )
                }
            }

            Button {
                Task { await store.refreshLibrary() }
            } label: {
                SettingsActionRow(title: "刷新资料库", icon: "arrow.clockwise", tint: .musicRed, showsProgress: store.isLoading)
            }
            .buttonStyle(.plain)
            .disabled(store.session == nil || store.isLoading)
        }
    }

    private var neteaseAccountSummary: String {
        guard store.netease.isSignedIn else { return "未登录" }
        return store.netease.profile?.nickname ?? "已登录"
    }

    private var librarySummary: String {
        store.songs.isEmpty ? "暂无歌曲" : "\(store.songs.count) 首歌曲"
    }

    private var playbackRows: some View {
        Group {
            NavigationLink {
                PlaybackQualitySettingsView()
            } label: {
                SettingsValueRow(
                    title: "播放音质",
                    value: store.playbackQualitySummary,
                    icon: "dot.radiowaves.left.and.right",
                    tint: .musicRed
                )
            }

            Picker(selection: Bindable(store).startPage) {
                ForEach(StartPage.allCases) { page in
                    Text(page.title).tag(page)
                }
            } label: {
                HStack(spacing: 12) {
                    SettingsIcon(icon: "house", tint: .blue)
                    Text("自定义首页")
                }
            }
            .pickerStyle(.menu)

            SettingsToggleRow(
                title: "播放页屏幕常亮",
                icon: "sun.max",
                tint: .orange,
                isOn: Bindable(store).keepsScreenAwakeOnPlayerPage
            )
        }
    }
}

private struct EditLibrarySettingsView: View {
    @Environment(AppStore.self) private var store
    @State private var form = ConnectionForm()
    @State private var isSignOutConfirmationPresented = false
    @FocusState private var focusedField: ConnectionField?

    private var canSubmitConnectionChanges: Bool {
        form.isComplete && !store.isLoading
    }

    var body: some View {
        Form {
            Section {
                ServerKindPicker(selection: $form.kind)

                TextField("服务器", text: $form.server)
                    .textInputAutocapitalization(.never)
                    .keyboardType(.URL)
                    .textContentType(.URL)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focusedField, equals: .server)
                    .onSubmit { submit(from: .server) }

                TextField("用户", text: $form.username)
                    .textInputAutocapitalization(.never)
                    .textContentType(.username)
                    .autocorrectionDisabled()
                    .submitLabel(.next)
                    .focused($focusedField, equals: .username)
                    .onSubmit { submit(from: .username) }

                SecureField("密码", text: $form.password)
                    .textContentType(.password)
                    .submitLabel(.go)
                    .focused($focusedField, equals: .password)
                    .onSubmit { submit(from: .password) }
            } header: {
                Text("连接信息")
            } footer: {
                Text("修改连接信息需要重新输入密码并重新连接。")
                Text(form.kind.addressNote)
            }

            Section {
                Button {
                    saveConnection()
                } label: {
                    HStack {
                        Spacer()
                        if store.isLoading {
                            ProgressView()
                        } else {
                            Text("保存并重新连接")
                                .fontWeight(.semibold)
                        }
                        Spacer()
                    }
                }
                .disabled(!canSubmitConnectionChanges)
            }

            if let errorMessage = store.errorMessage {
                Section {
                    Text(errorMessage)
                        .foregroundStyle(.red)
                }
            }

            Section("当前资料库") {
                SettingsInfoRow(title: "歌曲", value: "\(store.songs.count) 首")
                SettingsInfoRow(title: "专辑", value: "\(store.albums.count) 张")
                SettingsInfoRow(title: "艺术家", value: "\(store.artists.count) 位")
                SettingsInfoRow(title: "状态", value: store.libraryStatus)
            }

            Section {
                Button(role: .destructive) {
                    isSignOutConfirmationPresented = true
                } label: {
                    HStack {
                        Spacer()
                        Text("断开连接")
                            .fontWeight(.semibold)
                        Spacer()
                    }
                }
                .disabled(store.session == nil)
                .confirmationDialog("断开连接？", isPresented: $isSignOutConfirmationPresented, titleVisibility: .visible) {
                    Button("断开连接", role: .destructive) {
                        store.signOut()
                        form.password = ""
                    }

                    Button("取消", role: .cancel) {}
                } message: {
                    Text("断开后会停止播放，并清除此账号的本地队列、播放记录、资料库快照和封面缓存。")
                }
            }
        }
        .formStyle(.grouped)
        .navigationTitle("编辑资料库")
        .toolbarTitleDisplayMode(.inline)
        .onAppear(perform: loadConnectionFields)
        .onChange(of: store.session) { _, _ in
            loadConnectionFields()
        }
    }

    /// Return moves to the next field; on 密码 it saves once the form is complete.
    private func submit(from field: ConnectionField) {
        form.submit(from: field, focusedField: $focusedField, canSubmit: canSubmitConnectionChanges) {
            saveConnection()
        }
    }

    private func saveConnection() {
        focusedField = nil
        Task {
            await form.connect(using: store)
            if store.errorMessage == nil {
                form.password = ""
            }
        }
    }

    private func loadConnectionFields() {
        guard let session = store.session else {
            form.server = ""
            form.username = ""
            return
        }
        form.kind = session.kind
        form.server = session.serverURL.absoluteString
        form.username = session.username
    }
}

private struct PlaybackQualitySettingsView: View {
    @Environment(AppStore.self) private var store

    /// Through the store, which this sheet always has; the player is observable, so its network
    /// state still updates the page.
    private var networkKind: PlaybackNetworkKind {
        store.player?.networkKind ?? .wifi
    }

    private var isDetecting: Bool {
        store.player?.isDetectingLocalServer ?? false
    }

    var body: some View {
        Form {
            Section {
                HStack(spacing: 12) {
                    SettingsIcon(icon: networkIcon, tint: networkTint)
                    Text("当前网络")
                    Spacer(minLength: 8)
                    if isDetecting {
                        ProgressView()
                            .controlSize(.small)
                    } else {
                        Text(networkDescription)
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .truncationMode(.middle)
                    }
                }
                .accessibilityElement(children: .combine)

                Button("重新检测") {
                    store.player?.detectLocalServer()
                }
                .disabled(isDetecting || networkKind == .cellular)
            } footer: {
                Text("连上 Wi-Fi 时，私音会试着连接服务器的局域网地址。连得上就算在局域网内，歌曲直接从局域网地址播放；连不上就按外网 Wi-Fi 播放。")
            }

            Section {
                PlaybackQualityMenuRow(
                    title: "局域网音质",
                    icon: "house.fill",
                    tint: .green,
                    selection: Bindable(store).localNetworkOnlineQuality
                )

                PlaybackQualityMenuRow(
                    title: "外网 Wi-Fi 音质",
                    icon: "wifi",
                    tint: .blue,
                    selection: Bindable(store).wifiOnlineQuality
                )

                PlaybackQualityMenuRow(
                    title: "移动网络音质",
                    icon: "antenna.radiowaves.left.and.right",
                    tint: .orange,
                    selection: Bindable(store).cellularOnlineQuality
                )
            }
        }
        .formStyle(.grouped)
        .navigationTitle("播放音质")
        .toolbarTitleDisplayMode(.inline)
        .sensoryFeedback(.selection, trigger: store.playbackQualityPreferences)
    }

    private var networkDescription: String {
        switch networkKind {
        case .localNetwork:
            if let url = store.player?.localServerURL, let host = url.host() {
                let port = url.port.map { ":\($0)" } ?? ""
                return "局域网（\(host)\(port)）"
            }
            return "局域网"
        case .wifi:
            return "外网 Wi-Fi"
        case .cellular:
            return "移动网络"
        }
    }

    private var networkIcon: String {
        switch networkKind {
        case .localNetwork:
            return "house.fill"
        case .wifi:
            return "wifi"
        case .cellular:
            return "antenna.radiowaves.left.and.right"
        }
    }

    private var networkTint: Color {
        switch networkKind {
        case .localNetwork:
            return .green
        case .wifi:
            return .blue
        case .cellular:
            return .orange
        }
    }
}

private struct PlaybackQualityMenuRow: View {
    let title: String
    let icon: String
    let tint: Color
    @Binding var selection: OnlinePlaybackQuality

    var body: some View {
        // System menu picker: matches the iOS 26 look and follows the app tint.
        Picker(selection: $selection) {
            ForEach(OnlinePlaybackQuality.allCases) { quality in
                Text(quality.displayTitle).tag(quality)
            }
        } label: {
            HStack(spacing: 12) {
                SettingsIcon(icon: icon, tint: tint)
                Text(title)
            }
        }
        .pickerStyle(.menu)
    }
}

private struct SettingsInfoRow: View {
    let title: String
    let value: String

    var body: some View {
        HStack {
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct SettingsValueRow: View {
    let title: String
    let value: String
    let icon: String
    let tint: Color

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(icon: icon, tint: tint)
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 12)
            Text(value)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .truncationMode(.middle)
        }
    }
}

private struct SettingsActionRow: View {
    let title: String
    let icon: String
    let tint: Color
    var showsProgress = false

    var body: some View {
        HStack(spacing: 12) {
            SettingsIcon(icon: icon, tint: tint)
            Text(title)
                .foregroundStyle(.primary)
            Spacer(minLength: 8)
            if showsProgress {
                ProgressView()
                    .controlSize(.small)
            }
        }
        .contentShape(Rectangle())
    }
}

private struct SettingsToggleRow: View {
    let title: String
    let icon: String
    let tint: Color
    @Binding var isOn: Bool

    var body: some View {
        Toggle(isOn: $isOn) {
            HStack(spacing: 12) {
                SettingsIcon(icon: icon, tint: tint)
                Text(title)
                    .foregroundStyle(.primary)
            }
        }
        .toggleStyle(.switch)
        .tint(.musicRed)
    }
}

private struct SettingsIcon: View {
    let icon: String
    let tint: Color

    var body: some View {
        // Fixed-size icon tile, like the system Settings app; decorative for VoiceOver.
        Image(systemName: icon)
            .font(.system(size: 16, weight: .semibold))
            .foregroundStyle(.white)
            .frame(width: 30, height: 30)
            .background(tint, in: RoundedRectangle(cornerRadius: CornerRadius.iconTile(30), style: .continuous))
            .accessibilityHidden(true)
    }
}

struct SignInView: View {
    @Environment(AppStore.self) private var store
    @State private var form = ConnectionForm()
    @FocusState private var focusedField: ConnectionField?

    private var canConnect: Bool {
        form.isComplete && !store.isLoading
    }

    var body: some View {
        NavigationStack {
            ZStack {
                SignInBackground()

                ScrollView {
                    VStack(spacing: 24) {
                        SignInHeader()

                        ServerKindPicker(selection: $form.kind)

                        VStack(spacing: 0) {
                            SignInInputRow(
                                title: "服务器",
                                placeholder: form.kind.addressExample,
                                icon: "server.rack",
                                tint: .blue,
                                kind: .server,
                                text: $form.server,
                                focusedField: $focusedField
                            )
                            .onSubmit { submit(from: .server) }

                            Divider()
                                .padding(.leading, 68)

                            SignInInputRow(
                                title: "用户",
                                placeholder: "\(form.kind.title)用户名",
                                icon: "person.fill",
                                tint: .musicRed,
                                kind: .username,
                                text: $form.username,
                                focusedField: $focusedField
                            )
                            .onSubmit { submit(from: .username) }

                            Divider()
                                .padding(.leading, 68)

                            SignInInputRow(
                                title: "密码",
                                placeholder: "\(form.kind.title)密码",
                                icon: "lock.fill",
                                tint: .orange,
                                kind: .password,
                                text: $form.password,
                                focusedField: $focusedField
                            )
                            .onSubmit { submit(from: .password) }
                        }
                        .background(Color.musicCardBackground, in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))

                        if let error = store.errorMessage {
                            HStack(alignment: .top, spacing: 10) {
                                Image(systemName: "exclamationmark.triangle.fill")
                                    .font(.subheadline.weight(.semibold))
                                Text(error)
                                    .font(.subheadline)
                                    .fixedSize(horizontal: false, vertical: true)
                            }
                            .foregroundStyle(.red)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(14)
                            .background(Color.red.opacity(0.10), in: RoundedRectangle(cornerRadius: CornerRadius.card, style: .continuous))
                        }

                        Button {
                            connect()
                        } label: {
                            HStack(spacing: 10) {
                                if store.isLoading {
                                    ProgressView()
                                }

                                Text(store.isLoading ? "连接中..." : "连接")
                                    .font(.headline)
                            }
                            .frame(maxWidth: .infinity)
                        }
                        .buttonStyle(.glassProminent)
                        .controlSize(.large)
                        .disabled(!canConnect)

                        // Signing in again for an expired session can wait: the cached library
                        // stays browsable meanwhile.
                        if store.isReauthenticating {
                            Button("取消") {
                                store.cancelReauthentication()
                            }
                            .controlSize(.large)
                            .disabled(store.isLoading)
                        }

                        HStack(alignment: .top, spacing: 10) {
                            Image(systemName: "lock.shield.fill")
                                .font(.footnote.weight(.semibold))
                                .foregroundStyle(Color.musicRed)

                            VStack(alignment: .leading, spacing: 4) {
                                Text("支持局域网地址或 HTTPS 域名")
                                    .font(.footnote.weight(.semibold))
                                    .foregroundStyle(.primary)
                                Text(form.kind.addressNote)
                                    .font(.footnote)
                                    .foregroundStyle(.secondary)
                            }
                        }
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.horizontal, 4)
                    }
                    .padding(.horizontal, 24)
                    .padding(.top, 34)
                    .padding(.bottom, 40)
                }
                .scrollDismissesKeyboard(.interactively)
            }
            .navigationTitle("连接音乐服务器")
            .toolbarTitleDisplayMode(.inline)
            .toolbar(.hidden, for: .navigationBar)
        }
        .onAppear {
            // Signing in again (「重新登录」): the account's server and user are filled in, so
            // only the password is asked for.
            guard let session = store.session, form.server.isEmpty, form.username.isEmpty else { return }
            form.kind = session.kind
            form.server = session.serverURL.absoluteString
            form.username = session.username
            focusedField = .password
        }
    }

    /// Return moves to the next field; on 密码 it connects once the form is complete.
    private func submit(from field: ConnectionField) {
        form.submit(from: field, focusedField: $focusedField, canSubmit: canConnect) {
            connect()
        }
    }

    private func connect() {
        focusedField = nil
        let form = form
        Task { await form.connect(using: store) }
    }
}

private struct ServerKindPicker: View {
    @Binding var selection: ServerKind

    var body: some View {
        Picker("服务器类型", selection: $selection) {
            ForEach(ServerKind.allCases) { kind in
                Text(kind.title).tag(kind)
            }
        }
        .pickerStyle(.segmented)
    }
}

private struct SignInBackground: View {
    var body: some View {
        ZStack {
            Color.musicPageBackground

            VStack(spacing: 0) {
                LinearGradient(
                    colors: [
                        Color.musicRed.opacity(0.28),
                        ThemeRed.coral.opacity(0.14),
                        .clear
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
                .frame(height: 340)

                Spacer(minLength: 0)

                LinearGradient(
                    colors: [
                        .clear,
                        Color(red: 0.04, green: 0.08, blue: 0.12).opacity(0.12)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
                .frame(height: 220)
            }
        }
        .ignoresSafeArea()
    }
}

private struct SignInHeader: View {
    private static let iconSize: CGFloat = 96

    var body: some View {
        // Rounded like a cover of its size, as the app's other tiles are.
        let iconShape = RoundedRectangle(cornerRadius: CornerRadius.artwork(Self.iconSize), style: .continuous)

        VStack(spacing: 18) {
            ZStack {
                iconShape
                    .fill(
                        LinearGradient(
                            colors: [Color.musicRed, ThemeRed.coral],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: Self.iconSize, height: Self.iconSize)
                    .overlay {
                        iconShape
                            .strokeBorder(.white.opacity(0.22), lineWidth: 1)
                    }
                    .shadow(color: Color.musicRed.opacity(0.24), radius: 22, y: 14)

                Image(systemName: "dot.radiowaves.left.and.right")
                    .font(.system(size: 42, weight: .bold))
                    .foregroundStyle(.white)
            }
            .accessibilityHidden(true)

            VStack(spacing: 8) {
                Text("连接音乐服务器")
                    .font(.largeTitle.bold())
                    .foregroundStyle(.primary)
                    .accessibilityAddTraits(.isHeader)

                Text("登录后同步音乐资料库，并在本机保留缓存。")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity)
    }
}

/// What the connection forms (sign-in and 编辑资料库) hold, with what both check before
/// connecting and how both handle Return.
private struct ConnectionForm {
    var kind = ServerKind.fnos
    var server = ""
    var username = ""
    var password = ""

    /// Every field is filled in.
    var isComplete: Bool {
        !server.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !username.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty &&
            !password.isEmpty
    }

    /// Return moves to the next field; on 密码 it runs `action` when `canSubmit`.
    @MainActor
    func submit(
        from field: ConnectionField,
        focusedField: FocusState<ConnectionField?>.Binding,
        canSubmit: Bool,
        action: () -> Void
    ) {
        if let next = field.next {
            focusedField.wrappedValue = next
        } else if canSubmit {
            action()
        }
    }

    /// Connects with these details. The store reports a failure in `errorMessage`.
    @MainActor
    func connect(using store: AppStore) async {
        await store.signIn(kind: kind, server: server, username: username, password: password)
    }
}

/// The fields of the connection forms (sign-in and 编辑资料库), in the order Return moves
/// through them.
private enum ConnectionField: Hashable {
    case server
    case username
    case password

    /// The field Return moves to; nil on the last one, where Return submits the form.
    var next: ConnectionField? {
        switch self {
        case .server:
            return .username
        case .username:
            return .password
        case .password:
            return nil
        }
    }
}

private struct SignInInputRow: View {
    let title: String
    let placeholder: String
    let icon: String
    let tint: Color
    let kind: ConnectionField
    @Binding var text: String
    var focusedField: FocusState<ConnectionField?>.Binding

    var body: some View {
        HStack(spacing: 14) {
            Image(systemName: icon)
                .font(.system(size: 17, weight: .semibold))
                .foregroundStyle(.white)
                .frame(width: 38, height: 38)
                .background(tint, in: RoundedRectangle(cornerRadius: CornerRadius.iconTile(38), style: .continuous))

            VStack(alignment: .leading, spacing: 5) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)

                inputField
                    .font(.body.weight(.medium))
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
            }
        }
        .padding(.horizontal, 16)
        .padding(.vertical, 14)
    }

    @ViewBuilder
    private var inputField: some View {
        switch kind {
        case .server:
            TextField(placeholder, text: $text)
                .keyboardType(.URL)
                .textContentType(.URL)
                .submitLabel(.next)
                .focused(focusedField, equals: kind)
        case .username:
            TextField(placeholder, text: $text)
                .textContentType(.username)
                .submitLabel(.next)
                .focused(focusedField, equals: kind)
        case .password:
            SecureField(placeholder, text: $text)
                .textContentType(.password)
                .submitLabel(.go)
                .focused(focusedField, equals: kind)
        }
    }
}
