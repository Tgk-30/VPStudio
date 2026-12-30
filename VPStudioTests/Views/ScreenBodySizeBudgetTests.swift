#if os(visionOS)
import SwiftUI
import Testing
@testable import VPStudio

@MainActor
@Suite("Screen body size budget")
struct ScreenBodySizeBudgetTests {
    // Stride catches a flattened SwiftUI chain, not the stack consumed by its
    // getters. Also check cold navigation with the 1 MiB Debug simulator build.
    // Generic shells use fixed-size slots; their major children are checked too.
    @Test func screenBodiesStayWithinBudget() {
        let screens: [any View.Type] = [
            ContentView.self, VPBottomTabBar.self, VPSidebarView.self, QuickJumpSheet.self,
            SetupWizardView.self, DiscoverView.self, SearchView.self, LibraryView.self,
            DownloadsView.self, ReleaseCalendarView.self, EnvironmentsTabView.self, SettingsView.self,

            DiscoverFeaturedStage.self, FeaturedHeroView.self, DiscoverFeaturedLineupSheet.self,
            DiscoverFeaturedTitleControls.self, MediaCardView.self,
            DiscoverHomeShelfStack<AnyView>.self, DiscoverHomeLayoutEditor.self, DiscoverHomeLayoutForm.self,
            ServiceBrowserView.self, ServiceShelf.self, ServiceGuideGroups.self,
            DiscoverCollectionView.self, DiscoverCollectionFiltersSheet.self, FranchiseStoryShelf.self,
            FranchiseReturnCard.self, FranchiseOrderBar.self, FranchiseFinder.self,
            SearchResultStage<AnyView>.self, SearchAssistantSheet.self, SearchTitleComparison.self,
            ExploreFilterSheet.self, DeviceCatalogSheet.self, DeviceCatalogDownloadShelf.self, DeviceCatalogSavedTitle.self,
            LibraryPosterWorkspace<AnyView>.self, LibraryHistoryWorkspace.self, LibraryFolderBrowser<AnyView>.self,
            LibraryFolderOrderSheet.self, LibraryViewingStatsSheet.self, LibraryListBackupSheet.self, LibraryTitleSelectionBar.self,
            LibraryCSVImportSheet.self, LibraryCSVExportSheet.self, LibraryTitleListImportSheet.self,
            YAWFServerLibraryView.self, YAWFWatchlistView.self, YAWFTitleRequestsView.self,
            YAWFViewingHistoryView.self, CompletedDownloadsReviewSheet.self, EnvironmentPickerSheet.self,
            EnvironmentPlaybackStartPanel.self,

            // Both movies and series use SeriesDetailLayout inside DetailView.
            BrowserDetailHost.self, DetailView.self, DetailOpeningView.self, SeriesDetailLayout.self,
            SeriesWatchProgressContent.self, TitleCastBrowser.self, DetailRatingSheet.self, DetailTrailerSheet.self,
            DetailSourcesPanel<AnyView>.self, DetailTorrentsSection.self, TorrentResultRow.self,
            ManualEpisodeEntry.self, EpisodeSourceSelectionSheet.self, DetailYAWFResumeSheet.self,
            DetailYAWFLibrarySheet.self, DetailYAWFRequestSheet.self, DetailYAWFWatchlistSheet.self,

            DebridSettingsView.self, DebridCloudView.self, DebridCloudTransfersView.self,
            DebridCloudFileBrowserView.self, YAWFStreamSettingsView.self, YAWFViewingProfilesView.self,
            YAWFServerAccountsView.self, YAWFServerOverviewView.self, YAWFServerInvitesView.self,
            IndexerSettingsView.self, MetadataSettingsView.self, AISettingsView.self, TraktSettingsView.self,
            SimklSettingsView.self, IMDbImportSettingsView.self, IMDbCSVImportSheet.self, PlayerSettingsView.self,
            SubtitleSettingsView.self, AppearanceSettingsView.self, NavigationSettingsView.self,
            EnvironmentSettingsView.self, PrivacyModeSettingsView.self, ResetDataView.self,
            TestModeView.self, OpenSourceLicensesView.self,

            PlayerView.self, PlayerTransportDeck.self, PlayerDetachedTransportContent.self,
            PlayerBoundMenu<AnyView, AnyView>.self, PlayerToolsSurface<AnyView>.self,
            PlayerToolsGroup<AnyView>.self, PlayerExpandedToolsContent<AnyView, AnyView, AnyView, AnyView>.self,
            PlayerViewingSheet<PlayerSourceChoiceList, EnvironmentPickerSheet>.self,
            PlayerViewingContent<AnyView, AnyView>.self, PlayerEnvironmentMenu.self, PlayerEpisodesSheet.self,
            PlayerEpisodeSourcesView.self, PlayerSavedEpisodesView.self, PlayerSourceChoiceList.self,
            PlayerSourceChoiceContent.self, PlayerSourceVersionBrowser.self, PlayerPauseScreen.self,
            PlayerStartupStateOverlayView.self, PlayerFinishedWatchingView.self, PlayerResumeChoiceView.self,
            PlayerAutoPlayNextPromptView.self, PlayerDockSubtitles.self, PlayerAudioTrackMenu.self, PlayerCaptionPositionControl.self,
            PlayerDockSpeedChoices.self, PlayerMediaInformationView.self, PlayerPictureControls.self,
            PlayerCustomizationView.self, PlayerDockShortcutPicker.self, PlayerControlLayoutPanel.self,
            PlayerTimeJumpPad.self, PlayerKeyboardHelpView.self, YAWFPlayerNextPanel.self,

            ColdStartMark.self, RoomSwitchPanel.self, RoomBackdropPicker.self, RoomSwitchNotice.self, HDRISkyboxEnvironment.self,
            CinemaImmersiveContent.self, CustomEnvironmentView.self, ImmersiveControlsAttachmentContent.self,
            ImmersivePlayerControlsView.self, ImmersivePlayerTimeline.self, ImmersiveRoomToolsPanel.self,
            ImmersiveStartupRecoveryCard.self, ImmersiveAudioTrackMenu.self, ImmersiveSubtitleCatalogView.self,
            ImmersiveCaptionAppearanceEditor.self, ImmersiveCaptionTimingEditor.self, CinemaSettingsPanel.self,
            CinemaSeatView.self, CinemaLightPanel.self, CinemaLightControls.self
        ]

        func check<V: View>(_ screen: V.Type) {
            let stride = MemoryLayout<V.Body>.stride
            #expect(stride <= 8_192, "\(screen).Body is \(stride) bytes")
        }
        for screen in screens { check(screen) }
    }
}
#endif
