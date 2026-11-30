import SwiftUI
import UIKit

@MainActor
struct SessionView: View {
    @ObservedObject var session: SessionStore
    @ObservedObject var macLocation: MacLocationSharing
    @ObservedObject var voice: VoiceNavigator
    @StateObject private var buttons = PortableButtonFlow()
    @Environment(\.scenePhase) private var phase

    var body: some View {
        NavigationStack {
            Form {
                VoiceNavigationPanel(voice: voice)
                LanguagePanel()
                PortableDestinationPanel(session: session, ble: session.ble,
                                         places: buttons.places, speech: buttons.speech,
                                         buttonStatus: buttons.status, microphoneTaken: voice.listening)
                MacLocationPanel(sharing: macLocation)
                DevicePanel(ble: session.ble, location: session.location, connect: session.connect)
                Section(L("导航会话", "Navigation session")) {
                    LabeledContent(L("状态", "State"), value: session.state)
                    LabeledContent(L("路线版本", "Route version"), value: String(session.routeVersion))
                    LabeledContent(L("位置", "Position"), value: session.quality)
                    LabeledContent("Wi-Fi", value: session.wifi)
                    LabeledContent(L("路线服务", "Route service"), value: session.mcp)
                    Text(session.notice).accessibilityAddTraits(.updatesFrequently)
                    HStack {
                        Button(L("暂停", "Pause"), action: session.pause).disabled(!session.active)
                        Spacer()
                        Button(L("继续", "Resume"), action: session.resume).disabled(!session.active)
                    }
                    Button(L("重播当前提示", "Repeat the current prompt"), action: session.repeatPrompt).disabled(!session.active)
                    Button(L("确认当前路口或入口", "Confirm this junction or entrance"), action: session.confirm).disabled(!session.active)
                        .accessibilityHint(L("确认当前有效的路口、过街或入口提示", "Confirms the current junction, crossing or entrance prompt"))
                    Button(L("结束导航", "End navigation"), role: .destructive, action: session.cancel).disabled(!session.active)
                }
                Section(L("会话记录", "Session log")) {
                    ShareLink(item: session.log.url) { Label(L("导出导航记录", "Export navigation log"), systemImage: "square.and.arrow.up") }
                        .accessibilityLabel(L("导出导航会话记录", "Export the navigation session log"))
                }
            }
            .navigationTitle(L("步行导航", "Walk Navigation"))
        }
        .onAppear(perform: connectButtons)
        .onDisappear {
            session.onPhysicalButton = nil
            session.onNavigationFeedback = nil
            buttons.cancel()
            UIApplication.shared.isIdleTimerDisabled = false
        }
        .onChange(of: phase) { _, next in
            UIApplication.shared.isIdleTimerDisabled = next == .active
            if next == .background { buttons.cancel() }
        }
    }

    private func connectButtons() {
        let flow = buttons
        let store = session
        flow.onConfirm = { [weak store] place in
            if let destination = place.wireDestination {
                store?.start(to: destination)
            }
        }
        store.onPhysicalButton = { [weak flow] key in flow?.handle(key.rawValue) }
        store.onNavigationFeedback = { [weak flow] in flow?.receiveNavigationFeedback($0) }
        flow.onDiagnostic = { [weak store] stage in store?.log.write("portable_stage", stage) }
        Task { @MainActor [weak store] in
            let ready = await GrokDestinationInterpreter.shared.prepareCredentials()
            store?.log.write("grok_configuration", ready ? "ready" : "local")
        }
        UIApplication.shared.isIdleTimerDisabled = phase == .active
    }
}

@MainActor
private struct PortableDestinationPanel: View {
    private struct PendingDestination {
        let destination: Destination
        let displayName: String
        let address: String
    }

    @ObservedObject var session: SessionStore
    @ObservedObject var ble: BLECentral
    @ObservedObject var places: PortablePlaceSearch
    @ObservedObject var speech: PortableSpeech
    let buttonStatus: String
    /// The hands-free guidance holds the microphone: a second recording would cut it off.
    let microphoneTaken: Bool
    @State private var query = ""
    @State private var pending: PendingDestination?
    @State private var confirming = false

    var body: some View {
        Section(L("目的地", "Destination")) {
            Text(L("K2 录音 · K3 下一项 · K1 确认", "K2 record · K3 next · K1 confirm"))
                .font(.footnote)
            if !buttonStatus.isEmpty {
                Text(buttonStatus).accessibilityAddTraits(.updatesFrequently)
            }
            TextField(L("输入目的地", "Type a destination"), text: $query)
                .submitLabel(.search)
                .onSubmit(search)
            Button(L("准备语音权限", "Prepare voice permissions"), action: speech.preparePermissions)
                .disabled(speech.listening || speech.working || session.active || microphoneTaken)
            Button(speech.listening ? L("结束录音", "Stop recording") : L("说出目的地", "Say the destination")) {
                speech.toggle { text in
                    query = text
                    search()
                }
            }
            .disabled((speech.working && !speech.listening) || session.active || microphoneTaken)
            .accessibilityHint(L("说出地名后，再次轻点以结束录音", "Say the place, then tap again to stop recording"))
            if !speech.status.isEmpty {
                Text(speech.status).accessibilityAddTraits(.updatesFrequently)
            }
            Button(L("搜索地点", "Search places"), action: search)
                .disabled(query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || speech.listening || session.active)
            if !places.status.isEmpty {
                Text(places.status).accessibilityAddTraits(.updatesFrequently)
            }
            ForEach(places.candidates) { place in
                Button {
                    guard let destination = place.wireDestination else { return }
                    propose(destination, displayName: place.name, address: place.address)
                } label: {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(place.name)
                        if !place.address.isEmpty {
                            Text(place.address).font(.subheadline).foregroundStyle(.secondary)
                        }
                        if let distance = place.distanceMeters, distance.isFinite, distance >= 0 {
                            Text(distance < 1000 ? L("直线距离约 \(Int(distance.rounded())) 米", "about \(Int(distance.rounded())) metres in a straight line")
                                 : L("直线距离约 \(String(format: "%.1f", distance / 1000)) 公里",
                                     "about \(String(format: "%.1f", distance / 1000)) km in a straight line"))
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
                .disabled(session.active || speech.listening)
                .accessibilityHint(L("核对地点后确认开始导航", "Check the place, then confirm to start navigation"))
            }
            DisclosureGroup(L("使用坐标", "Use coordinates")) {
                TextField(L("目的地名称", "Destination name"), text: $session.destinationName)
                TextField(L("经度", "Longitude"), text: $session.longitude)
                    .keyboardType(.decimalPad)
                    .accessibilityLabel(L("目的地 WGS84 经度", "Destination longitude, WGS84"))
                TextField(L("纬度", "Latitude"), text: $session.latitude)
                    .keyboardType(.decimalPad)
                    .accessibilityLabel(L("目的地 WGS84 纬度", "Destination latitude, WGS84"))
                Button(L("确认坐标", "Confirm coordinates")) {
                    guard let destination = session.destination else { return }
                    propose(destination, displayName: destination.name, address: "")
                }
                .disabled(session.destination == nil || session.active)
            }
        }
        .confirmationDialog(L("确认导航目的地", "Confirm the destination"), isPresented: $confirming, titleVisibility: .visible, presenting: pending) { target in
            Button(L("开始导航", "Start navigation")) { session.start(to: target.destination) }
                .disabled(!ble.ready || !session.bound || session.active)
        } message: { target in
            Text([target.displayName, target.address, ble.ready && session.bound ? "" : L("请先连接已绑定的导航设备", "Connect the paired navigation device first")]
                .filter { !$0.isEmpty }.joined(separator: "\n"))
        }
    }

    private func search() {
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !speech.listening, !session.active else { return }
        places.search(query)
    }

    private func propose(_ destination: Destination, displayName: String, address: String) {
        pending = PendingDestination(destination: destination, displayName: displayName, address: address)
        confirming = true
    }
}

private struct VoiceNavigationPanel: View {
    @ObservedObject var voice: VoiceNavigator
    @State private var typed = ""

    var body: some View {
        Section(L("手机语音导航", "Voice navigation on the phone")) {
            Toggle(L("听「嘿，阿帕次」", "Listen for \"Hey APT\""), isOn: Binding(get: { voice.enabled },
                                                set: { $0 ? voice.enable() : voice.disable() }))
            Text(voice.status).accessibilityAddTraits(.updatesFrequently)
            if !voice.heard.isEmpty {
                LabeledContent(L("听到", "Heard"), value: voice.heard)
            }
            if !voice.instruction.isEmpty {
                Text(voice.instruction).font(.headline).accessibilityAddTraits(.updatesFrequently)
            }
            if voice.navigating, !voice.progress.isEmpty {
                LabeledContent(L("还剩", "Left"), value: voice.progress)
            }
            TextField(L("也可以输入：去最近的地铁站", "Or type: the nearest MTR station"), text: $typed)
                .submitLabel(.go)
                .onSubmit {
                    voice.submit(typed)
                    typed = ""
                }
            if voice.navigating {
                Button(L("停止导航", "Stop navigation"), role: .destructive) { voice.submit(L("停止导航", "Stop navigation")) }
            }
            Text(L("说「嘿，阿帕次，我想去最近的地铁站」开始步行导航。途中可以说「嘿，阿帕次，还有多远」「下一步怎么走」「再说一遍」「停止导航」。开启后可以锁屏放进口袋。演示手杖时请关掉，否则手机和手杖会同时应答。", "Say \"Hey APT, take me to the nearest MTR station\" to start walking navigation. On the way you can say \"Hey APT, how far is it\", \"what's next\", \"say that again\" or \"stop navigation\". Once it is on you can lock the screen and pocket the phone. Turn it off while demonstrating the cane, or phone and cane both answer."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

/// English or Chinese for everything the app shows, hears and says. Apple Maps reads the
/// language when the app starts, so a change is complete after the app has been reopened.
private struct LanguagePanel: View {
    @State private var language = AppLanguage.current
    @State private var changed = false

    var body: some View {
        Section(language.pick("语言", "Language")) {
            Picker(language.pick("语言", "Language"), selection: $language) {
                Text("English").tag(AppLanguage.english)
                Text("中文").tag(AppLanguage.chinese)
            }
            .pickerStyle(.segmented)
            .onChange(of: language) { _, next in
                AppLanguage.current = next
                AppLanguage.applyToSystem()
                changed = true
            }
            if changed || !AppLanguage.systemMatches {
                Text(language.pick("请重新打开 App 以应用语言设置。", "Reopen the app to apply your language setting."))
                    .font(.footnote)
                    .foregroundStyle(.secondary)
            }
        }
    }
}

private struct MacLocationPanel: View {
    @ObservedObject var sharing: MacLocationSharing

    var body: some View {
        Section(L("向手杖共享定位", "Share location with the cane")) {
            if let host = sharing.pairedHost {
                LabeledContent(L("手杖主机", "Cane host"), value: host)
            }
            Text(sharing.status).accessibilityAddTraits(.updatesFrequently)
            if sharing.sharing {
                Button(L("停止共享", "Stop sharing"), role: .destructive, action: sharing.stop)
            } else {
                SecureField(L("配对链接", "Pairing link"), text: $sharing.pairingLink)
                    .textInputAutocapitalization(.never)
                    .autocorrectionDisabled()
                Button(L("开始共享", "Start sharing"), action: sharing.start)
                    .disabled(sharing.pairingLink.isEmpty && sharing.pairedHost == nil)
            }
            Text(L("开始共享后可以切到后台或锁屏，手杖会持续收到 iPhone 的位置。配对会记在本机，下次打开 App 自动开始共享。", "Once sharing has started you can leave the app or lock the screen: the cane keeps receiving the iPhone's position. The pairing is remembered, and sharing starts again when you open the app."))
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }
}

private struct DevicePanel: View {
    @ObservedObject var ble: BLECentral
    @ObservedObject var location: LocationService
    let connect: (NavigationPeripheral) -> Void

    var body: some View {
        Section(L("设备与定位", "Device and location")) {
            LabeledContent(L("蓝牙", "Bluetooth"), value: ble.connection)
            LabeledContent(L("定位权限", "Location permission"), value: location.authorization)
            LabeledContent(L("精确定位", "Precise location"), value: location.precise ? L("已启用", "On") : L("请开启精确位置", "Turn on precise location"))
            Button(L("更新定位授权", "Update location permission"), action: location.authorize)
                .accessibilityLabel(L("更新定位与精确位置授权", "Update location and precise location permission"))
            Button(L("搜索导航设备", "Search for the navigation device"), action: ble.scan)
                .accessibilityLabel(L("搜索附近导航设备", "Search for navigation devices nearby"))
            if ble.boundPeripheralID == nil {
                Text(L("首次绑定：将导航设备通过 USB 连接电脑，在电脑终端开启 60 秒配对窗口，再选择下方设备。核对 iPhone 系统弹窗与 USB 终端的六位数字，一致后在两端确认。", "First pairing: connect the navigation device to a computer by USB, open the 60-second pairing window in the computer's terminal, then choose the device below. Compare the six digits in the iPhone prompt and in the USB terminal, and confirm on both when they match."))
                    .font(.footnote)
            }
            ForEach(ble.devices) { device in
                let label = ble.boundPeripheralID == device.id ? L("连接 \(device.name)", "Connect \(device.name)") : L("连接并绑定 \(device.name)", "Connect and pair \(device.name)")
                Button { connect(device) } label: {
                    VStack(alignment: .leading) {
                        Text(label)
                        Text(L("信号 \(device.rssi) dBm", "Signal \(device.rssi) dBm")).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .accessibilityLabel(label)
            }
        }
    }
}
