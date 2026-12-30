import SwiftUI

struct RailScroll: Equatable {
    var offset: CGFloat = 0
    var fraction: CGFloat = 1
    init() {}
    init(_ value: ScrollGeometry) {
        let viewport = value.containerSize.height
        let size = max(1, value.contentSize.height)
        fraction = min(1, viewport / size)
        offset = min(1, max(0, (value.contentOffset.y + value.contentInsets.top) / max(1, size - viewport)))
    }
}

struct RailIndicator: View {
    let progress: RailScroll
    @State private var visible = false
    var body: some View {
        GeometryReader { view in
            let size = max(22, view.size.height * progress.fraction)
            Capsule().fill(.secondary.opacity(0.52)).frame(width: 3, height: size)
                .offset(y: progress.offset * (view.size.height - size))
        }
        .frame(width: 4).allowsHitTesting(false)
        .opacity(visible && progress.fraction < 1 ? 1 : 0)
        .task(id: progress) {
            visible = true
            try? await Task.sleep(for: .milliseconds(850))
            if !Task.isCancelled { withAnimation(.easeOut(duration: 0.2)) { visible = false } }
        }
    }
}

struct Rail: View {
    @EnvironmentObject var app: JarvisStore
    @Environment(\.colorScheme) var scheme
    @Namespace private var selection
    @ObservedObject private var updater = AppUpdater.shared
    @ObservedObject private var permissions = SystemPermissionStatus.shared
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var hover: SidebarLink?
    @State private var delete: UUID?
    @State private var scroll=RailScroll()
    var body: some View {
        VStack(spacing: 0) {
            // Reserve the left side of the native title bar for the window controls.
            Color.clear.frame(height: 43)
            HStack(spacing: 8) {
                HStack(spacing: 8) {
                    Prism().frame(width: 32, height: 32)
                    Text("Jarvis").font(.system(size: 20, weight: .semibold, design: .rounded))
                        .lineLimit(1).minimumScaleFactor(0.7)
                }
                Spacer(minLength: 0)
                Button {
                    app.editSidebar = true
                } label: {
                    Image(systemName: "ellipsis").font(.system(size: 15, weight: .semibold)).foregroundStyle(
                        .secondary
                    )
                    .frame(width: 26, height: 26).contentShape(Rectangle())
                }.buttonStyle(.plain).help(app.t("编辑侧边栏", "Edit sidebar")).accessibilityLabel(
                    app.t("编辑侧边栏", "Edit sidebar"))
                ToolGlyph("sidebar.left", app.t("收起侧边栏", "Hide sidebar")) { app.collapsed = true }
            }.padding(.horizontal, 7).padding(.bottom, 18)
            if app.needsFirstDream {
                FirstDreamButton(compact:false).padding(.horizontal,5).padding(.bottom,12)
            }
            Button {
                app.showSearch = true
            } label: {
                HStack(spacing: 8) {
                    Image(systemName: "magnifyingglass")
                    Text(app.t("搜索", "Search"))
                    Spacer()
                    Text("⌘ F").font(.system(size: 11, weight: .medium, design: .rounded)).padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 5))
                }.foregroundStyle(.secondary).padding(.horizontal, 12).frame(height: 33)
                    .background(.primary.opacity(0.046), in: RoundedRectangle(cornerRadius: 11))
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.horizontal, 5).padding(.bottom, 19)
            ScrollView {
                VStack(spacing: 0) {
                    VStack(spacing: 2) {
                        ForEach(app.sidebar.visible) { page in
                            let isActive = app.sidebarSelection == page
                            Button {
                                app.navigate(page)
                            } label: {
                                HStack(spacing: 12) {
                                    Image(systemName: page.symbol).font(.system(size: 16, weight: .medium))
                                        .frame(width: 20).foregroundStyle(
                                            page.tint ?? (isActive ? Color.primary : Color.primary.opacity(0.72)))
                                        .accessibilityHidden(true)
                                    Text(page.name(app.english)).font(
                                        .system(size: 14, weight: isActive ? .semibold : .regular))
                                    Spacer()
                                }
                                .padding(.horizontal, 11).frame(height: 34)
                                .background {
                                    if isActive {
                                        RoundedRectangle(cornerRadius: 12).fill(
                                            scheme == .dark ? .white.opacity(0.09) : .black.opacity(0.065)
                                        )

                                        .matchedGeometryEffect(id: "rail", in: selection)
                                    } else if hover == page {
                                        RoundedRectangle(cornerRadius: 12).fill(.primary.opacity(0.045))
                                    }
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(page.name(app.english)))
                            .accessibilityIdentifier(page == .page(.jarvis) ? "rail.newChat" : "rail." + page.id)
                            .tourTarget(.todos, when: page == .todos)
                            .accessibilityAddTraits(isActive ? .isSelected : [])
                            .accessibilityRemoveTraits(isActive ? [] : .isSelected)
                            .onHover { hover = $0 ? page : nil }
                            .contextMenu {
                                Button(app.t("编辑侧边栏…", "Edit sidebar…")) { app.editSidebar = true }
                                if page != .page(.jarvis) {
                                    Button(app.t("从侧边栏移除", "Remove from sidebar")) { app.toggleShortcut(page) }
                                }
                            }
                        }
                    }
                    .animation(reduce ? nil : .smooth(duration: 0.20), value: app.sidebar.visible)
                    Divider().opacity(0.55).padding(.horizontal, 10).padding(.vertical, 20)
                    ChatLibraryView(delete: $delete)
                }.padding(.bottom, 12)
            }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize).overlay(alignment:.trailing){RailIndicator(progress:scroll)}.onScrollGeometryChange(for:RailScroll.self) { RailScroll($0) } action: { _,next in scroll=next }
                .frame(maxHeight: .infinity)
            Divider().opacity(0.4).padding(.horizontal, 10).padding(.bottom, 5)
            Button {
                app.showSettings = true
            } label: {
                HStack(spacing: 10) {
                    IdentityAvatar(size: 34)
                    VStack(alignment: .leading, spacing: 3) {
                        Text(app.userName.isEmpty ? app.t("个人空间", "Personal") : app.userName).font(
                            .system(size: 13, weight: .semibold)
                        ).lineLimit(1).truncationMode(.middle)
                        if let state = permissions.snapshot, permissions.needsReview {
                            Text(state.summary(app.english)).font(.system(size: 11, weight: .medium))
                                .foregroundStyle(.orange).lineLimit(1).minimumScaleFactor(0.82)
                        } else {
                            Text(app.account?.signedIn == true
                                 ? "Codex · " + (app.account?.plan?.capitalized ?? app.t("已登录", "Signed in"))
                                 : app.t("账户设置", "Account"))
                                .font(.system(size: 11)).foregroundStyle(.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    if [.waiting, .available, .failed].contains(updater.state) {
                        Image(systemName: "arrow.down.circle.fill").foregroundStyle(app.accent)
                            .help(app.t("查看软件更新", "Review software update"))
                    }
                    Image(systemName: "gearshape").font(.system(size: 15)).foregroundStyle(.secondary)
                        .overlay(alignment: .topTrailing) { SettingsPermissionBadge().offset(x: 6, y: -5) }
                }.padding(.horizontal, 10).frame(height: 50).contentShape(Rectangle())
            }.buttonStyle(.plain).help(app.t("个人空间与设置", "Personal space & settings"))
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
        .background {
            // A continuous surface behind the title bar avoids the old floating rim crossing the traffic lights.
            Rectangle().fill(.ultraThinMaterial)
                .overlay(Color(white: scheme == .dark ? 0.116 : 0.957).opacity(0.87))
                .ignoresSafeArea(.container, edges: .top)
        }
        .overlay(alignment: .trailing) { Rectangle().fill(.primary.opacity(0.065)).frame(width: 1) }
        .alert(
            app.t("删除这段对话？", "Delete this chat?"),
            isPresented: Binding(get: { delete != nil }, set: { if !$0 { delete = nil } })
        ) {
            Button(app.t("取消", "Cancel"), role: .cancel) {}
            Button(app.t("删除", "Delete"), role: .destructive) { if let delete { app.removeChat(delete) } }
        }
    }
}
