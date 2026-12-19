import SwiftUI
import UIKit

// The app runs on iOS 15 and up (iPhone 6s and newer). What iOS 16 and 17 added is used where it's
// there, with a stand-in for older phones. Everything else in the app sticks to what iOS 15 has.

extension Task where Success == Never, Failure == Never {
    /// `Task.sleep(for:)` needs iOS 16.
    static func sleep(seconds: Double) async throws {
        try await Task<Never, Never>.sleep(nanoseconds: UInt64(max(0, seconds) * 1_000_000_000))
    }
}

/// The first SF Symbol this iOS has. A symbol newer than the phone draws nothing, with no error.
func symbol(_ names: String...) -> String {
    names.first { UIImage(systemName: $0) != nil } ?? names.last ?? "questionmark"
}

/// A navigation stack without a path, as in sheets.
struct NavStack<Content: View>: View {
    @ViewBuilder let content: () -> Content

    var body: some View {
        if #available(iOS 16, *) {
            NavigationStack(root: content)
        } else {
            NavigationView(content: content).navigationViewStyle(.stack)
        }
    }
}

/// A tab's navigation, driven by `Router.paths`.
struct RouteStack<Root: View>: View {
    @Binding var path: [Route]
    @ViewBuilder let root: () -> Root

    var body: some View {
        if #available(iOS 16, *) {
            NavigationStack(path: $path) {
                root().navigationDestination(for: Route.self) { RouteView(route: $0) }
            }
        } else {
            NavigationView {
                root().background(RouteLink(path: $path, index: 0))
            }
            .navigationViewStyle(.stack)
        }
    }
}

/// iOS 15: one hidden link per level of the path, each holding the next.
private struct RouteLink: View {
    @Binding var path: [Route]
    let index: Int
    /// Still shown while its page slides away.
    @State private var last: Route?

    var body: some View {
        let current = path.indices.contains(index) ? path[index] : nil
        NavigationLink(isActive: Binding(
            get: { path.count > index },
            set: { if !$0, path.count > index { path.removeSubrange(index...) } }
        )) {
            if let route = current ?? last {
                RouteView(route: route).background(RouteLink(path: $path, index: index + 1))
            }
        } label: {
            EmptyView()
        }
        .onAppear { if let current { last = current } }
        .onChange(of: current) { if let new = $0 { last = new } }
    }
}

/// A list row that opens a page, like a navigation link.
struct RouteRow<Label: View>: View {
    let route: Route
    @ViewBuilder let label: () -> Label

    var body: some View {
        Button { Router.shared.open(route) } label: {
            HStack {
                label()
                Spacer(minLength: 8)
                Image(systemName: "chevron.right").font(.footnote.weight(.semibold)).foregroundStyle(.tertiary)
            }
            .contentShape(Rectangle())
        }
        .foregroundStyle(.primary)
    }
}

extension RouteRow where Label == Text {
    init(_ title: String, route: Route) {
        self.init(route: route) { Text(title) }
    }
}

/// Share a link or a file. `ShareLink` needs iOS 16.
struct ShareButton<Label: View>: View {
    let item: URL
    @ViewBuilder let label: () -> Label

    var body: some View {
        if #available(iOS 16, *) {
            ShareLink(item: item, label: label)
        } else {
            Button { presentShareSheet(item) } label: { label() }
        }
    }
}

extension ShareButton where Label == SwiftUI.Label<Text, Image> {
    init(item: URL) {
        self.init(item: item) { SwiftUI.Label(tr("Share"), systemImage: "square.and.arrow.up") }
    }
}

/// The view controller on top, to show UIKit's own screens from SwiftUI.
@MainActor
func topViewController() -> UIViewController? {
    let scenes = UIApplication.shared.connectedScenes.compactMap { $0 as? UIWindowScene }
    let scene = scenes.first { $0.activationState == .foregroundActive } ?? scenes.first
    var top = scene?.keyWindow?.rootViewController ?? scene?.windows.first?.rootViewController
    while let next = top?.presentedViewController, !next.isBeingDismissed { top = next }
    return top
}

@MainActor
func presentShareSheet(_ item: URL) {
    // From a menu, it has to close first.
    DispatchQueue.main.asyncAfter(deadline: .now() + 0.35) {
        guard let top = topViewController() else { return }
        let sheet = UIActivityViewController(activityItems: [item], applicationActivities: nil)
        sheet.popoverPresentationController?.sourceView = top.view
        top.present(sheet, animated: true)
    }
}

/// A question with one text field. iOS 15 can't put a text field in a SwiftUI alert.
@MainActor
func askForText(_ title: String, text: String, placeholder: String, save: @escaping (String) -> Void) {
    let alert = UIAlertController(title: title, message: nil, preferredStyle: .alert)
    alert.addTextField { field in
        field.text = text
        field.placeholder = placeholder
        field.clearButtonMode = .whileEditing
    }
    alert.addAction(UIAlertAction(title: tr("Cancel"), style: .cancel))
    alert.addAction(UIAlertAction(title: tr("Save"), style: .default) { _ in save(alert.textFields?.first?.text ?? "") })
    topViewController()?.present(alert, animated: true)
}

extension Button where Label == SwiftUI.Label<Text, Image> {
    /// `Button(_:systemImage:action:)` needs iOS 17.
    init(_ title: String, icon: String, role: ButtonRole? = nil, action: @escaping () -> Void) {
        self.init(role: role, action: action) { SwiftUI.Label(title, systemImage: icon) }
    }
}

extension View {
    /// Half height first, like the newer sheets. Full height on iOS 15.
    @ViewBuilder func halfSheet() -> some View {
        if #available(iOS 16, *) { presentationDetents([.medium, .large]) } else { self }
    }

    @ViewBuilder func sheetHeight(_ height: CGFloat) -> some View {
        if #available(iOS 16, *) { presentationDetents([.height(height)]) } else { self }
    }

    /// A chat that starts at its newest message (iOS 17 and up).
    @ViewBuilder func scrollAnchoredToBottom() -> some View {
        if #available(iOS 17, *) { defaultScrollAnchor(.bottom) } else { self }
    }

    /// Hides the home bar in fullscreen.
    @ViewBuilder func systemOverlaysHidden(_ hidden: Bool) -> some View {
        if #available(iOS 16, *) { persistentSystemOverlays(hidden ? .hidden : .automatic) } else { self }
    }

    /// A picker that opens its own page. That's already how pickers in a form look on iOS 15.
    @ViewBuilder func pickerOnItsOwnPage() -> some View {
        if #available(iOS 16, *) { pickerStyle(.navigationLink) } else { self }
    }

    /// The search field, with the keyboard up at once where iOS allows it (17 and up).
    @ViewBuilder func searchField(_ text: Binding<String>, focused: Binding<Bool>, prompt: String) -> some View {
        if #available(iOS 17, *) {
            searchable(text: text, isPresented: focused, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        } else {
            searchable(text: text, placement: .navigationBarDrawer(displayMode: .always), prompt: prompt)
        }
    }

    /// Opens links in the app instead of Safari, where iOS allows it (16 and up).
    @ViewBuilder func openingLinks(_ handle: @escaping (URL) -> Bool) -> some View {
        if #available(iOS 16, *) {
            environment(\.openURL, OpenURLAction { handle($0) ? .handled : .systemAction })
        } else {
            self
        }
    }
}

extension Locale {
    /// `Locale.region` needs iOS 16.
    var regionId: String? {
        if #available(iOS 16, *) { return region?.identifier }
        return regionCode
    }
}
