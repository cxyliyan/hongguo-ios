// SPDX-License-Identifier: GPL-3.0-only
import SwiftUI
import WebKit

/// Profile avatar; the placeholder stays while loading, without an avatar, or when the image fails.
struct AccountAvatar<Placeholder: View>: View {
    let url: String
    let size: CGFloat
    @ViewBuilder var placeholder: Placeholder
    var body: some View {
        AsyncImage(url: URL(string: url)) { phase in
            if let image = phase.image { image.resizable().scaledToFill().frame(width: size, height: size).clipShape(Circle()) }
            else { placeholder }
        }.accessibilityHidden(true)
    }
}

struct AccountView: View {
    var initialSection: Int = 1
    @EnvironmentObject private var model: AppModel
    @StateObject private var account = AccountService.shared
    @StateObject private var webLogin = WebLoginModel()
    @State private var showLogin = false
    @State private var showImport = false
    @State private var showLogout = false
    var body: some View {
        Group {
            if account.authenticated { signedInPage } else { signedOutList }
        }
        .navigationTitle("我的账号").navigationBarTitleDisplayMode(.inline).secondaryPage()
        .sheet(isPresented: $showLogin) { OfficialLoginSheet { cookie in
            showLogin = false
            Task { await account.importCookie(cookie) }
        } }
        .sheet(isPresented: $showImport) { CookieImportSheet { cookie, source, device, install in
            showImport = false
            Task { await account.importCookie(cookie, source: source, deviceID: device, installID: install) }
        } }
        .alert("退出红果账号？", isPresented: $showLogout) {
            Button("退出", role: .destructive) { account.logout() }
            Button("取消", role: .cancel) { }
        } message: { Text("将清理本机登录态并停止云端同步，未登录时的记录会继续保留，不会操作官方账号的数据。") }
        .task { if account.hasCredentials && !account.authenticated { await account.verify() } }
        .onDisappear { webLogin.cancel() }
        .refreshable { if account.authenticated { await account.refresh() } else { await account.verify() } }
    }

    /// Profile, counters and lists fill the page; wide screens place profile on the left and lists on the right.
    private var signedInPage: some View {
        GeometryReader { geometry in
            let wide = geometry.size.width >= 640 || (geometry.size.width >= 600 && geometry.size.width > geometry.size.height)
            if wide {
                HStack(alignment: .top, spacing: 0) {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 16) {
                            profileHeader
                            profileStats
                            if let message = account.message { Text(message).font(.footnote).foregroundStyle(model.appearance.muted) }
                            accountFootnote
                        }.padding(16)
                    }.frame(width: min(340, geometry.size.width * 0.4))
                    Divider()
                    ScrollView {
                        AccountPosterLists(initialSection: initialSection).padding(16)
                    }.frame(maxWidth: .infinity)
                }
            } else {
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        profileHeader
                        profileStats
                        if let message = account.message { Text(message).font(.footnote).foregroundStyle(model.appearance.muted) }
                        AccountPosterLists(initialSection: initialSection)
                        accountFootnote
                    }.padding(.horizontal, 20).padding(.top, 8).padding(.bottom, 24)
                }
            }
        }.appBackground(model.appearance)
    }

    private var profileHeader: some View {
        HStack(spacing: 14) {
            AccountAvatar(url: account.avatarURL, size: 56) { Image(systemName: "person.crop.circle.fill").font(.system(size: 52)).foregroundStyle(.orange) }
            VStack(alignment: .leading, spacing: 4) {
                Text(account.nickname.isEmpty ? "个人红果账号" : account.nickname).font(.title3.bold()).foregroundStyle(model.appearance.ink).lineLimit(1)
                Text(account.profileID.isEmpty ? account.state : "红果号 \(account.profileID)").font(.caption).foregroundStyle(model.appearance.muted).lineLimit(1)
            }
            Spacer(minLength: 0)
            if account.busy { ProgressView() }
            accountMenu
        }
    }

    @ViewBuilder private var profileStats: some View {
        if let stats = account.stats, stats.follows != nil || stats.fans != nil || stats.likes != nil {
            HStack(spacing: 0) {
                statCell("关注", stats.follows); statCell("粉丝", stats.fans); statCell("获赞", stats.likes)
            }.padding(.vertical, 12).background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 14))
        }
    }

    private var accountFootnote: some View {
        Text(account.progressUploadsEnabled ? "自动上传新观看的进度，可在右上角关闭。未登录时的历史不会上传。" : "进度上传已关闭，仍会读取其他设备的记录。")
            .font(.caption2).lineSpacing(3).foregroundStyle(model.appearance.muted)
    }

    private var accountMenu: some View {
        Menu {
            Button("刷新账号数据", systemImage: "arrow.clockwise") { Task { await account.refresh() } }.disabled(account.busy)
            Toggle("自动上传观看进度", systemImage: "arrow.triangle.2.circlepath", isOn: $account.progressUploadsEnabled)
            Button("重新验证账号", systemImage: "checkmark.shield") { Task { await account.verify() } }.disabled(account.busy)
            Button("导入本人的登录态", systemImage: "key.horizontal") { showImport = true }.disabled(account.busy)
            Button("退出账号", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { showLogout = true }
        } label: {
            Image(systemName: "ellipsis.circle").font(.title2).foregroundStyle(model.appearance.accent).frame(width: 44, height: 44).contentShape(Rectangle())
        }.accessibilityLabel("账号操作")
    }

    private func statCell(_ title: String, _ value: Int?) -> some View {
        VStack(spacing: 3) {
            Text(value.map(String.init) ?? "–").font(.headline.monospacedDigit()).foregroundStyle(model.appearance.ink)
            Text(title).font(.caption).foregroundStyle(model.appearance.muted)
        }.frame(maxWidth: .infinity).accessibilityElement(children: .combine)
    }

    private var signedOutList: some View {
        List {
            if !account.hasCredentials && !account.authenticated {
                Section {
                    VStack(spacing: 8) {
                        Image("BrandLogo").resizable().scaledToFit().frame(width: 56, height: 56).accessibilityHidden(true)
                        Text("登录红果账号").font(.title3.bold()).foregroundStyle(model.appearance.ink)
                        Text(account.progressUploadsEnabled ? "登录后自动上传新观看的进度，同步收藏、点赞与预约。" : "登录后同步账号数据，观看进度上传已关闭。").font(.footnote).foregroundStyle(model.appearance.muted)
                        if account.busy { ProgressView().padding(.top, 4) }
                        if let message = account.message { Text(message).font(.footnote).foregroundStyle(model.appearance.muted).multilineTextAlignment(.center) }
                    }.frame(maxWidth: .infinity).padding(.vertical, 4)
                }.listRowBackground(Color.clear)
            } else {
            Section {
                HStack(spacing: 14) {
                    AccountAvatar(url: account.avatarURL, size: 52) { Image(systemName: "person.crop.circle.fill").font(.system(size: 48)).foregroundStyle(.orange) }
                    VStack(alignment: .leading, spacing: 5) {
                        Text(account.nickname.isEmpty ? "个人红果账号" : account.nickname).font(.headline)
                        Text(account.state).font(.subheadline).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if account.busy { ProgressView() }
                }.padding(.vertical, 8)
                if let message = account.message { Text(message).font(.footnote).foregroundStyle(.secondary) }
                if account.hasCredentials {
                    Button("重新验证账号", systemImage: "arrow.clockwise") { Task { await account.verify() } }.disabled(account.busy)
                    Button("退出账号", systemImage: "rectangle.portrait.and.arrow.right", role: .destructive) { showLogout = true }
                }
            } footer: {
                Text("官网会话与手机云账号分别验证，只有云账号连接后才能同步收藏与观看历史。")
            }
            }
            if !account.authenticated {
                AccountLoginMethods(login: webLogin, disabled: account.busy, openWebsite: { webLogin.cancel(); showLogin = true },
                                    completedPhone: { phone in Task { await account.importCookie(phone.cookie, source: "APP", deviceID: phone.deviceID, installID: phone.installID); webLogin.clearProgress() } }) { cookie in Task { await account.importCookie(cookie); webLogin.clearProgress() } }
            }
            Section {
                Button("导入本人的登录态", systemImage: "key.horizontal") { showImport = true }.disabled(account.busy)
            } header: { Text("高级选项") } footer: {
                Text("登录态仅加密保存在这台设备。退出账号仅清理本机登录态，不会操作官方账号的数据。")
            }
        }
    }
}

/// The account's history, favorites, likes and reservations as three posters across. History comes first.
struct AccountPosterLists: View {
    /// 播放历史 shows this one list, without the section picker.
    var fixedSection: Int?
    @EnvironmentObject private var model: AppModel
    @EnvironmentObject private var library: LibraryStore
    @ObservedObject private var account = AccountService.shared
    @State private var selected: Int
    @State private var opening: PosterTarget?

    init(fixedSection: Int? = nil, initialSection: Int = 1) {
        self.fixedSection = fixedSection
        _selected = State(initialValue: initialSection)
    }
    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            if fixedSection == nil {
                Picker("我的记录", selection: $selected) {
                    Text("历史").tag(1); Text("收藏").tag(0); Text("点赞").tag(3); Text("预约").tag(2)
                }.pickerStyle(.segmented)
            }
            let section = fixedSection ?? selected
            if section == 0 {
                let favorites = model.visibleFavorites
                if favorites.isEmpty { empty("暂无收藏的剧集") }
                else { posterGrid(favorites.map { ($0.drama, $0.progressLabel, $0.episodeID.isEmpty ? nil : $0, true) }) }
            } else if section == 1 {
                if account.history.isEmpty { empty("暂无已读取的账户历史") }
                else { posterGrid(account.history.map { ($0.drama, $0.progressLabel ?? "继续观看", $0, true) }) }
            } else if section == 3 {
                if account.likes.isEmpty { empty("暂无已读取的账户点赞") }
                else { posterGrid(account.likes.map { ($0, nil, nil, true) }) }
            } else {
                NavigationLink { NewDramaCalendarView() } label: {
                    HStack {
                        Label("查看新剧上新与预约排期", systemImage: "calendar")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(model.appearance.accent)
                        Spacer()
                        Image(systemName: "chevron.right").font(.caption2).foregroundStyle(model.appearance.muted)
                    }
                    .padding(.horizontal, 12).padding(.vertical, 10)
                    .background(model.appearance.surface, in: RoundedRectangle(cornerRadius: 12))
                }.buttonStyle(.plain)
                let sortedReservations = account.reservations.sorted { lhs, rhs in
                    if lhs.online != rhs.online { return !lhs.online }
                    let l = lhs.publishAt ?? 0, r = rhs.publishAt ?? 0
                    if (l > 0) != (r > 0) { return l > 0 }
                    return l < r
                }
                if sortedReservations.isEmpty { empty("暂无已读取的账户预约") }
                else { posterGrid(sortedReservations.map { ($0.drama, $0.online ? "已上线" : reservationLabel($0), nil, $0.online) }) }
            }
        }
        .task(id: fixedSection ?? selected) {
            switch fixedSection ?? selected {
            case 0: account.requestSync([.favorites, .history])
            case 1: account.requestSync([.history])
            case 2: account.requestSync([.reservations])
            default: account.requestSync([.likes])
            }
        }
        .navigationDestination(forItem: $opening) { DetailView(drama: $0.drama, resume: $0.resume) }
    }
    /// An upcoming reservation: the platform text, else its publish date, else that none is announced yet.
    private func reservationLabel(_ reservation: CloudReservation) -> String {
        let label = releaseLabel(reservation.publishText, publishAtMs: reservation.publishAt ?? 0)
        return label.isEmpty ? "上线时间暂未公布" : label
    }
    private func empty(_ text: String) -> some View { Text(text).foregroundStyle(model.appearance.muted).frame(maxWidth: .infinity).padding(.vertical, 24) }
    /// A reservation not yet on line has nothing to open.
    private func posterGrid(_ rows: [(drama: Drama, subtitle: String?, resume: LibraryEntry?, opens: Bool)]) -> some View {
        LazyVGrid(columns: threePosterColumns, spacing: 16) {
            ForEach(rows, id: \.drama.id) { row in
                if row.opens {
                    Button { opening = PosterTarget(drama: row.drama, resume: row.resume) } label: { LibraryPosterCell(drama: row.drama, subtitle: row.subtitle).contentShape(Rectangle()) }.buttonStyle(.plain)
                } else { LibraryPosterCell(drama: row.drama, subtitle: row.subtitle) }
            }
        }
    }
}

private struct PosterTarget: Hashable {
    let drama: Drama
    let resume: LibraryEntry?
}

struct CookieImportSheet: View {
    let completed: (String,String,String,String) -> Void
    @Environment(\.dismiss) private var dismiss
    @State private var cookie = ""
    @State private var source = "WEBSITE"
    @State private var device = ""
    @State private var install = ""
    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("登录态来源", selection: $source) { Text("红果官网").tag("WEBSITE"); Text("红果 App").tag("APP") }
                    SecureField("Cookie", text: $cookie).textInputAutocapitalization(.never).autocorrectionDisabled()
                    if source == "APP" {
                        TextField("对应的 device_id", text: $device).keyboardType(.numberPad)
                        TextField("对应的 install_id / iid", text: $install).keyboardType(.numberPad)
                    }
                } footer: { Text("仅导入你本人的登录态。App 登录态需提供它对应的设备标识；所有来源仍需验证业务账号，非空 Cookie 不等于登录成功。") }
                Button("在本机验证并加密保存") { completed(cookie,source,device,install); cookie = "" }
                    .disabled(cookie.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || (source == "APP" && (device.isEmpty || install.isEmpty)))
            }.navigationTitle("导入登录态").navigationBarTitleDisplayMode(.inline)
                .toolbar { ToolbarItem(placement: .cancellationAction) { Button("取消") { dismiss() } } }
        }
    }
}

/// QR and SMS login state. One `WebLogin` per attempt; switching methods or leaving the page cancels it.
@MainActor
final class WebLoginModel: ObservableObject {
    enum PhoneStep { case idle, codeSent }
    @Published private(set) var qrImage: UIImage?
    @Published private(set) var qrRemaining = 0
    @Published private(set) var phoneStep = PhoneStep.idle
    @Published private(set) var phoneMasked = ""
    @Published private(set) var smsRemaining = 0
    @Published private(set) var busy = false
    @Published private(set) var message: String?
    /// The platform asked for a verification only the official login page can show.
    @Published private(set) var needsWebsite = false
    private var login: WebLogin?
    private var phoneLogin: AppPhoneLogin?
    private var task: Task<Void, Never>?
    private var countdown: Task<Void, Never>?

    /// Persisted before each request, so cancelling, changing the number or restarting cannot send early.
    private static let retryKey = "smsRetryAt"
    private var retryAt: Date {
        get { Date(timeIntervalSince1970: UserDefaults.standard.double(forKey: Self.retryKey)) }
        set { UserDefaults.standard.set(newValue.timeIntervalSince1970, forKey: Self.retryKey) }
    }

    init() { startSMSCountdown() }

    func cancel() {
        task?.cancel(); task = nil
        login?.cancel(); login = nil
        phoneLogin?.cancel(); phoneLogin = nil
        qrImage = nil; qrRemaining = 0; phoneStep = .idle; phoneMasked = ""; busy = false; message = nil; needsWebsite = false
    }
    /// The account connection has ended; its outcome is shown by `AccountService.message`, not as lasting progress here.
    func clearProgress() { message = nil }
    func startQR(onSuccess: @escaping (String) -> Void) {
        cancel()
        let session = WebLogin(); login = session
        busy = true
        task = Task { [weak self] in
            do {
                let qr = try await session.qr()
                guard let self, !Task.isCancelled else { return }
                self.qrImage = UIImage(data: qr.image); self.qrRemaining = qr.lifetime; self.busy = false
                guard self.qrImage != nil else { throw HGError.message("登录二维码格式无效") }
                var tick = 0
                while self.qrRemaining > 0 {
                    try await Task.sleep(nanoseconds: 1_000_000_000)
                    self.qrRemaining -= 1; tick += 1
                    // Poll every two seconds, like the Android client.
                    guard tick % 2 == 0 else { continue }
                    if try await session.poll() {
                        self.busy = true; self.message = "已确认扫码，正在验证官网登录…"
                        let cookie = try await session.credentials()
                        guard !Task.isCancelled else { return }
                        self.finish(cookie, onSuccess); return
                    }
                }
                self.message = "二维码已过期，请刷新"
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.busy = false; self.qrRemaining = 0; self.message = Self.describe(error)
            }
        }
    }
    func sendSMS(_ phone: String) {
        guard !busy, Date() >= retryAt else { return }
        retryAt = Date().addingTimeInterval(60); startSMSCountdown()
        let session = phoneLogin ?? AppPhoneLogin(profile: PlaybackRegistration.deviceProfile) { base, query, body, device in
            let signed = try await ProtocolSigner.shared.signedRequest(baseURL: base, query: query, body: body, device: device)
            return (signed.url, signed.headers)
        }
        phoneLogin = session
        busy = true; message = nil; needsWebsite = false
        task = Task { [weak self] in
            do {
                let sent = try await session.send(phone)
                guard let self, !Task.isCancelled else { return }
                self.busy = false; self.phoneStep = .codeSent; self.phoneMasked = sent.masked
                self.retryAt = max(self.retryAt, Date().addingTimeInterval(TimeInterval(sent.retry))); self.startSMSCountdown()
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.busy = false; self.message = Self.describe(error)
                self.needsWebsite = (error as? WebLoginFailure)?.needsWebsite == true
            }
        }
    }
    func verifySMS(_ code: String, onSuccess: @escaping (AppPhoneCredentials) -> Void) {
        guard !busy, let session = phoneLogin else { return }
        busy = true; message = nil
        task = Task { [weak self] in
            do {
                let credentials = try await session.verify(code)
                guard let self, !Task.isCancelled else { return }
                self.cancel(); self.message = "手机号已验证，正在连接云账号…"
                onSuccess(credentials)
            } catch is CancellationError {
            } catch {
                guard let self, !Task.isCancelled else { return }
                self.busy = false; self.message = Self.describe(error)
                let failure = error as? WebLoginFailure
                self.needsWebsite = failure?.needsWebsite == true
                // Only a definitely rejected code lets the user type another; otherwise a new code is needed.
                if failure?.canRetryCode != true { self.phoneStep = .idle }
            }
        }
    }
    private func startSMSCountdown() {
        countdown?.cancel()
        smsRemaining = max(0, Int(retryAt.timeIntervalSinceNow.rounded(.up)))
        countdown = Task { [weak self] in
            while let self, self.smsRemaining > 0 {
                try? await Task.sleep(nanoseconds: 1_000_000_000)
                guard !Task.isCancelled else { return }
                self.smsRemaining = max(0, Int(self.retryAt.timeIntervalSinceNow.rounded(.up)))
            }
        }
    }
    private func finish(_ cookie: String, _ onSuccess: (String) -> Void) {
        let message = "官网已登录，正在连接云账号…"
        cancel(); self.message = message
        onSuccess(cookie)
    }
    private static func describe(_ error: Error) -> String {
        if error is HGError || error is WebLoginFailure { return error.localizedDescription }
        return "网络请求未完成，请检查网络后重试。"
    }
}

private enum LoginMethod: String, CaseIterable, Identifiable {
    case phone = "手机验证码", website = "官网登录", qr = "扫码登录"
    var id: String { rawValue }
}

private struct AccountLoginMethods: View {
    @ObservedObject var login: WebLoginModel
    let disabled: Bool
    let openWebsite: () -> Void
    let completedPhone: (AppPhoneCredentials) -> Void
    let completed: (String) -> Void
    @EnvironmentObject private var model: AppModel
    @State private var method = LoginMethod.phone
    @State private var showVerification = false
    // Phone number and one-time code stay in view memory only.
    @State private var countryCode = "86"
    @State private var showRegionPicker = false
    @State private var customCountryCode = ""
    @State private var phoneText = ""
    @State private var code = ""
    @State private var resending = false
    @State private var submitted = false
    @FocusState private var codeFocused: Bool

    private static let phoneRegions: [(code: String, name: String)] = [
        ("86", "中国大陆"), ("852", "中国香港"), ("853", "中国澳门"), ("886", "中国台湾"),
        ("1", "美国 / 加拿大"), ("81", "日本"), ("82", "韩国"), ("65", "新加坡"),
        ("60", "马来西亚"), ("44", "英国"), ("61", "澳大利亚"), ("49", "德国"),
    ]

    var body: some View {
        Section {
            VStack(spacing: 16) {
                Picker("登录方式", selection: $method) { ForEach(LoginMethod.allCases) { Text($0.rawValue).tag($0) } }
                    .pickerStyle(.segmented)
                    .onChange(of: method) { value in
                        login.cancel(); code = ""
                        if value == .qr { login.startQR(onSuccess: completed) }
                    }
                switch method {
                case .phone: if codeStep { codeForm } else { phoneForm }
                case .website: websiteForm
                case .qr: qrForm
                }
                if let message = login.message { Text(message).font(.footnote).foregroundStyle(model.appearance.accent).frame(maxWidth: .infinity, alignment: .leading) }
            }.padding(.vertical, 6).buttonStyle(.plain)
        }.disabled(disabled)
            .onChange(of: login.busy) { busy in if !busy { resending = false; submitted = false } }
    }

    /// Stays on the code step while a resend or verification is in flight.
    private var codeStep: Bool { login.phoneStep == .codeSent || (login.busy && (resending || submitted)) }
    private var phone: String { WebLoginRules.phoneDigits(phoneText, country: countryCode) }
    private var phoneValid: Bool { WebLoginRules.validPhone(phone, country: countryCode) }
    private var formattedPhoneForSend: String { countryCode == "86" ? phone : "+\(countryCode) \(phone)" }

    private func primary(_ title: String, enabled: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title).font(.body.weight(.semibold)).foregroundStyle(.white).frame(maxWidth: .infinity, minHeight: 48)
                .background(model.appearance.accent.opacity(enabled ? 1 : 0.4), in: RoundedRectangle(cornerRadius: 12))
                .contentShape(RoundedRectangle(cornerRadius: 12))
        }.disabled(!enabled)
    }

    private func fieldBackground<Content: View>(@ViewBuilder _ content: () -> Content) -> some View {
        content().padding(.horizontal, 14).frame(minHeight: 50)
            .background(model.appearance.soft, in: RoundedRectangle(cornerRadius: 12))
    }

    @ViewBuilder private var phoneForm: some View {
        if login.needsWebsite {
            HStack {
                Text("需要平台验证，请到官网页面完成").font(.footnote).foregroundStyle(model.appearance.ink)
                Spacer()
                Button("去官网登录") { method = .website; openWebsite() }.font(.footnote.weight(.semibold)).foregroundStyle(model.appearance.accent)
            }
            // The platform asked for a slider: the user passes it personally on the official login page.
            .onAppear { showVerification = true }
            .alert("需要人工验证", isPresented: $showVerification) {
                Button("去验证") { method = .website; openWebsite() }
                Button("稍后", role: .cancel) { }
            } message: {
                Text("红果要求完成滑块验证。请在官方登录页面重新输入手机号，手动完成验证并登录。")
            }
        }
        fieldBackground {
            HStack(spacing: 10) {
                Button { showRegionPicker = true } label: {
                    HStack(spacing: 3) {
                        Text("+\(countryCode)").font(.subheadline.weight(.semibold)).foregroundStyle(model.appearance.ink)
                        Image(systemName: "chevron.down").font(.system(size: 10, weight: .semibold)).foregroundStyle(model.appearance.muted)
                    }
                    .padding(.vertical, 6)
                }
                .disabled(login.busy)
                .accessibilityLabel("选择国家或地区区号")
                .accessibilityIdentifier("account.phoneRegion")
                TextField("手机号", text: $phoneText)
                    .keyboardType(.phonePad).textContentType(.telephoneNumber).disabled(login.busy)
                    // Rewrites only input that is not plain digits, such as an autofilled +86: rewriting on every key drops fast keystrokes.
                    .onChange(of: phoneText) { value in let digits = WebLoginRules.phoneDigits(value, country: countryCode); if digits != value { phoneText = digits } }
                if !phone.isEmpty && !login.busy {
                    Button { phoneText = "" } label: { Image(systemName: "xmark.circle.fill").foregroundStyle(model.appearance.muted) }.accessibilityLabel("清空手机号")
                }
            }
        }
        .sheet(isPresented: $showRegionPicker) { phoneRegionSheet }
        if countryCode == "86" && phone.count == 11 && !phoneValid { Text("请输入有效的中国大陆手机号").font(.footnote).foregroundStyle(model.appearance.accent).frame(maxWidth: .infinity, alignment: .leading) }
        else if countryCode != "86" && !phone.isEmpty && phone.count < 5 { Text("请输入 5—15 位手机号").font(.footnote).foregroundStyle(model.appearance.accent).frame(maxWidth: .infinity, alignment: .leading) }
        primary(login.busy ? "正在发送…" : login.smsRemaining > 0 ? "\(login.smsRemaining) 秒后可重新获取" : "获取验证码",
                enabled: !login.busy && phoneValid && login.smsRemaining == 0) { login.sendSMS(formattedPhoneForSend) }
    }

    private var phoneRegionSheet: some View {
        NavigationStack {
            List {
                Section("自定义区号") {
                    HStack(spacing: 8) {
                        Text("+").foregroundStyle(model.appearance.muted)
                        TextField("1-4 位区号，如 852", text: $customCountryCode)
                            .keyboardType(.numberPad)
                            .onChange(of: customCountryCode) { value in
                                let digits = String(value.filter { $0.isASCII && $0.isNumber }.prefix(4))
                                if digits != value { customCountryCode = digits }
                            }
                        Button("使用") {
                            guard !customCountryCode.isEmpty else { return }
                            countryCode = customCountryCode
                            phoneText = WebLoginRules.phoneDigits(phoneText, country: countryCode)
                            showRegionPicker = false
                        }
                        .disabled(customCountryCode.isEmpty)
                    }
                }
                Section("常用国家 / 地区") {
                    ForEach(Self.phoneRegions, id: \.code) { region in
                        Button {
                            countryCode = region.code
                            phoneText = WebLoginRules.phoneDigits(phoneText, country: region.code)
                            showRegionPicker = false
                        } label: {
                            HStack {
                                Text(region.name).foregroundStyle(model.appearance.ink)
                                Spacer()
                                Text("+\(region.code)").foregroundStyle(model.appearance.muted)
                                if countryCode == region.code {
                                    Image(systemName: "checkmark").foregroundStyle(model.appearance.accent)
                                }
                            }
                        }
                    }
                }
            }
            .navigationTitle("选择区号")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar { ToolbarItem(placement: .cancellationAction) { Button("关闭") { showRegionPicker = false } } }
        }
    }

    @ViewBuilder private var codeForm: some View {
        HStack {
            Text("验证码已发送至 \(login.phoneMasked.isEmpty ? WebLoginRules.masked("+\(countryCode) " + phone) : login.phoneMasked)").font(.footnote).foregroundStyle(model.appearance.muted)
            Spacer()
            Button("更换手机号") { login.cancel(); code = "" }.font(.footnote).foregroundStyle(model.appearance.accent)
        }
        fieldBackground {
            TextField("短信验证码", text: $code).keyboardType(.numberPad).textContentType(.oneTimeCode).focused($codeFocused)
                .font(.title3.monospacedDigit()).multilineTextAlignment(.center).disabled(login.busy)
                .onChange(of: code) { value in let digits = String(value.filter(\.isNumber).prefix(8)); if digits != value { code = digits } }
        }.onAppear { codeFocused = true }
        primary(submitted ? "正在验证…" : "验证并登录", enabled: !login.busy && code.count >= 4) {
            submitted = true; login.verifySMS(code, onSuccess: completedPhone); code = ""
        }
        Button { resending = true; code = ""; login.sendSMS(formattedPhoneForSend) } label: {
            Text(resending ? "正在重新发送…" : login.smsRemaining > 0 ? "\(login.smsRemaining) 秒后可重新获取" : "没收到？重新获取")
                .font(.footnote).foregroundStyle(login.smsRemaining > 0 || login.busy ? model.appearance.muted : model.appearance.accent)
                .frame(minHeight: 36)
        }.disabled(login.busy || login.smsRemaining > 0)
    }

    @ViewBuilder private var websiteForm: some View {
        Text("只有一部手机也可以使用。在官网页面完成登录和平台验证后，点“完成登录”返回确认。").font(.footnote).foregroundStyle(model.appearance.muted).frame(maxWidth: .infinity, alignment: .leading)
        primary("打开官网登录", enabled: true, action: openWebsite)
    }

    @ViewBuilder private var qrForm: some View {
        ZStack {
            if let image = login.qrImage {
                Image(uiImage: image).interpolation(.none).resizable().scaledToFit().frame(width: 210, height: 210)
                    .opacity(login.qrRemaining > 0 ? 1 : 0.3).accessibilityLabel("红果账号登录二维码")
            } else if login.busy { ProgressView() }
        }.frame(maxWidth: .infinity, minHeight: 210)
        Text(login.qrImage == nil ? "用另一台设备上的红果 App 扫码确认" : login.qrRemaining > 0 ? "用另一台设备上的红果 App 扫码并确认 · \(login.qrRemaining) 秒" : "二维码已过期，请刷新")
            .font(.footnote).foregroundStyle(model.appearance.muted).multilineTextAlignment(.center)
        HStack(spacing: 20) {
            Button(login.qrImage == nil ? "获取二维码" : "刷新二维码") { login.startQR(onSuccess: completed) }
                .disabled(login.busy && login.qrImage == nil).foregroundStyle(model.appearance.accent)
            if let image = login.qrImage {
                ShareLink(item: Image(uiImage: image), preview: SharePreview("红果登录二维码", image: Image(uiImage: image))) { Text("保存或分享") }.foregroundStyle(model.appearance.accent)
            }
        }.font(.subheadline)
    }
}

private struct OfficialLoginSheet: View {
    let completed: (String) -> Void
    @Environment(\.dismiss) private var dismiss
    @StateObject private var browser = OfficialBrowserModel()
    var body: some View {
        NavigationStack {
            VStack(spacing: 0) {
                Text("请在官方页面完成登录，再点“完成登录”。验证码仅提交给官方页面。")
                    .font(.footnote).foregroundStyle(.secondary).padding()
                if let message = browser.message { Text(message).font(.footnote).foregroundStyle(.orange).padding(.horizontal) }
                OfficialWebView(browser: browser)
                Button("打开官网登录窗口") { browser.openLogin() }
                    .buttonStyle(.borderedProminent).tint(.orange).padding()
            }
            .navigationTitle("红果官网登录").navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { browser.close(); dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("完成登录") { browser.finish(completed) } }
            }
            .onDisappear { browser.close() }
        }
    }
}

@MainActor
private final class OfficialBrowserModel: NSObject, ObservableObject, WKNavigationDelegate, WKUIDelegate {
    @Published var message: String?
    let webView: WKWebView
    private var closed = false
    private var finishing = false
    override init() {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        config.defaultWebpagePreferences.preferredContentMode = .desktop
        config.allowsInlineMediaPlayback = true
        config.userContentController.addUserScript(WKUserScript(source: """
        if (location.hostname === 'hongguoduanju.com') {
          var viewport = document.querySelector('meta[name="viewport"]');
          if (!viewport) { viewport = document.createElement('meta'); viewport.name = 'viewport'; document.head.appendChild(viewport); }
          viewport.content = 'width=1280';
        }
        """, injectionTime: .atDocumentEnd, forMainFrameOnly: true))
        webView = WKWebView(frame: .zero, configuration: config)
        super.init()
        webView.navigationDelegate = self; webView.uiDelegate = self
        webView.customUserAgent = AccountService.desktopUA
        webView.load(URLRequest(url: AccountService.website))
    }
    func openLogin() {
        webView.evaluateJavaScript("window.dispatchEvent(new Event('hongguo:pc-open-login'))") { [weak self] _,error in
            if error != nil { self?.message = "页面尚未准备好，请加载完成后再试。" }
        }
    }
    func finish(_ completed: @escaping (String) -> Void) {
        guard !closed, !finishing else { return }
        finishing = true
        webView.configuration.websiteDataStore.httpCookieStore.getAllCookies { [weak self] cookies in
            Task { @MainActor in
                guard let self, !self.closed else { return }
                self.finishing = false
                let now = Date()
                let scoped = cookies.filter {
                    let target = "hongguoduanju.com"
                    return AccountRules.domainMatches(cookieDomain: $0.domain, targetHost: target) &&
                        ($0.expiresDate == nil || $0.expiresDate! > now) && $0.path == "/"
                }
                guard scoped.contains(where: { ["sessionid","sessionid_ss"].contains($0.name) && !$0.value.isEmpty }) else {
                    self.message = "官网尚未下发登录会话，请先完成登录。"; return
                }
                self.closed = true
                completed(scoped.map { "\($0.name)=\($0.value)" }.joined(separator: "; "))
            }
        }
    }
    func close() {
        closed = true
        webView.stopLoading()
        let store = webView.configuration.websiteDataStore
        store.removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast) {}
    }
    func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
        if action.targetFrame?.isMainFrame == false, let url = action.request.url,
           url.scheme == "https" || url.absoluteString == "about:blank" {
            decisionHandler(.allow); return // WebKit keeps verification frames in their own origins.
        }
        guard let url = action.request.url, url.scheme == "https", let host = url.host,
              host == "hongguoduanju.com" || host.hasSuffix(".hongguoduanju.com") else {
            if action.targetFrame?.isMainFrame == true { message = "登录窗口仅允许访问红果官网。" }
            decisionHandler(.cancel); return
        }
        decisionHandler(.allow)
    }
    func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if let url = action.request.url, url.scheme == "https", let host = url.host,
           host == "hongguoduanju.com" || host.hasSuffix(".hongguoduanju.com") { webView.load(action.request) }
        return nil
    }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { message = "官网页面加载失败，请检查网络后重新打开。" }
    }
}

private struct OfficialWebView: UIViewRepresentable {
    let browser: OfficialBrowserModel
    func makeUIView(context: Context) -> WKWebView { browser.webView }
    func updateUIView(_ uiView: WKWebView, context: Context) {}
}
