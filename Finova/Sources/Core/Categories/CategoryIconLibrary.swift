//
//  CategoryIconLibrary.swift
//  Finova
//
//  The icons a category or a tag can take (2.0): Lucide outline icons, stroke 1, in groups. The
//  group table is generated from tools/category-icons/icons.json (see CategoryIconLibrary+Data).
//  Static on purpose: the tag icon list must not change when the user adds a category.
//

import UIKit

enum CategoryIconLibrary {
    struct Icon: Equatable {
        /// The asset name, which is also the value a category or tag stores.
        let asset: String
        /// English and Portuguese search words. The first word names the icon.
        let keywords: String
    }

    struct Group: Equatable {
        let id: String
        let icons: [Icon]

        /// "icons.group.<id>" in Localizable.
        var title: String { "icons.group.\(id)".localized }
    }

    /// Every icon, in picker order.
    static let allIcons: [Icon] = groups.flatMap(\.icons)

    /// Every asset name, in picker order, that this build can draw.
    static let assetNames: [String] = allIcons.map(\.asset).filter { UIImage(named: $0) != nil }

    /// The first search word of an icon, for VoiceOver. Nil for an unknown asset.
    static func name(of asset: String) -> String? {
        allIcons.first { $0.asset == asset }?.keywords.split(separator: " ").first.map(String.init)
    }

    /// The groups with only the icons that match every typed word. A typed word matches the start
    /// of a search word ("car" finds "car" and "cart", not "scar"), or a whole word of the group
    /// title ("care" shows Personal care; "car" does not). Accents and case are ignored ("cafe"
    /// finds "café"). Empty text: every group.
    static func search(_ text: String) -> [Group] {
        let typed = words(text)
        guard !typed.isEmpty else { return groups }
        return groups.compactMap { group in
            let title = Set(words(group.title))
            let found = group.icons.filter { icon in
                let keywords = words(icon.keywords)
                return typed.allSatisfy { word in
                    title.contains(word) || keywords.contains { $0.hasPrefix(word) }
                }
            }
            return found.isEmpty ? nil : Group(id: group.id, icons: found)
        }
    }

    private static func words(_ text: String) -> [String] {
        text.folding(options: [.caseInsensitive, .diacriticInsensitive], locale: nil)
            .split { !$0.isLetter && !$0.isNumber }
            .map(String.init)
    }
}

/// Draws any stored icon value.
enum CategoryIconImage {
    /// The icon shown when a stored value names nothing this app version can draw.
    static let fallbackAsset = "lucide_iconDollar"

    /// True when the value names an asset this build has. A value from a later app version is not
    /// drawable, so callers fall back.
    static func isDrawable(_ stored: String?) -> Bool {
        guard let stored, !stored.isEmpty else { return false }
        return UIImage(named: stored) != nil
    }

    /// The template image for a stored value, or the fallback icon when it cannot be drawn.
    static func image(_ stored: String?) -> UIImage? {
        if let stored, !stored.isEmpty, let image = UIImage(named: stored) {
            return image.withRenderingMode(.alwaysTemplate)
        }
        return UIImage(named: fallbackAsset)?.withRenderingMode(.alwaysTemplate)
    }
}
