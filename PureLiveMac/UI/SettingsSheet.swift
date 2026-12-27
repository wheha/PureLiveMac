import SwiftUI

struct SettingsSheet: View {
    @EnvironmentObject private var preferences: AppPreferences
    @Environment(\.dismiss) private var dismiss
    var showsDoneButton: Bool = false

    var body: some View {
        VStack(spacing: 0) {
            if showsDoneButton {
                HStack {
                    Text("设置")
                        .font(.headline)
                    Spacer()
                    Button("完成") { dismiss() }
                        .keyboardShortcut(.defaultAction)
                }
                .padding(.horizontal, 20)
                .padding(.top, 16)
                .padding(.bottom, 8)
            }

            Form {
                Section("外观") {
                    Picker("界面外观", selection: $preferences.appearanceMode) {
                        ForEach(AppearanceMode.allCases) { mode in
                            Text(mode.title).tag(mode)
                        }
                    }
                    .pickerStyle(.segmented)
                    Text("采用经典 macOS Sequoia / iOS 18 原生视觉语言与系统材质，播放画面始终保持沉浸暗色背景。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("直播延迟与缓冲") {
                    Picker("延迟策略", selection: $preferences.latencyProfile) {
                        ForEach(LatencyProfile.allCases) { profile in
                            Text(profile.title).tag(profile)
                        }
                    }
                    .pickerStyle(.segmented)

                    Text(preferences.latencyProfile.summary)
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }

                Section("播放体验") {
                    Toggle("默认铺满画面（裁剪黑边）", isOn: $preferences.preferredAspectFill)
                    Toggle("进入直播间默认显示实时诊断", isOn: $preferences.showStatsHUD)

                    HStack {
                        Text("默认音量")
                        Slider(
                            value: Binding(
                                get: { Double(preferences.defaultVolume) },
                                set: { preferences.defaultVolume = Float($0) }
                            ),
                            in: 0...1
                        )
                        Text("\(Int((preferences.defaultVolume * 100).rounded()))%")
                            .font(.caption.monospacedDigit())
                            .foregroundStyle(.secondary)
                            .frame(width: 38, alignment: .trailing)
                    }
                }

                Section("硬件解码与功耗") {
                    LabeledContent("视频管线") {
                        Text("VideoToolbox · 直出合成")
                            .foregroundStyle(.secondary)
                    }
                    LabeledContent("画质策略") {
                        Text("自动选择账号可用最高画质")
                            .foregroundStyle(.secondary)
                    }
                    Text("FLV 直播流由原生解复用与 VideoToolbox 硬件解码直接送显，避免软件解码与多余纹理拷贝；后台诊断仅在开启浮层时按需采样。")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
            }
            .formStyle(.grouped)
        }
        .frame(width: 480, height: showsDoneButton ? 470 : 420)
    }
}
