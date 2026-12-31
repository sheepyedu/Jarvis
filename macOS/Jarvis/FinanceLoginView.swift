import AppKit
import SwiftUI

/// One scene, with no workspace (including its sheets) in the locked view tree.
struct FinanceLoginWindow<Model: FinanceLoginModel, Desk: View>: View {
    @ObservedObject var session: Model
    @EnvironmentObject private var app: JarvisStore
    @ViewBuilder let desk: () -> Desk

    var body: some View {
        Group {
            if let account = session.desktopAccount {
                desk()
                    .environment(\.financeAccount, account)
                    .onAppear { prepareDesktop() }
            } else {
                FinanceLoginView(session: session)
                    .progressViewStyle(DeskProgressStyle())
            }
        }
        .background {
            FinanceWindowEvents {
                if session.state.canCancelLogin { session.cancel() }
            } onReveal: {
                session.checkDeadline()
            }
        }
    }

    private func prepareDesktop() {
        guard session.state.hasDesktopAccess else { return }
        if let week = ReportWeek.history(home: app.home).first { app.offerReport(week, at: Date()) }
        app.prepareFirstDream()
        if app.dreamDay == nil, let receipt = DreamShowcase.load(app.home) {
            let key = "jarvis.replay.opened." + DreamHistory.stamp(receipt.day)
            guard !UserDefaults.standard.bool(forKey: key) else { return }
            app.dreamDay = receipt.day
            app.mode = .dream
            UserDefaults.standard.set(true, forKey: key)
        }
    }
}

/// Observe only the desk window. Removing a child view or dismissing a sheet
/// must not cancel a browser flow. A minimized desk can return without a new scene.
private struct FinanceWindowEvents: NSViewRepresentable {
    let onClose: () -> Void
    let onReveal: () -> Void

    final class Observer: NSView {
        var close: (() -> Void)?
        var reveal: (() -> Void)?

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            let center = NotificationCenter.default
            center.removeObserver(self, name: NSWindow.willCloseNotification, object: nil)
            center.removeObserver(self, name: NSWindow.didBecomeKeyNotification, object: nil)
            guard let window else { return }
            center.addObserver(self, selector: #selector(closing), name: NSWindow.willCloseNotification, object: window)
            center.addObserver(self, selector: #selector(showing), name: NSWindow.didBecomeKeyNotification, object: window)
        }
        @objc private func closing(_ note: Notification) { close?() }
        @objc private func showing(_ note: Notification) { reveal?() }
    }

    func makeNSView(context: Context) -> Observer { Observer() }
    func updateNSView(_ view: Observer, context: Context) {
        view.close = onClose
        view.reveal = onReveal
    }
}

struct FinanceLoginView<Model: FinanceLoginModel>: View {
    @ObservedObject var session: Model
    @EnvironmentObject private var app: JarvisStore

    var body: some View {
        let state = session.state
        ZStack {
            DeskBackground()
            ViewThatFits(in: .vertical) {
                signInContent(state)
                DeskScrollView { signInContent(state).frame(maxWidth: .infinity) }
            }
            .padding(.top, 36).padding(.bottom, 20)
        }
        .overlay(alignment: .topTrailing) { languagePicker }
        .tint(app.accent).frame(minWidth: 320, minHeight: 340)
    }

    private func signInContent(_ state: FinanceLoginState) -> some View {
        VStack(spacing: 0) {
            Image(nsImage: NSApp.applicationIconImage)
                .resizable().interpolation(.high).frame(width: 72, height: 72)
                .accessibilityHidden(true)
            Text(app.t("欢迎使用 MemoraX Work", "Welcome to MemoraX Work"))
                .deskFont(.system(size: 25, weight: .bold)).padding(.top, 10)
                .accessibilityAddTraits(.isHeader)
            message(state)
                .deskFont(.system(size: 14)).multilineTextAlignment(.center)
                .fixedSize(horizontal: false, vertical: true).padding(.top, 10)
            #if DEBUG
            if FinanceConfig.current?.isTrial == true {
                Text(app.t("联调版退出应用后需重新登录。", "Sign in again after quitting this test build."))
                    .deskFont(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 8)
            }
            #endif
            control(state).padding(.top, 20)
            if state.canEnterGuest {
                if session.signInAvailable {
                    guestButton(state)
                        .deskButtonCursors(.link).padding(.top, 14)
                }
                Text(app.t("游客与登录账号共用本机数据", "Guests and signed-in accounts share data on this Mac."))
                    .deskFont(.caption).foregroundStyle(.secondary).multilineTextAlignment(.center)
                    .fixedSize(horizontal: false, vertical: true).padding(.top, 6)
            } else if state.canCancelLogin {
                Button(app.t("取消登录", "Cancel sign-in")) {
                    if session.state == state { session.cancel() }
                }
                .deskButtonCursors(.link).keyboardShortcut(.cancelAction)
                .accessibilityIdentifier("finance.cancel").padding(.top, 14)
            }
        }
        .frame(maxWidth: 360).padding(.horizontal, 24)
    }

    private func guestButton(_ state: FinanceLoginState) -> some View {
        Button(app.t("以游客身份使用", "Continue as guest")) {
            if session.state == state { session.enterGuest() }
        }
        .accessibilityIdentifier("finance.guest")
    }

    private var languagePicker: some View {
        DeskMenu(indicator: true) {
            DeskMenuChoice("简体中文", selected: !app.english) { app.english = false }
            DeskMenuChoice("English", selected: app.english) { app.english = true }
        } label: {
            Label(app.t("简体中文", "English"), deskIcon: "globe")
        }
        .fixedSize().foregroundStyle(.secondary)
        .accessibilityLabel(app.t("界面语言", "Language")).accessibilityValue(app.t("简体中文", "English"))
        .accessibilityIdentifier("finance.language").padding(.trailing, 18).padding(.top, 8)
    }

    @ViewBuilder private func message(_ state: FinanceLoginState) -> some View {
        switch state {
        case .waiting:
            Text(app.t("授权完成后，MemoraX Work 会自动回到前台。", "MemoraX Work will return to the foreground after authorization.")).foregroundStyle(.secondary)
        case .failed(.configuration, _):
            Text(FinanceFailure.configuration.message(english: app.english)).foregroundStyle(.secondary)
        case let .failed(reason, _):
            Text(reason.message(english: app.english)).foregroundStyle(.red)
                .accessibilityIdentifier("finance.error")
        default:
            Text(app.t("使用 MemoraX 账号登录", "Sign in with your MemoraX account")).foregroundStyle(.secondary)
        }
    }

    @ViewBuilder private func control(_ state: FinanceLoginState) -> some View {
        switch state {
        case .failed(.configuration, _):
            guestButton(state)
                .buttonStyle(.deskPrimary).controlSize(.large).keyboardShortcut(.defaultAction)
        case .signedOut, .failed:
            Button { session.performLoginAction(for: state) } label: {
                Text(actionLabel(state)).deskFont(.system(size: 15, weight: .semibold))
                    .frame(maxWidth: .infinity, minHeight: 44)
            }
            .buttonStyle(LoginActionStyle(accent: app.accent))
            .keyboardShortcut(.defaultAction).frame(maxWidth: 306)
            .accessibilityIdentifier("finance.primary")
        default:
            HStack(spacing: 9) {
                ProgressView().controlSize(.small)
                Text(progressLabel(state)).deskFont(.system(size: 14, weight: .semibold))
            }
            .foregroundStyle(.secondary).frame(maxWidth: 306, minHeight: 44)
            .background(.quaternary, in: .rect(cornerRadius: 12))
            .accessibilityElement(children: .combine).accessibilityIdentifier("finance.progress")
        }
    }

    private func actionLabel(_ state: FinanceLoginState) -> String {
        switch state {
        case .failed(_, .verify): return app.t("重试核对账号", "Retry verification")
        case .failed(_, .restore): return app.t("重试恢复", "Retry restoring session")
        case .failed(_, .logout): return app.t("重试退出", "Retry sign-out")
        default: return app.t("在浏览器中登录", "Sign in with browser")
        }
    }

    private func progressLabel(_ state: FinanceLoginState) -> String {
        switch state {
        case .waiting: return app.t("请在浏览器中确认…", "Confirm in your browser…")
        case .verifying: return app.t("正在核对账号…", "Verifying account…")
        case .signingOut: return app.t("正在退出登录…", "Signing out…")
        default: return app.t("正在恢复登录…", "Restoring session…")
        }
    }
}

private struct LoginActionStyle: ButtonStyle {
    let accent: Color
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.foregroundStyle(.white)
            .background(accent.opacity(configuration.isPressed ? 0.76 : 1), in: .rect(cornerRadius: 12))
            .contentShape(.rect(cornerRadius: 12))
            .deskHandCursor()
    }
}
