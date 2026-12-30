import Foundation

enum AutomaticEpisodeAdvanceRestriction: Sendable, Equatable {
    case allPlayback, streaming

    func applies(to scope: PlaybackSessionScope) -> Bool {
        self == .allPlayback || scope != .downloadsOnly
    }
}

extension Notification.Name {
    static let libraryDidChange = Notification.Name("VPStudio.LibraryDidChange")
    static let tasteProfileDidChange = Notification.Name("VPStudio.TasteProfileDidChange")
    static let settingsDidChange = Notification.Name("VPStudio.SettingsDidChange")
    static let playerPlaybackModeDidChange = Notification.Name("VPStudio.PlayerPlaybackModeDidChange")
    static let networkModeDidChange = Notification.Name("VPStudio.NetworkModeDidChange")
    static let automaticEpisodeAdvanceRestricted = Notification.Name("VPStudio.AutomaticEpisodeAdvanceRestricted")
    static let sourcePickerRouteDidChange = Notification.Name("VPStudio.SourcePickerRouteDidChange")
    static let sourceFilterOptionsDidChange = Notification.Name("VPStudio.SourceFilterOptionsDidChange")
    static let discoverAISettingsDidChange = Notification.Name("VPStudio.DiscoverAISettingsDidChange")
    static let downloadsDidChange = Notification.Name("VPStudio.DownloadsDidChange")
    static let watchHistoryDidChange = Notification.Name("VPStudio.WatchHistoryDidChange")
    static let guestModeDidChange = Notification.Name("VPStudio.GuestModeDidChange")
    static let recentSearchPrivacyDidChange = Notification.Name("VPStudio.RecentSearchPrivacyDidChange")
    static let openSubtitlesDidChange = Notification.Name("VPStudio.OpenSubtitlesDidChange")
    static let environmentsDidChange = Notification.Name("VPStudio.EnvironmentsDidChange")
    static let indexersDidChange = Notification.Name("VPStudio.IndexersDidChange")
    static let metadataApiKeyDidChange = Notification.Name("VPStudio.MetadataApiKeyDidChange")
    static let metadataProviderDidChange = metadataApiKeyDidChange
    static let appWillResetAllData = Notification.Name("VPStudio.AppWillResetAllData")
    static let appDidResetAllData = Notification.Name("VPStudio.AppDidResetAllData")
    static let localModelsDidChange = Notification.Name("VPStudio.LocalModelsDidChange")

    // Immersive space control bridge
    static let immersiveTapCatcherDidFire = Notification.Name("VPStudio.ImmersiveTapCatcherDidFire")
    static let immersiveControlTogglePlayPause = Notification.Name("VPStudio.ImmersiveControl.TogglePlayPause")
    static let immersiveControlSeekBack = Notification.Name("VPStudio.ImmersiveControl.SeekBack")
    static let immersiveControlSeekForward = Notification.Name("VPStudio.ImmersiveControl.SeekForward")
    static let immersiveControlSeekToTime = Notification.Name("VPStudio.ImmersiveControl.SeekToTime")
    static let immersiveControlPreviousChapter = Notification.Name("VPStudio.ImmersiveControl.PreviousChapter")
    static let immersiveControlNextChapter = Notification.Name("VPStudio.ImmersiveControl.NextChapter")
    static let immersiveControlSkipChapter = Notification.Name("VPStudio.ImmersiveControl.SkipChapter")
    static let immersiveControlNextEpisode = Notification.Name("VPStudio.ImmersiveControl.NextEpisode")
    static let immersiveControlEpisodeLink = Notification.Name("VPStudio.ImmersiveControl.EpisodeLink")
    static let immersiveControlCycleRate = Notification.Name("VPStudio.ImmersiveControl.CycleRate")
    static let immersiveControlChooseSpeed = Notification.Name("VPStudio.ImmersiveControl.ChooseSpeed")
    static let immersiveControlShowAbout = Notification.Name("VPStudio.ImmersiveControl.ShowAbout")
    static let immersiveControlBrowseEpisodes = Notification.Name("VPStudio.ImmersiveControl.BrowseEpisodes")
    static let immersiveControlChooseSource = Notification.Name("VPStudio.ImmersiveControl.ChooseSource")
    static let immersiveControlSelectSource = Notification.Name("VPStudio.ImmersiveControl.SelectSource")
    static let immersiveControlChooseCinemaSeat = Notification.Name("VPStudio.ImmersiveControl.ChooseCinemaSeat")
    static let immersiveControlToggleSubtitles = Notification.Name("VPStudio.ImmersiveControl.ToggleSubtitles")
    static let immersiveControlToggleAudio = Notification.Name("VPStudio.ImmersiveControl.ToggleAudio")
    static let immersiveControlChangeOutput = Notification.Name("VPStudio.ImmersiveControl.ChangeOutput")
    static let immersiveControlExpandPlayer = Notification.Name("VPStudio.ImmersiveControl.ExpandPlayer")
    static let immersiveControlRequestEnvironmentSwitch = Notification.Name("VPStudio.ImmersiveControl.RequestEnvironmentSwitch")
    static let immersiveControlRecoverSource = Notification.Name("VPStudio.ImmersiveControl.RecoverSource")
    /// Brackets an in-flight scrub so the controls panel cannot auto-dismiss out
    /// from under the user's pinch mid-drag.
    static let immersiveControlScrubBegan = Notification.Name("VPStudio.ImmersiveControl.ScrubBegan")
    static let immersiveControlScrubEnded = Notification.Name("VPStudio.ImmersiveControl.ScrubEnded")
    static let immersiveControlDismiss = Notification.Name("VPStudio.ImmersiveControl.Dismiss")
    static let immersiveControlCycleScreenSize = Notification.Name("VPStudio.ImmersiveControl.CycleScreenSize")
    static let playerAutoplayControlPlayNow = Notification.Name("VPStudio.PlayerAutoplayControl.PlayNow")
    static let playerAutoplayControlCancel = Notification.Name("VPStudio.PlayerAutoplayControl.Cancel")
    static let playerAutoplayControlProgress = Notification.Name("VPStudio.PlayerAutoplayControl.Progress")
    static let playerSubtitleControlRefreshCatalog = Notification.Name("VPStudio.PlayerSubtitleControl.RefreshCatalog")
    static let playerSubtitleControlDownload = Notification.Name("VPStudio.PlayerSubtitleControl.Download")
    static let libraryCSVImportControlImportFiles = Notification.Name("VPStudio.LibraryCSVImportControl.ImportFiles")
    static let libraryCSVImportControlImportFolder = Notification.Name("VPStudio.LibraryCSVImportControl.ImportFolder")
    static let aiSettingsControlPersistCloudCredential = Notification.Name("VPStudio.AISettingsControl.PersistCloudCredential")
    static let aiSettingsControlDeleteCloudCredential = Notification.Name("VPStudio.AISettingsControl.DeleteCloudCredential")
    static let aiSettingsControlPersistOllamaEndpoint = Notification.Name("VPStudio.AISettingsControl.PersistOllamaEndpoint")
    static let aiSettingsControlPersistStringSetting = Notification.Name("VPStudio.AISettingsControl.PersistStringSetting")
    static let aiSettingsControlPersistBoolSetting = Notification.Name("VPStudio.AISettingsControl.PersistBoolSetting")
    static let aiSettingsControlScheduleModelPresetSave = Notification.Name("VPStudio.AISettingsControl.ScheduleModelPresetSave")
    static let aiSettingsControlResetUsageStats = Notification.Name("VPStudio.AISettingsControl.ResetUsageStats")
}
