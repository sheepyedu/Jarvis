import SwiftUI

// Model the actions separately so a click, Return and Escape share one resolution path.
struct DeskAlertButton {
    let title: String
    let role: ButtonRole?
    let isDefault: Bool
    let disabled: Bool
    let action: () -> Void

    init(_ title: String, role: ButtonRole? = nil, isDefault: Bool = false,
         disabled: Bool = false, action: @escaping () -> Void) {
        self.title = title
        self.role = role
        self.isDefault = role == nil && isDefault
        self.disabled = disabled
        self.action = action
    }
}

@resultBuilder enum DeskAlertBuilder {
    static func buildBlock(_ buttons: DeskAlertButton...) -> [DeskAlertButton] { buttons }
}

typealias DeskAlertInput = (prompt: String, text: Binding<String>)

extension View {
    func deskAlert<Message: View>(
        _ title: String, isPresented: Binding<Bool>, input: DeskAlertInput? = nil,
        @DeskAlertBuilder actions: @escaping () -> [DeskAlertButton],
        @ViewBuilder message: @escaping () -> Message = { EmptyView() }
    ) -> some View {
        deskSheet(isPresented: isPresented) {
            DeskAlertPanel(title: title, isPresented: isPresented, input: input,
                           actions: actions(), message: message())
        }
    }

    func deskAlert<Item>(
        _ title: String, isPresented: Binding<Bool>, presenting item: Item?, input: DeskAlertInput? = nil,
        @DeskAlertBuilder actions: @escaping (Item) -> [DeskAlertButton]
    ) -> some View {
        deskAlert(title, isPresented: isPresented, presenting: item, input: input,
                  actions: actions, message: { _ in EmptyView() })
    }

    func deskAlert<Item, Message: View>(
        _ title: String, isPresented: Binding<Bool>, presenting item: Item?, input: DeskAlertInput? = nil,
        @DeskAlertBuilder actions: @escaping (Item) -> [DeskAlertButton],
        @ViewBuilder message: @escaping (Item) -> Message
    ) -> some View {
        let visible = Binding(get: { item != nil && isPresented.wrappedValue }, set: { isPresented.wrappedValue = $0 })
        return deskSheet(isPresented: visible) {
            if let item {
                DeskAlertPanel(title: title, isPresented: visible, input: input,
                               actions: actions(item), message: message(item))
            }
        }
    }
}

private struct DeskAlertPanel<Message: View>: View {
    let title: String
    @Binding var isPresented: Bool
    let input: DeskAlertInput?
    let actions: [DeskAlertButton]
    let message: Message
    @FocusState private var editing: Bool
    @State private var resolved = false

    private var buttons: [DeskAlertButton] {
        guard !actions.isEmpty else { return [DeskAlertButton("OK", isDefault: true) {}] }
        return actions.filter { $0.role == .cancel } + actions.filter { $0.role != .cancel }
    }

    private func resolve(_ choice: DeskAlertButton?) {
        guard !resolved, isPresented, choice?.disabled != true else { return }
        resolved = true
        // Setting the binding to false can clear the selected item or input draft.
        choice?.action()
        isPresented = false
    }

    private var explanation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: title).deskFont(.headline).foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            message.deskFont(.body).foregroundStyle(.secondary).deskSelectableText()
        }
        .lineLimit(nil).multilineTextAlignment(.leading)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 16) {
            ViewThatFits(in: .vertical) {
                explanation
                DeskScrollView { explanation.padding(.trailing, 8) }.deskSheetScroll(.bottom).frame(height: 236)
            }.frame(maxHeight: 236)
            if let input {
                TextField(input.prompt, text: input.text)
                    .textFieldStyle(.roundedBorder).focused($editing)
                    .onAppear { editing = true }
                    .onSubmit {
                        if let choice = actions.first(where: { $0.isDefault }) { resolve(choice) }
                    }
            }
            let choices = buttons
            HStack(spacing: 10) {
                Spacer(minLength: 0)
                ForEach(choices.indices, id: \.self) { index in
                    let choice = choices[index]
                    Button(choice.title, role: choice.role) { resolve(choice) }
                        .buttonStyle(QuietPill(compact: true, prominent: choice.isDefault))
                        .keyboardShortcut(choice.role == .cancel ? .cancelAction : choice.isDefault ? .defaultAction : nil)
                        .disabled(choice.disabled || resolved)
                }
            }
            .deskSheetFooter(outerInset: DeskSurfaceStyle.contentInset)
        }
        .padding(DeskSurfaceStyle.contentInset).frame(width: 436)
        .onExitCommand { resolve(actions.first { $0.role == .cancel }) }
    }
}
