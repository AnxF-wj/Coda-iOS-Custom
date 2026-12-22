import SwiftUI

// MARK: - iOS 15 compatibility shims
//
// The app supports iOS 15.7 (and up). A few SwiftUI conveniences used across
// the UI are iOS 16/17+ only; these wrappers keep the call sites unchanged
// where possible and degrade gracefully on older systems.

extension Animation {
    /// `Animation.compatSpring(duration:bounce:)` is iOS 17+/macOS 14+.
    static func compatSpring(duration: Double, bounce: Double = 0.2) -> Animation {
        if #available(iOS 17.0, macOS 14.0, *) {
            return .spring(duration: duration, bounce: bounce)
        }
        let response = max(0.12, duration * 1.15)
        let damping = max(0.2, min(1.0, 1.0 - bounce))
        return .spring(response: response, dampingFraction: damping)
    }
}

extension View {
    /// `onGeometryChange(for:transform:action:)` is iOS 18+/macOS 15+.
    func compatGeometryChange<T: Equatable>(
        for type: T.Type,
        transform: @escaping (GeometryProxy) -> T,
        action: @escaping (T) -> Void
    ) -> some View {
        background(
            GeometryReader { proxy in
                Color.clear.preference(
                    key: CompatGeometryChangeKey<T>.self,
                    value: transform(proxy)
                )
            }
        )
        .onPreferenceChange(CompatGeometryChangeKey<T>.self) { value in
            if let value { action(value) }
        }
    }

    @ViewBuilder
    func compatScrollContentBackgroundHidden() -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            scrollContentBackground(.hidden)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatLineLimit(_ count: Int, reservesSpace: Bool) -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            lineLimit(count, reservesSpace: reservesSpace)
        } else {
            lineLimit(count)
        }
    }

    /// `lineLimit(_: ClosedRange<Int>)` is iOS 16+/macOS 13+.
    @ViewBuilder
    func compatLineLimit(_ range: ClosedRange<Int>) -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            lineLimit(range)
        } else {
            lineLimit(range.upperBound)
        }
    }

    /// `menuOrder(_:)` is iOS 16+/macOS 13+.
    @ViewBuilder
    func compatFixedMenuOrder() -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            menuOrder(.fixed)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatContentTransitionOpacity() -> some View {
        if #available(iOS 16.0, macOS 13.0, *) {
            contentTransition(.opacity)
        } else {
            self
        }
    }

    @ViewBuilder
    func compatMediumLargeDetents() -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            presentationDetents([.medium, .large])
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func compatHeightDetent(_ height: CGFloat) -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            presentationDetents([.height(height)])
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func compatVisibleDragIndicator() -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            presentationDragIndicator(.visible)
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func compatScrollDismissesKeyboardInteractively() -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            scrollDismissesKeyboard(.interactively)
        } else {
            self
        }
        #else
        self
        #endif
    }

    @ViewBuilder
    func compatToolbarColorScheme(_ scheme: ColorScheme) -> some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            toolbarColorScheme(scheme, for: .navigationBar, .tabBar)
        } else {
            self
        }
        #else
        self
        #endif
    }
}

/// `TextField(..., axis: .vertical)` is iOS 16+/macOS 13+. Older iOS gets a
/// regular single-line field with the same bindings and modifiers.
struct CompatVerticalTextField: View {
    let title: LocalizedStringKey
    @Binding var text: String

    init(_ title: LocalizedStringKey, text: Binding<String>) {
        self.title = title
        self._text = text
    }

    var body: some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            TextField(title, text: $text, axis: .vertical)
        } else {
            TextField(title, text: $text)
        }
        #else
        TextField(title, text: $text, axis: .vertical)
        #endif
    }
}

private struct CompatGeometryChangeKey<T: Equatable>: PreferenceKey {
    static var defaultValue: T? { nil }

    static func reduce(value: inout T?, nextValue: () -> T?) {
        if let next = nextValue() {
            value = next
        }
    }
}

/// `LabeledContent` is iOS 16+/macOS 13+. The fallback renders the same
/// leading-label / trailing-value row used by the settings forms.
struct CompatLabeledContent<Label: View, Content: View>: View {
    private let label: () -> Label
    private let content: () -> Content

    init(
        @ViewBuilder content: @escaping () -> Content,
        @ViewBuilder label: @escaping () -> Label
    ) {
        self.content = content
        self.label = label
    }

    var body: some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            SwiftUI.LabeledContent { content() } label: { label() }
        } else {
            HStack(alignment: .firstTextBaseline) {
                label()
                Spacer(minLength: 12)
                content()
                    .foregroundStyle(.secondary)
                    .multilineTextAlignment(.trailing)
            }
        }
        #else
        SwiftUI.LabeledContent { content() } label: { label() }
        #endif
    }
}

/// `ViewThatFits` is iOS 16+/macOS 13+. On iOS 15 we fall back to the
/// compact layout (the second closure), which stays usable on narrow screens.
struct CompatViewThatFits<First: View, Second: View>: View {
    private let axes: Axis.Set
    private let first: () -> First
    private let second: () -> Second

    init(
        in axes: Axis.Set,
        @ViewBuilder first: @escaping () -> First,
        @ViewBuilder second: @escaping () -> Second
    ) {
        self.axes = axes
        self.first = first
        self.second = second
    }

    var body: some View {
        #if os(iOS)
        if #available(iOS 16.0, *) {
            SwiftUI.ViewThatFits(in: axes) {
                first()
                second()
            }
        } else {
            second()
        }
        #else
        SwiftUI.ViewThatFits(in: axes) {
            first()
            second()
        }
        #endif
    }
}

#if os(iOS)
/// `ShareLink` is iOS 16+. On iOS 15 present the same system share sheet
/// through UIKit.
struct ShareLink<Label: View>: View {
    let item: URL
    let label: () -> Label
    @State private var presenting = false

    init(item: URL, @ViewBuilder label: @escaping () -> Label) {
        self.item = item
        self.label = label
    }

    var body: some View {
        if #available(iOS 16.0, *) {
            SwiftUI.ShareLink(item: item) { label() }
        } else {
            Button {
                presenting = true
            } label: {
                label()
            }
            .sheet(isPresented: $presenting) {
                CompatActivityShareSheet(items: [item])
            }
        }
    }
}

private struct CompatActivityShareSheet: UIViewControllerRepresentable {
    let items: [Any]

    func makeUIViewController(context: Context) -> UIActivityViewController {
        UIActivityViewController(activityItems: items, applicationActivities: nil)
    }

    func updateUIViewController(_ controller: UIActivityViewController, context: Context) {}
}
#endif
