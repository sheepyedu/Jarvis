import SwiftUI

struct Rail: View {
    @EnvironmentObject var app: JarvisStore
    @Namespace private var selection
    @ObservedObject private var permissions = SystemPermissionStatus.shared
    @Environment(\.accessibilityReduceMotion) private var reduce
    @State private var hover: SidebarLink?
    @State private var delete: UUID?
    @State private var scroll=RailScroll()
    var body: some View {
        VStack(spacing: 0) {
            // Reserve the left side of the native title bar for the window controls.
            HStack(spacing: 0) {
                Spacer(minLength: 100)
                UpdateButton()
            }
            .frame(height: 43)
            .padding(.trailing, 7)
            HStack(spacing: 2) {
                Button {
                    app.openChat()
                } label: {
                    HStack(spacing: 8) {
                        Prism().frame(width: 32, height: 32)
                        Text(app.t("奇异点", "Oddot")).font(.system(size: 21, weight: .semibold))
                            .tracking(-0.6).lineLimit(1).minimumScaleFactor(0.7).foregroundStyle(Aizuri.ink)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityIdentifier("rail.newChat")
                    .help(app.t("回到首页并新建对话", "Home and new chat"))
                    .accessibilityLabel(app.t("回到首页并新建对话", "Home and new chat"))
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
                    Text("⌘ K").font(.system(size: 11, weight: .medium, design: .monospaced)).padding(.horizontal, 4)
                        .padding(.vertical, 2)
                        .background(Aizuri.well, in: .rect(cornerRadius: 4))
                }.foregroundStyle(Aizuri.secondary).padding(.horizontal, 10).frame(height: 34)
                    .printSurface(Aizuri.field, radius: 7)
                    .contentShape(Rectangle())
            }.buttonStyle(.plain).padding(.bottom, 16)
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
                                            isActive ? Aizuri.onAction : (page.tint ?? Aizuri.secondary))
                                        .accessibilityHidden(true)
                                    Text(page.name(app.english)).font(
                                        .system(size: 14, weight: isActive ? .semibold : .regular))
                                    Spacer()
                                }
                                .foregroundStyle(isActive ? Aizuri.onAction : Aizuri.ink)
                                .padding(.horizontal, 11).frame(height: 36)
                                .background {
                                    if isActive {
                                        RoundedRectangle(cornerRadius: 7, style: .continuous)
                                            .fill(Aizuri.action)
                                            .matchedGeometryEffect(id: "rail", in: selection)
                                    } else if hover == page {
                                        RoundedRectangle(cornerRadius: 7).fill(Aizuri.selected)
                                    }
                                }.contentShape(Rectangle())
                            }
                            .buttonStyle(.plain)
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel(Text(page.name(app.english)))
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
                    .animation(reduce ? nil : .smooth(duration: 0.20), value: app.sidebarSelection)
                    Rectangle().fill(Aizuri.outline.opacity(0.65)).frame(height: 1)
                        .padding(.horizontal, 8).padding(.vertical, 18).accessibilityHidden(true)
                    ChatLibraryView(delete: $delete)
                }.padding(.bottom, 12)
            }.scrollIndicators(.hidden).scrollBounceBehavior(.basedOnSize).overlay(alignment:.trailing){RailIndicator(progress:scroll)}.onScrollGeometryChange(for:RailScroll.self) { RailScroll($0) } action: { _,next in scroll=next }
                .frame(maxHeight: .infinity)
            Spacer().frame(height: 6)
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
                                .foregroundStyle(Aizuri.warning).lineLimit(1).minimumScaleFactor(0.82)
                        } else {
                            Text(app.account?.signedIn == true
                                 ? "Codex · " + (app.account?.plan?.capitalized ?? app.t("已登录", "Signed in"))
                                 : app.t("账户设置", "Account"))
                                .font(.system(size: 11)).foregroundStyle(Aizuri.secondary).lineLimit(1)
                        }
                    }
                    Spacer()
                    Image(systemName: "gearshape").font(.system(size: 15)).foregroundStyle(Aizuri.secondary)
                        .overlay(alignment: .topTrailing) { SettingsPermissionBadge().offset(x: 6, y: -5) }
                }.padding(.horizontal, 10).frame(height: 54)
                    .printSurface(Aizuri.field, radius: 8).contentShape(Rectangle())
            }.buttonStyle(.plain).help(app.t("个人空间与设置", "Personal space & settings"))
        }
        .padding(.horizontal, 12).padding(.bottom, 12)
        .background {
            // A continuous surface behind the title bar avoids the old floating rim crossing the traffic lights.
            Aizuri.rail
                .ignoresSafeArea(.container, edges: .top)
        }
        .overlay(alignment: .trailing) {
            Rectangle().fill(Aizuri.gutter).frame(width: 4).allowsHitTesting(false)
        }
        .alert(
            app.t("删除这段对话？", "Delete this chat?"),
            isPresented: Binding(get: { delete != nil }, set: { if !$0 { delete = nil } })
        ) {
            Button(app.t("取消", "Cancel"), role: .cancel) {}
            Button(app.t("删除", "Delete"), role: .destructive) { if let delete { app.removeChat(delete) } }
        }
    }
}
