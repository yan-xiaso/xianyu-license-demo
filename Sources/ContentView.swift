import SwiftUI
import UIKit

struct ContentView: View {
    @AppStorage("server_url") private var serverURL = "http://127.0.0.1:8787"
    @State private var card = ""
    @State private var busy = false
    @State private var status = "未激活"
    @State private var payload: LicensePayload?
    @State private var errorText: String?
    @State private var deviceID = LicenseService.deviceID

    var body: some View {
        NavigationStack {
            Form {
                Section("服务器") {
                    TextField("http://127.0.0.1:8787", text: $serverURL)
                        .keyboardType(.URL)
                        .textInputAutocapitalization(.never)
                        .autocorrectionDisabled()
                }

                Section("设备") {
                    HStack {
                        Text(deviceID)
                            .font(.footnote.monospaced())
                            .lineLimit(1)
                            .truncationMode(.middle)
                        Spacer()
                        Button("复制") {
                            UIPasteboard.general.string = deviceID
                        }
                    }
                }

                Section("卡密") {
                    TextField("XY-XXXX-XXXX-XXXX-XXXX", text: $card)
                        .textInputAutocapitalization(.characters)
                        .autocorrectionDisabled()
                    Button {
                        Task { await redeem() }
                    } label: {
                        HStack {
                            if busy { ProgressView() }
                            Text(busy ? "兑换中…" : "兑换并保存")
                        }
                    }
                    .disabled(busy || card.trimmingCharacters(in: .whitespaces).isEmpty)
                }

                Section("授权状态") {
                    Text(status)
                    if let p = payload {
                        LabeledContent("模式", value: p.mode)
                        LabeledContent("功能", value: p.features.joined(separator: ", "))
                        LabeledContent("到期", value: expiryText(p))
                        LabeledContent("lic_id", value: p.lic_id)
                    }
                    if let e = errorText {
                        Text(e).foregroundColor(.red)
                    }
                }

                Section {
                    Button("从本地重新校验") { reload() }
                    Button("清除本地 license", role: .destructive) {
                        LicenseService.clearSavedLicense()
                        payload = nil
                        status = "未激活"
                        errorText = nil
                    }
                }

                Section {
                    Text("这是授权链路测试客户端，不包含刷物品面板/MOD 功能。")
                        .font(.footnote)
                        .foregroundColor(.secondary)
                }
            }
            .navigationTitle("License Demo")
            .onAppear { reload() }
        }
    }

    private func expiryText(_ p: LicensePayload) -> String {
        if p.isPermanent { return "永久" }
        guard let date = p.expiryDate else { return "-" }
        return date.formatted(date: .abbreviated, time: .shortened)
    }

    @MainActor
    private func redeem() async {
        busy = true
        errorText = nil
        defer { busy = false }
        do {
            let (p, reused) = try await LicenseService.redeem(server: serverURL, card: card)
            payload = p
            status = reused ? "已激活（重复兑换，返回原 license）" : "已激活"
            card = ""
        } catch {
            errorText = error.localizedDescription
            status = "兑换失败"
        }
    }

    private func reload() {
        guard let token = LicenseService.savedToken() else {
            status = "未激活"
            payload = nil
            return
        }
        do {
            payload = try LicenseService.verify(token: token)
            status = "已激活（本地离线校验通过）"
            errorText = nil
        } catch {
            payload = nil
            status = "本地 license 无效"
            errorText = error.localizedDescription
        }
    }
}
