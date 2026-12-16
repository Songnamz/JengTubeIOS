// swift-tools-version: 5.7
// b5i/YouTubeKit v2.8.0+ (commit 6532af3), MIT. Copied here under another module name because the
// stream library (alexeichhorn/YouTubeKit) has the same one. See README "When something stops working".
import PackageDescription

let package = Package(
    name: "YouTubeBrowse",
    products: [.library(name: "YouTubeBrowse", targets: ["YouTubeBrowse"])],
    targets: [.target(name: "YouTubeBrowse", resources: [.copy("JavaScript/.")])]
)
