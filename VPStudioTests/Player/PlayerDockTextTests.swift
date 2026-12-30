import Testing
@testable import VPStudio

@Suite("Player dock in the navigation language")
struct PlayerDockTextTests {
    @Test func everyDockStringHasEachLanguage() {
        let languages = NavigationLanguage.allCases.filter { $0 != .system && $0 != .english }
        for title in PlayerDockText.translatedTitles {
            #expect(PlayerDockText.text(title, .english) == title)
            for language in languages {
                let value = PlayerDockText.text(title, language)
                #expect(!value.trimmingCharacters(in: .whitespaces).isEmpty, "\(title) in \(language)")
            }
        }
        #expect(PlayerDockText.text("Pause", .german) == "Pause")
        #expect(PlayerDockText.text("Subtitles", .french) == "Sous-titres")
        #expect(PlayerDockText.text("Close player", .arabic) == "إغلاق المشغل")
        #expect(PlayerDockText.text("Some new control", .italian) == "Some new control")
    }

    @Test func dockShortcutsAndTransportAreCovered() {
        for title in ["Mute", "Unmute", "Player Tools", "Subtitles", "Expand view", "Free Resize", "Picture",
                      "Play", "Pause", "Replay", "Retry", "Close player", "Viewing & Environments"] {
            #expect(PlayerDockText.translatedTitles.contains(title), "\(title)")
        }
        #expect(PlayerDockText.skip(backward: true, seconds: 10, .spanish) == "Retroceder 10 segundos")
        #expect(PlayerDockText.skip(backward: false, seconds: 15, .english) == "Forward 15 seconds")
        #expect(PlayerDockText.speed(1.5, .english) == "1.5 times")
        #expect(PlayerDockText.speed(2, .german) == "2-fach")
        #expect(PlayerDockText.text("Paused", .italian) == "In pausa")
        #expect(PlayerDockText.text("Off", .french) == "Désactivé")
        #expect(PlayerDockText.text("Resume", .spanish) == "Reanudar")
        #expect(PlayerDockText.from("1:18", .german) == "Ab 1:18")
    }

    /// The three next-episode actions in every language, lead's wording (candidate 60).
    @Test func theNextEpisodeActionsHaveEachLanguage() {
        let expected: [String: [NavigationLanguage: String]] = [
            "Play Next": [.portuguese: "Reproduzir o próximo", .french: "Lire le suivant", .spanish: "Reproducir siguiente",
                          .german: "Nächstes abspielen", .italian: "Riproduci successivo", .arabic: "تشغيل التالي"],
            "Choose Version": [.portuguese: "Escolher versão", .french: "Choisir la version", .spanish: "Elegir versión",
                               .german: "Version wählen", .italian: "Scegli versione", .arabic: "اختيار الإصدار"],
            "Resume Next Episode": [.portuguese: "Retomar o próximo episódio", .french: "Reprendre l’épisode suivant",
                                    .spanish: "Reanudar el siguiente episodio", .german: "Nächste Folge fortsetzen",
                                    .italian: "Riprendi l’episodio successivo", .arabic: "استئناف الحلقة التالية"],
        ]
        for (english, rows) in expected {
            #expect(PlayerDockText.text(english, .english) == english)
            #expect(rows.count == 6, "\(english)")
            for (language, text) in rows { #expect(PlayerDockText.text(english, language) == text, "\(english) in \(language)") }
        }
        // The titles the model hands the dock are exactly these keys.
        var choice = PlayerSessionRequest.NextEpisodeCandidate(episodeId: "s1e2", seasonNumber: 1, episodeNumber: 2, title: "Low Tide")
        #expect(choice.nextActionTitle == "Play Next")
        choice.requiresDownloadChoice = true
        #expect(PlayerToolsNextEpisodePresentation(choice).title == "Choose Version")
    }
}
