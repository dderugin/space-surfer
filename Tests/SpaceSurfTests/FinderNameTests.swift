import Foundation
@testable import SpaceSurf
import Testing

@Test func finderDisplayNameLocalizesAppBundlesAndRespectsRenames() throws {
    let files = FileManager.default
    let root = files.temporaryDirectory.appending(path: UUID().uuidString, directoryHint: .isDirectory)
    let app = root.appending(path: "Product.app", directoryHint: .isDirectory)
    let contents = app.appending(path: "Contents", directoryHint: .isDirectory)
    let localization = contents.appending(path: "Resources/en.lproj", directoryHint: .isDirectory)
    try files.createDirectory(at: localization, withIntermediateDirectories: true)
    defer { try? files.removeItem(at: root) }
    let info = try PropertyListSerialization.data(fromPropertyList: [
        "CFBundleIdentifier": "local.spacesurf.finder-name-fixture",
        "CFBundleDevelopmentRegion": "en",
        "CFBundlePackageType": "APPL",
        "CFBundleDisplayName": "Product",
    ], format: .xml, options: 0)
    try info.write(to: contents.appending(path: "Info.plist"))
    try "\"CFBundleDisplayName\" = \"Localized Product\";".write(
        to: localization.appending(path: "InfoPlist.strings"), atomically: true, encoding: .utf8)

    let localized = try #require(FinderInfo.displayName(for: app))
    #expect(["Localized Product", "Localized Product.app"].contains(localized))

    let renamed = root.appending(path: "Custom Name.app", directoryHint: .isDirectory)
    try files.moveItem(at: app, to: renamed)
    let custom = try #require(FinderInfo.displayName(for: renamed))
    #expect(["Custom Name", "Custom Name.app"].contains(custom))
}
