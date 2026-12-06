import Foundation

/// What the Markdown preview should do with a navigation request.
enum PreviewNavigationAction: Equatable {
    /// Let the web view handle it. Only the initial `loadHTMLString` and
    /// in-page anchors end up here — both keep the user inside the document.
    case allowInPage
    /// Hand the URL to the system, which is how a link click reaches the
    /// browser or the mail client. The preview itself still cancels.
    case openExternally(URL)
    /// Cancel, and do nothing else: no external open, no in-page navigation.
    case block
}

/// Which sort of navigation asked for something. Deliberately not
/// `WKNavigationType`: keeping the reason framework-free is what makes the
/// decision testable without a web view.
enum PreviewNavigationKind: Equatable {
    /// The `loadHTMLString` that draws the document.
    case initialLoad
    /// The reader clicked a link.
    case linkClick
    /// Anything else: meta refresh, form submission, scripted navigation.
    case other
}

/// Decides what one navigation request is allowed to do.
///
/// The preview renders untrusted Markdown in a web view with page scripts
/// switched off, so this is the second line: even if something did manage to
/// start a navigation, it may only leave the app through a scheme the user
/// would recognise as "open a link" (http, https, mailto). `file:` and custom
/// schemes are cancelled rather than handed to `NSWorkspace`, which used to
/// mean an untrusted document could launch an installed application.
enum PreviewNavigationPolicy {
    /// Schemes a link click may hand to the system. `file` is deliberately
    /// absent: a document should never be able to open a local application.
    static let externalSchemes: Set<String> = ["http", "https", "mailto"]

    static func action(for url: URL?, kind: PreviewNavigationKind) -> PreviewNavigationAction {
        // `loadHTMLString(_:baseURL: nil)` loads about:blank; WebKit may hand
        // that decision over with no URL at all.
        guard let url else {
            return kind == .initialLoad ? .allowInPage : .block
        }

        let scheme = (url.scheme ?? "").lowercased()

        // The document itself, and every in-page anchor it contains: a fragment
        // resolves against about:blank and must be allowed to scroll.
        if scheme == "about" { return .allowInPage }
        if scheme.isEmpty, url.absoluteString.hasPrefix("#") { return .allowInPage }

        // Only a click the reader actually performed may leave the app.
        guard kind == .linkClick else { return .block }

        guard externalSchemes.contains(scheme) else { return .block }
        return .openExternally(url)
    }
}
