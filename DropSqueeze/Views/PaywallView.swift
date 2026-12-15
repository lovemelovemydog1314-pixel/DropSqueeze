import AppKit
import StoreKit
import SwiftUI

struct PaywallView: View {
    @ObservedObject var model: AppModel
    @ObservedObject private var l10n = LocalizationManager.shared
    @ObservedObject var purchaseManager: PurchaseManager
    let onClose: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var glowPulse = false
    @State private var isRestoreHovered = false

    private var request: PaywallRequest? { model.paywallRequest }

    var body: some View {
        VStack(spacing: 14) {
            // Hero Brand Badge
            ZStack {
                Circle()
                    .fill(Color.accentColor.opacity(glowPulse ? 0.28 : 0.16))
                    .frame(width: 68, height: 68)
                    .scaleEffect(glowPulse ? 1.12 : 0.96)
                    .blur(radius: 10)

                Circle()
                    .fill(
                        LinearGradient(
                            colors: [Color.accentColor, Color.accentColor.opacity(0.7)],
                            startPoint: .topLeading,
                            endPoint: .bottomTrailing
                        )
                    )
                    .frame(width: 48, height: 48)
                    .overlay(
                        Circle()
                            .strokeBorder(Color.white.opacity(0.32), lineWidth: 0.75)
                    )
                    .shadow(color: Color.accentColor.opacity(0.4), radius: 8, y: 3)

                Image(systemName: purchaseManager.isPro ? "checkmark.seal.fill" : "sparkles")
                    .font(.system(size: 22, weight: .heavy))
                    .foregroundStyle(.white)
            }
            .onAppear {
                guard !reduceMotion else { return }
                withAnimation(.easeInOut(duration: 2.8).repeatForever(autoreverses: true)) {
                    glowPulse = true
                }
            }

            // Headline
            VStack(spacing: 4) {
                Text(purchaseManager.isPro ? L10n.tr("DropSqueeze Pro 已解锁") : (request?.reason.localizedTitle ?? L10n.tr("解锁 DropSqueeze Pro")))
                    .font(.system(size: 18, weight: .heavy, design: .rounded))
                    .multilineTextAlignment(.center)

                Text(purchaseManager.isPro ? L10n.tr("感谢支持！所有 Pro 规则、无限自动压缩与多文件夹监控已全部启用。") : (request.map { L10n.tr($0.reason.detail) } ?? L10n.tr("无限静默压缩、平台硬指标预设、Vision OCR 提取与多文件夹实时监控。")))
                    .font(.system(size: 11.5))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                    .padding(.horizontal, 10)
            }

            if !purchaseManager.isPro {
                // Weekly Savings Banner
                HStack(spacing: 8) {
                    Image(systemName: "arrow.down.right.and.arrow.up.left")
                        .font(.system(size: 12, weight: .bold))
                        .foregroundStyle(Color.accentColor)
                    Text(L10n.tr("本周已为你累计节省"))
                        .font(.system(size: 11, weight: .medium))
                    Spacer()
                    Text(model.formattedSize(request?.weeklySavedBytes ?? model.weeklySavedBytes))
                        .font(.system(size: 13, weight: .heavy, design: .rounded))
                        .monospacedDigit()
                        .contentTransition(.numericText())
                        .foregroundStyle(Color.accentColor)
                }
                .padding(.horizontal, 12)
                .padding(.vertical, 9)
                .background(Color.accentColor.opacity(0.11), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(Color.accentColor.opacity(0.28), lineWidth: 0.75)
                )

                // Feature Highlights
                featureHighlightsGrid

                // Product Options List
                productOptions

                if !purchaseManager.products.isEmpty, let status = purchaseManager.statusMessage {
                    Text(status)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                // Restore Button
                Button {
                    Task { await purchaseManager.restorePurchases() }
                } label: {
                    Text(L10n.tr("恢复先前购买"))
                        .font(.system(size: 11, weight: .medium))
                        .underline(isRestoreHovered)
                        .foregroundStyle(isRestoreHovered ? Color.primary : Color.secondary)
                }
                .buttonStyle(.tactile)
                .onHover { hovering in
                    withAnimation(DesignTokens.quickSpring) {
                        isRestoreHovered = hovering
                    }
                }
                .disabled(purchaseManager.isPurchasing)

                if purchaseManager.products.contains(where: { $0.type == .autoRenewable }) {
                    Text(L10n.tr("订阅将按 App Store 页面周期自动续费，可在 Apple ID 订阅管理中随时取消。"))
                        .font(.system(size: 9.5))
                        .foregroundStyle(.secondary)
                        .multilineTextAlignment(.center)
                }

                // Legal links
                HStack(spacing: 12) {
                    if let termsURL = URL(string: "https://www.apple.com/legal/internet-services/itunes/dev/stdeula/") {
                        Link(L10n.tr("使用条款 (EULA)"), destination: termsURL)
                    }
                    Text("·").foregroundStyle(.tertiary)
                    Button(L10n.tr("隐私安全声明")) { model.requestPrivacyPolicy() }
                        .buttonStyle(.plain)
                        .foregroundStyle(Color.accentColor)
                }
                .font(.system(size: 10))

                #if DEBUG
                if !PurchaseManager.isRunningUnderTests {
                    Button {
                        purchaseManager.isDebugProOverrideEnabled = true
                    } label: {
                        HStack(spacing: 5) {
                            Image(systemName: "hammer.fill")
                                .font(.system(size: 9.5, weight: .semibold))
                            Text(L10n.tr("Debug: 模拟解锁 Pro"))
                                .font(.system(size: 10.5, weight: .semibold))
                        }
                        .foregroundStyle(Color.orange)
                        .padding(.horizontal, 10)
                        .padding(.vertical, 5)
                        .background(Color.orange.opacity(0.12), in: Capsule())
                        .overlay(
                            Capsule()
                                .strokeBorder(Color.orange.opacity(0.4), lineWidth: 0.75)
                        )
                    }
                    .buttonStyle(.tactile)
                }
                #endif
            } else {
                Spacer()
                Button(L10n.tr("完成")) { onClose() }
                    .buttonStyle(.softSurface(prominent: true, size: .regular))
            }
        }
        .padding(22)
        .frame(width: 440)
        .onExitCommand(perform: onClose)
        .task(id: model.paywallRequest?.id) {
            guard model.paywallRequest != nil else { return }
            await purchaseManager.loadProducts()
            await purchaseManager.refreshEntitlements()
        }
    }

    // MARK: - Feature Highlights Grid

    private var featureHighlightsGrid: some View {
        HStack(spacing: 8) {
            featurePill(title: L10n.tr("无限静默压缩"), icon: "infinity")
            featurePill(title: L10n.tr("录屏静音压制"), icon: "speaker.slash.fill")
            featurePill(title: L10n.tr("端侧 OCR 提取"), icon: "text.viewfinder")
            featurePill(title: L10n.tr("多目录自动监控"), icon: "folder.badge.gearshape")
        }
        .fixedSize(horizontal: false, vertical: true)
    }

    private func featurePill(title: String, icon: String) -> some View {
        VStack(spacing: 3) {
            Image(systemName: icon)
                .font(.system(size: 10, weight: .bold))
                .foregroundStyle(Color.accentColor)
            Text(title)
                .font(.system(size: 9, weight: .medium))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .multilineTextAlignment(.center)
                .minimumScaleFactor(0.8)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .padding(.vertical, 6)
        .padding(.horizontal, 3)
        .background(DesignTokens.cardFill, in: RoundedRectangle(cornerRadius: 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 8, style: .continuous)
                .strokeBorder(DesignTokens.cardBorder, lineWidth: 0.75)
        )
    }

    // MARK: - Product Options

    @ViewBuilder
    private var productOptions: some View {
        if purchaseManager.isLoadingProducts {
            ProgressView(L10n.tr("正在读取 App Store 商品…"))
                .font(.system(size: 11))
                .frame(maxWidth: .infinity)
                .padding(.vertical, 12)
        } else if purchaseManager.products.isEmpty {
            VStack(spacing: 8) {
                Text(purchaseManager.statusMessage ?? L10n.tr("当前没有可用的 Pro 商品。"))
                    .font(.system(size: 11))
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.center)
                Button(L10n.tr("重新连接")) { Task { await purchaseManager.retryLoadingProducts() } }
                    .buttonStyle(.softSurface(prominent: true, size: .regular))
                    .disabled(purchaseManager.isPurchasing)
            }
            .frame(maxWidth: .infinity)
            .padding(.vertical, 8)
        } else {
            VStack(spacing: 8) {
                ForEach(purchaseManager.products) { product in
                    PaywallProductCard(
                        product: product,
                        billingDescription: billingDescription(for: product),
                        isDisabled: purchaseManager.isPurchasing
                    ) {
                        Task { await purchaseManager.purchase(product) }
                    }
                }
            }

            if purchaseManager.isPurchasing {
                ProgressView(L10n.tr("正在安全处理购买…"))
                    .font(.system(size: 10))
                    .controlSize(.small)
            }
        }
    }

    private func billingDescription(for product: Product) -> String {
        guard product.type == .autoRenewable else { return L10n.tr("一次性买断，终生使用") }
        guard let period = product.subscription?.subscriptionPeriod else {
            return L10n.tr("自动续费周期以 App Store 商品页面为准")
        }
        switch period.unit {
        case .day:
            return period.value == 1 ? L10n.tr("每天自动续费") : L10n.tr("每 %d 天自动续费", period.value)
        case .week:
            return period.value == 1 ? L10n.tr("每周自动续费") : L10n.tr("每 %d 周自动续费", period.value)
        case .month:
            return period.value == 1 ? L10n.tr("每月自动续费") : L10n.tr("每 %d 个月自动续费", period.value)
        case .year:
            return period.value == 1 ? L10n.tr("每年自动续费") : L10n.tr("每 %d 年自动续费", period.value)
        @unknown default:
            return L10n.tr("自动续费周期以 App Store 商品页面为准")
        }
    }
}

private struct PaywallProductCard: View {
    let product: Product
    let billingDescription: String
    let isDisabled: Bool
    let action: () -> Void
    @State private var isHovered = false

    private var isLifetime: Bool { product.type == .nonConsumable }

    var body: some View {
        Button(action: action) {
            HStack(spacing: 10) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(spacing: 6) {
                        Text(ProProductID.localizedName(product.id) ?? product.displayName)
                            .font(.system(size: 12, weight: .bold))
                        if isLifetime {
                            StatusBadge(title: L10n.tr("终身买断"), color: .accentColor, isSubtle: false)
                        }
                    }
                    Text(ProProductID.localizedDescription(product.id) ?? product.description)
                        .font(.system(size: 10))
                        .foregroundStyle(.secondary)
                        .lineLimit(2)
                    Text(billingDescription)
                        .font(.system(size: 9.5, weight: .medium))
                        .foregroundStyle(.secondary)
                }
                Spacer(minLength: 6)
                Text(product.displayPrice)
                    .font(.system(size: 14, weight: .heavy, design: .rounded))
                    .monospacedDigit()
                    .foregroundStyle(isLifetime ? Color.accentColor : Color.primary)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 10)
            .background {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .fill(
                        isLifetime
                            ? Color.accentColor.opacity(isHovered ? 0.13 : 0.08)
                            : (isHovered ? DesignTokens.cardHoverFill : DesignTokens.cardFill)
                    )
            }
            .overlay {
                RoundedRectangle(cornerRadius: 10, style: .continuous)
                    .strokeBorder(
                        isLifetime
                            ? Color.accentColor.opacity(isHovered ? 0.85 : 0.55)
                            : (isHovered ? DesignTokens.cardHoverBorder : DesignTokens.cardBorder),
                        lineWidth: isLifetime ? 1.25 : 1
                    )
            }
            .shadow(
                color: isLifetime && isHovered ? Color.accentColor.opacity(0.18) : .clear,
                radius: 6,
                y: 2
            )
        }
        .buttonStyle(.tactile)
        .disabled(isDisabled)
        .onHover { hovering in
            withAnimation(DesignTokens.quickSpring) {
                isHovered = hovering
            }
        }
    }
}

@MainActor
final class PaywallWindowController: NSObject, NSWindowDelegate {
    private let window: NSWindow
    private let model: AppModel

    init(model: AppModel) {
        self.model = model
        let window = NSWindow(
            contentRect: NSRect(x: 0, y: 0, width: 440, height: 560),
            styleMask: [.titled, .closable],
            backing: .buffered,
            defer: false
        )
        self.window = window
        super.init()
        window.title = "DropSqueeze Pro"
        window.isReleasedWhenClosed = false
        let hostingController = NSHostingController(rootView: PaywallView(
            model: model,
            purchaseManager: model.purchaseManager,
            onClose: { [weak self] in self?.window.close() }
        ))
        hostingController.sizingOptions = [.intrinsicContentSize]
        window.contentViewController = hostingController
        window.center()
        window.delegate = self
    }

    func show() {
        window.center()
        window.makeKeyAndOrderFront(nil)
        NSApp.activate(ignoringOtherApps: true)
    }

    func windowWillClose(_ notification: Notification) {
        model.dismissPaywall()
    }
}
