import AuthenticationServices
import ParkingCore
import PhotosUI
import SwiftUI

/// 我的（pages/profile/profile.js）：通过 Apple 登录、头像昵称、车辆和分享入口、退出与注销。
struct ProfileView: View {
    @Environment(AppModel.self) private var app
    @Environment(\.colorScheme) private var colorScheme
    @State private var nonce = AppleNonce.make()
    @State private var signingIn = false
    @State private var nickname = ""
    @State private var avatarItem: PhotosPickerItem?
    @State private var updatingAvatar = false
    @State private var confirmLogout = false
    @State private var confirmDelete = false
    @State private var deleting = false
    @State private var reauthorization = AppleReauthorization()
    #if DEBUG
    @State private var showDevelopmentLogin = false
    @State private var developmentCode = "ios-dev-user"
    @State private var showPersonalLogin = false
    @State private var passphrase = ""
    #endif

    var body: some View {
        List {
            Section { hero }
            if app.isLoggedIn {
                Section {
                    LabeledContent("已绑定车辆", value: "\(app.vehicles.count)")
                    LabeledContent("当前计费车辆", value: app.currentVehicle?.plateDisplay ?? "暂未设置")
                }
            }
            Section("停车工具") {
                Button { app.openRequiringLogin(.vehicles) } label: {
                    Label { serviceText("我的爱车", "设置当前计费车型") } icon: { Image(systemName: "car.fill") }
                }
                Button { app.openRequiringLogin(.share(editLotId: nil)) } label: {
                    Label { serviceText("分享停车场", "补充真实停车信息") } icon: { Image(systemName: "plus.circle.fill") }
                }
            }
            Section("账户与数据") {
                LabeledContent("数据同步", value: app.isLoggedIn ? "云端" : "登录后开启")
                NavigationLink {
                    PrivacyView()
                } label: {
                    Text("隐私说明")
                }
            }
            if app.isLoggedIn {
                Section {
                    Button("退出当前账号") { confirmLogout = true }
                    Button(role: .destructive) {
                        confirmDelete = true
                    } label: {
                        HStack {
                            Text("注销账号")
                            if deleting { Spacer(); ProgressView() }
                        }
                    }
                    .disabled(deleting)
                } footer: {
                    Text("注销会删除你的车辆、评价、反馈和头像昵称。你分享的停车场会保留给其他车主参考，但不再显示你的身份。")
                }
            }
        }
        .navigationTitle("我的")
        .navigationBarTitleDisplayMode(.inline)
        .task {
            nickname = app.user?.nickname ?? ""
            await app.refreshVehicles()
        }
        .onChange(of: app.user?.nickname) { _, value in nickname = value ?? "" }
        .onChange(of: avatarItem) { _, item in
            guard let item else { return }
            avatarItem = nil
            Task { await updateAvatar(item) }
        }
        .alert("退出当前账号？", isPresented: $confirmLogout) {
            Button("退出", role: .destructive) {
                app.signOut()
                app.showToast("已退出")
            }
            Button("取消", role: .cancel) {}
        } message: {
            Text("退出后本机将清除登录状态，云端车辆和上报数据不会被删除。")
        }
        .alert("注销账号？", isPresented: $confirmDelete) {
            Button("注销", role: .destructive) { Task { await deleteAccount() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("将删除你的车辆、评价、反馈和头像昵称，无法恢复。你分享的停车场会保留，但不再显示你的身份。\(app.user?.id.hasPrefix("apple:") == true ? "\n\n接下来需要再确认一次 Apple 登录。" : "")")
        }
        #if DEBUG
        .alert("开发登录", isPresented: $showDevelopmentLogin) {
            TextField("用户 ID", text: $developmentCode)
            Button("登录") { Task { await developmentLogin() } }
            Button("取消", role: .cancel) {}
        } message: {
            Text("仅用于连接本地非生产后端（API_BASE_URL），服务端会把这个 ID 当作用户。")
        }
        .alert("口令登录", isPresented: $showPersonalLogin) {
            SecureField("个人口令", text: $passphrase)
            Button("登录") { Task { await personalLogin() } }
            Button("取消", role: .cancel) { passphrase = "" }
        } message: {
            Text("输入服务器配置里的 PERSONAL_LOGIN_PASSPHRASE。登录一次 30 天有效。")
        }
        #endif
    }

    private func serviceText(_ title: String, _ subtitle: String) -> some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(title).foregroundStyle(.primary)
            Text(subtitle).font(.caption).foregroundStyle(.secondary)
        }
    }

    // MARK: - 头部

    @ViewBuilder private var hero: some View {
        if let user = app.user, app.isLoggedIn {
            HStack(spacing: 14) {
                PhotosPicker(selection: $avatarItem, matching: .images) {
                    ZStack(alignment: .bottomTrailing) {
                        AvatarView(url: user.avatarUrl, text: user.avatarText, size: 64)
                        Image(systemName: updatingAvatar ? "arrow.triangle.2.circlepath" : "pencil.circle.fill")
                            .font(.title3)
                            .symbolRenderingMode(.palette)
                            .foregroundStyle(.white, Theme.brand)
                    }
                }
                .buttonStyle(.plain)
                .accessibilityLabel("更换头像")
                VStack(alignment: .leading, spacing: 4) {
                    Text("停哪里用户").font(.caption).foregroundStyle(.secondary)
                    TextField("点此设置昵称", text: $nickname)
                        .font(.title3.weight(.semibold))
                        .submitLabel(.done)
                        .onSubmit { Task { await saveNickname() } }
                    Text("你分享的停车场会显示这个头像和昵称").font(.caption).foregroundStyle(.secondary)
                }
            }
            .padding(.vertical, 6)
        } else {
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 14) {
                    AvatarView(url: "", text: "我", color: Color(.systemGray3), size: 64)
                    VStack(alignment: .leading, spacing: 4) {
                        Text("欢迎使用停哪里").font(.title3.weight(.semibold))
                        Text("登录后同步车辆，并管理你分享的停车场").font(.caption).foregroundStyle(.secondary)
                    }
                }
                if AppConfig.supportsAppleSignIn {
                    SignInWithAppleButton(.signIn) { request in
                        let fresh = AppleNonce.make()
                        nonce = fresh
                        request.requestedScopes = [.fullName]
                        request.nonce = fresh.hashed
                    } onCompletion: { result in
                        switch result {
                        case .success(let authorization):
                            Task { await signIn(authorization) }
                        case .failure(let error):
                            if (error as? ASAuthorizationError)?.code != .canceled {
                                app.showToast("Apple 登录失败，请重试")
                            }
                        }
                    }
                    .signInWithAppleButtonStyle(colorScheme == .dark ? .white : .black)
                    .frame(height: 48)
                    .disabled(signingIn)
                    .overlay { if signingIn { ProgressView() } }
                }
                #if DEBUG
                // 调试包没有 Apple 登录：连线上后端用个人口令，连本地后端用开发登录。
                Button {
                    if AppConfig.usesProductionBackend {
                        showPersonalLogin = true
                    } else {
                        showDevelopmentLogin = true
                    }
                } label: {
                    Text(AppConfig.usesProductionBackend ? "口令登录" : "开发登录（本地后端）")
                        .font(.headline)
                        .frame(maxWidth: .infinity)
                        .frame(height: 34)
                }
                .buttonStyle(.borderedProminent)
                .tint(Theme.brand)
                .disabled(signingIn)
                #endif
            }
            .padding(.vertical, 6)
        }
    }

    // MARK: - 登录与资料

    private func signIn(_ authorization: ASAuthorization) async {
        signingIn = true
        defer { signingIn = false }
        do {
            let credential = try authorization.appleCredential()
            let response = try await app.api.appleLogin(identityToken: credential.identityToken, nonce: nonce.raw, nickname: credential.nickname)
            app.signIn(token: response.token, user: response.user)
            await app.refreshVehicles()
            app.showToast(response.user.nickname.isEmpty ? "已登录，点昵称可以设置名字" : "已登录")
        } catch {
            app.showToast("登录失败：\(error.userMessage)")
        }
    }

    #if DEBUG
    private func personalLogin() async {
        let input = passphrase.trimmingCharacters(in: .whitespacesAndNewlines)
        passphrase = ""
        guard !input.isEmpty else { return }
        signingIn = true
        defer { signingIn = false }
        do {
            let response = try await app.api.personalLogin(passphrase: input)
            app.signIn(token: response.token, user: response.user)
            await app.refreshVehicles()
            app.showToast(response.user.nickname.isEmpty ? "已登录，点昵称可以设置名字" : "已登录")
        } catch {
            app.showToast("登录失败：\(error.userMessage)")
        }
    }

    private func developmentLogin() async {
        do {
            let response = try await app.api.developmentLogin(code: developmentCode)
            app.signIn(token: response.token, user: response.user)
            await app.refreshVehicles()
            app.showToast("已登录（开发）")
        } catch {
            app.showToast("开发登录失败：\(error.userMessage)")
        }
    }
    #endif

    private func saveNickname() async {
        let value = nickname.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let user = app.user, !value.isEmpty, value != user.nickname else {
            nickname = app.user?.nickname ?? ""
            return
        }
        do {
            app.updateUser(try await app.api.updateProfile(nickname: String(value.prefix(20))))
            app.showToast("昵称已更新")
        } catch {
            nickname = user.nickname
            if !error.isSessionExpired { app.showToast("昵称更新失败") }
        }
    }

    private func updateAvatar(_ item: PhotosPickerItem) async {
        guard let data = try? await item.loadTransferable(type: Data.self),
              let image = UIImage(data: data),
              let jpeg = ImageTools.avatarJPEG(from: image) else {
            app.showToast("读取照片失败")
            return
        }
        updatingAvatar = true
        defer { updatingAvatar = false }
        do {
            let photo = try await app.api.uploadImage(jpeg, filename: "avatar-\(UUID().uuidString).jpg")
            app.updateUser(try await app.api.updateProfile(avatarUrl: photo.uploadedUrl))
            app.showToast("头像已更新")
        } catch {
            if !error.isSessionExpired { app.showToast("头像更新失败") }
        }
    }

    // MARK: - 注销

    private func deleteAccount() async {
        guard let user = app.user else { return }
        deleting = true
        defer { deleting = false }
        var authorizationCode: String?
        if user.id.hasPrefix("apple:") {
            // 再确认一次 Apple 登录：拿新的授权码给服务端撤销 Apple 授权。
            do {
                authorizationCode = try await reauthorization.run(nonce: AppleNonce.make()).authorizationCode
            } catch AppleSignInError.canceled {
                app.showToast("已取消注销")
                return
            } catch {
                app.showToast("Apple 确认失败，请重试")
                return
            }
        }
        do {
            try await app.api.deleteAccount(authorizationCode: authorizationCode)
            app.signOut()
            app.showToast("账号已注销")
        } catch {
            app.showToast("注销失败：\(error.userMessage)")
        }
    }
}

/// 隐私说明：App 收集哪些数据、做什么用。
struct PrivacyView: View {
    var body: some View {
        List {
            Section("我们会用到的信息") {
                item("位置", "你选择的目的地和当前位置，用来查找附近停车场、计算步行和驾车路线距离。位置只在查询时发送，不会保存到你的账号。")
                item("Apple 账号标识", "通过 Apple 登录时，我们只获得一个匿名的用户标识，用来识别你的账号；不会拿到你的 Apple ID 密码。")
                item("头像和昵称", "用于标记你分享的停车场信息来源。")
                item("车辆车牌", "用于区分燃油车和新能源车的停车价格，只有你自己能看到。")
                item("照片", "你拍摄或选择的停车场收费牌、入口照片会上传并公开展示在停车场详情里，也会交给识别服务自动读取收费规则。请不要拍到人脸或他人车牌。")
                item("评价和反馈", "你对停车场信息的点赞、踩和反馈，用于计算可信度和提醒上报人更新。")
            }
            Section("你的控制权") {
                Text("在「我的」里可以随时修改头像昵称、删除车辆、删除自己分享的停车场。注销账号会删除你的车辆、评价、反馈和头像昵称；你分享的停车场会保留，但不再显示你的身份。")
                    .font(.subheadline)
            }
            Section("不会做的事") {
                Text("不追踪你在其他 App 和网站上的行为，不出售你的信息，不在 App 内展示广告。")
                    .font(.subheadline)
            }
        }
        .navigationTitle("隐私说明")
        .navigationBarTitleDisplayMode(.inline)
    }

    private func item(_ title: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(title).font(.subheadline.weight(.semibold))
            Text(text).font(.footnote).foregroundStyle(.secondary)
        }
        .padding(.vertical, 2)
    }
}
