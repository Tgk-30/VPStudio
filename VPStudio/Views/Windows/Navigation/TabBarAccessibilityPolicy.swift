import Foundation

/// Pure-logic policy for VoiceOver labels and hints on tab bar buttons.
///
/// Ensures every tab has a descriptive label and a brief hint explaining what
/// activating the tab will do. The buttons say which tab is selected with the
/// system's own trait, so the word is never part of the label.
enum TabBarAccessibilityPolicy {

    /// Accessibility label for a tab button: the tab's visible title.
    static func accessibilityLabel(for tab: SidebarTab, language: NavigationLanguage = .english) -> String {
        language.title(tab)
    }

    /// Accessibility hint describing what will happen when the tab is activated.
    static func accessibilityHint(for tab: SidebarTab, language: NavigationLanguage = .english) -> String {
        if language != .english { return language.open(language.title(tab)) }
        switch tab {
        case .discover:
            return "Browse featured and trending content"
        case .search:
            return "Search for movies and TV shows"
        case .library:
            return "View your saved media library"
        case .calendar:
            return "Browse scheduled episodes and movie releases"
        case .downloads:
            return "View and manage active downloads"
        case .environments:
            return "Choose an immersive environment"
        case .settings:
            return "Configure app preferences and accounts"
        }
    }
}
