import SwiftUI

/// Values match the YAWF interface_language setting. They are never tab IDs,
/// catalog query languages, track preferences or media identifiers.
enum NavigationLanguage: String, CaseIterable, Sendable {
    case system
    case english = "en"
    case portuguese = "pt-BR"
    case french = "fr"
    case spanish = "es"
    case german = "de"
    case italian = "it"
    case arabic = "ar"

    func resolved(preferred: [String] = Locale.preferredLanguages) -> Self {
        guard self == .system else { return self }
        for tag in preferred {
            let base = tag.lowercased().prefix { $0 != "-" && $0 != "_" }
            if base == "pt" { return .portuguese }
            if let match = Self(rawValue: String(base)), match != .system { return match }
        }
        return .english
    }

    var direction: LayoutDirection { self == .arabic ? .rightToLeft : .leftToRight }

    // Require every supported translation at the call site instead of
    // displaying an untranslated key when a locale is missing.
    private func text(_ en: String, pt: String, fr: String, es: String, de: String, it: String, ar: String) -> String {
        switch self {
        case .system, .english: en
        case .portuguese: pt
        case .french: fr
        case .spanish: es
        case .german: de
        case .italian: it
        case .arabic: ar
        }
    }

    var name: String {
        text("English", pt: "Português (Brasil)", fr: "Français", es: "Español",
             de: "Deutsch", it: "Italiano", ar: "العربية")
    }

    var device: String {
        text("Device language", pt: "Idioma do dispositivo", fr: "Langue de l’appareil", es: "Idioma del dispositivo",
             de: "Gerätesprache", it: "Lingua del dispositivo", ar: "لغة الجهاز")
    }

    var languageTitle: String {
        text("Navigation Language", pt: "Idioma da navegação", fr: "Langue de navigation", es: "Idioma de navegación",
             de: "Navigationssprache", it: "Lingua di navigazione", ar: "لغة التنقل")
    }

    var languageHint: String {
        text("Changes navigation and the tour. Other screens may use English. Audio, subtitles and catalog text stay as they are.",
             pt: "Altera a navegação e o guia. Outras telas podem usar inglês. Não altera o áudio, as legendas nem o catálogo.",
             fr: "Modifie la navigation et la visite guidée. Certains écrans restent en anglais. Audio, sous-titres et catalogue inchangés.",
             es: "Cambia la navegación y la guía. Algunas pantallas siguen en inglés. No cambia el audio, los subtítulos ni el catálogo.",
             de: "Ändert Navigation und Einführung. Einige Ansichten bleiben auf Englisch. Audio, Untertitel und Katalog bleiben unverändert.",
             it: "Cambia la navigazione e la guida. Alcune schermate restano in inglese. Audio, sottotitoli e catalogo non cambiano.",
             ar: "يغيّر لغة التنقل والجولة. قد تبقى بعض الشاشات بالإنجليزية. لا تتغير لغة الصوت أو الترجمة أو نصوص الدليل.")
    }

    var followProfile: String {
        text("Use YAWF profile language", pt: "Usar o idioma do perfil YAWF", fr: "Utiliser la langue du profil YAWF",
             es: "Usar el idioma del perfil de YAWF", de: "Sprache des YAWF-Profils verwenden",
             it: "Usa la lingua del profilo YAWF", ar: "استخدام لغة ملف YAWF الشخصي")
    }

    var sharedHint: String {
        text("Changes also apply to this profile on other devices.", pt: "As alterações também valem para este perfil em outros dispositivos.",
             fr: "Les changements s’appliquent aussi à ce profil sur vos autres appareils.",
             es: "Los cambios también se aplican a este perfil en otros dispositivos.",
             de: "Änderungen gelten auch auf anderen Geräten für dieses Profil.",
             it: "Le modifiche valgono anche per questo profilo su altri dispositivi.",
             ar: "تسري التغييرات أيضًا على هذا الملف الشخصي على أجهزتك الأخرى.")
    }

    var readOnly: String {
        text("Read-only profile", pt: "Perfil somente leitura", fr: "Profil en lecture seule", es: "Perfil de solo lectura",
             de: "Schreibgeschütztes Profil", it: "Profilo di sola lettura", ar: "ملف للقراءة فقط")
    }

    var unavailable: String {
        text("Couldn’t confirm the language.", pt: "Não foi possível confirmar o idioma.", fr: "Impossible de confirmer la langue.",
             es: "No se pudo confirmar el idioma.", de: "Sprache konnte nicht bestätigt werden.",
             it: "Impossibile confermare la lingua.", ar: "تعذّر تأكيد اللغة.")
    }

    var retry: String {
        text("Try Again", pt: "Tentar novamente", fr: "Réessayer", es: "Reintentar", de: "Erneut versuchen", it: "Riprova", ar: "إعادة المحاولة")
    }

    func title(_ tab: SidebarTab) -> String {
        let en = tab.navigationTitle
        switch tab {
        case .discover: return text(en, pt: "Início", fr: "Accueil", es: "Inicio", de: "Start", it: "Home", ar: "الرئيسية")
        case .search: return text(en, pt: "Buscar", fr: "Rechercher", es: "Buscar", de: "Suche", it: "Cerca", ar: "بحث")
        case .library: return text(en, pt: "Biblioteca", fr: "Bibliothèque", es: "Biblioteca", de: "Mediathek", it: "Libreria", ar: "المكتبة")
        case .calendar: return text(en, pt: "Calendário", fr: "Calendrier", es: "Calendario", de: "Kalender", it: "Calendario", ar: "التقويم")
        case .downloads: return text(en, pt: "Downloads", fr: "Téléchargements", es: "Descargas", de: "Downloads", it: "Download", ar: "التنزيلات")
        case .environments: return text(en, pt: "Ambientes", fr: "Environnements", es: "Entornos", de: "Umgebungen", it: "Ambienti", ar: "البيئات")
        case .settings: return text(en, pt: "Ajustes", fr: "Réglages", es: "Ajustes", de: "Einstellungen", it: "Impostazioni", ar: "الإعدادات")
        }
    }

    func list(_ list: UserLibraryEntry.ListType) -> String {
        let en = list.displayName
        switch list {
        case .watchlist: return text(en, pt: "Minha lista", fr: "À regarder", es: "Mi lista", de: "Merkliste", it: "La mia lista", ar: "قائمتي")
        case .favorites: return text(en, pt: "Favoritos", fr: "Favoris", es: "Favoritos", de: "Favoriten", it: "Preferiti", ar: "المفضلة")
        case .history: return text(en, pt: "Histórico", fr: "Historique", es: "Historial", de: "Verlauf", it: "Cronologia", ar: "السجل")
        }
    }

    func open(_ title: String) -> String {
        text("Open \(title)", pt: "Abrir \(title)", fr: "Ouvrir \(title)", es: "Abrir \(title)",
             de: "\(title) öffnen", it: "Apri \(title)", ar: "فتح \(title)")
    }

    func badge(_ tab: SidebarTab, count: Int) -> String {
        let description: String
        switch tab {
        case .downloads: description = text("Active downloads", pt: "Downloads ativos", fr: "Téléchargements en cours", es: "Descargas activas", de: "Aktive Downloads", it: "Download attivi", ar: "التنزيلات النشطة")
        case .settings: description = text("Configuration warnings", pt: "Avisos de configuração", fr: "Alertes de configuration", es: "Avisos de configuración", de: "Konfigurationswarnungen", it: "Avvisi di configurazione", ar: "تنبيهات الإعداد")
        case .calendar: description = text("New episodes", pt: "Novos episódios", fr: "Nouveaux épisodes", es: "Episodios nuevos", de: "Neue Folgen", it: "Nuovi episodi", ar: "الحلقات الجديدة")
        default: return ""
        }
        return "\(description): \(count)"
    }

    var quickJump: String {
        text("Quick Jump", pt: "Acesso rápido", fr: "Accès rapide", es: "Acceso rápido", de: "Schnellzugriff", it: "Accesso rapido", ar: "انتقال سريع")
    }

    var quickPrompt: String {
        text("Find a title, place or setting", pt: "Buscar título, seção ou ajuste", fr: "Titre, section ou réglage",
             es: "Buscar título, sección o ajuste", de: "Titel, Bereich oder Einstellung suchen",
             it: "Cerca titolo, sezione o impostazione", ar: "ابحث عن عنوان أو قسم أو إعداد")
    }

    func search(_ query: String) -> String {
        text("Search for “\(query)”", pt: "Buscar “\(query)”", fr: "Rechercher « \(query) »", es: "Buscar «\(query)»",
             de: "Nach „\(query)“ suchen", it: "Cerca «\(query)»", ar: "البحث عن «\(query)»")
    }

    var tour: String {
        text("Navigation Tour", pt: "Guia de navegação", fr: "Visite guidée", es: "Guía de navegación",
             de: "Einführung", it: "Guida alla navigazione", ar: "جولة التنقل")
    }

    var done: String { text("Done", pt: "OK", fr: "Terminé", es: "Listo", de: "Fertig", it: "Fine", ar: "تم") }
    var next: String { text("Next", pt: "Avançar", fr: "Suivant", es: "Siguiente", de: "Weiter", it: "Avanti", ar: "التالي") }
    var previous: String { text("Previous", pt: "Voltar", fr: "Précédent", es: "Anterior", de: "Zurück", it: "Indietro", ar: "السابق") }
    var cancel: String { text("Cancel", pt: "Cancelar", fr: "Annuler", es: "Cancelar", de: "Abbrechen", it: "Annulla", ar: "إلغاء") }
    var close: String { text("End tour", pt: "Encerrar guia", fr: "Quitter la visite", es: "Finalizar guía", de: "Einführung beenden", it: "Termina guida", ar: "إنهاء الجولة") }

    func lesson(_ stop: NavigationTour.Stop) -> String {
        let en = stop.explanation
        switch stop {
        case .home:
            return text(en, pt: "Continue assistindo a um filme ou ao episódio mais recente.", fr: "Reprenez un film ou le dernier épisode dans Continuer à regarder.",
                        es: "Retoma una película o el último episodio en Seguir viendo.", de: "Unter „Weiterschauen“ findest du deinen Film oder die letzte Folge.",
                        it: "Riprendi un film o l’ultimo episodio in Continua a guardare.", ar: "واصل مشاهدة فيلم أو آخر حلقة من قسم متابعة المشاهدة.")
        case .search:
            return text(en, pt: "Inclua a temporada e o episódio na busca, como “Severance S2E4”.", fr: "Ajoutez la saison et l’épisode au titre, par exemple « Severance S2E4 ».",
                        es: "Añade la temporada y el episodio al título, por ejemplo «Severance S2E4».", de: "Suche mit Staffel und Folge, zum Beispiel „Severance S2E4“.",
                        it: "Aggiungi stagione ed episodio al titolo, come «Severance S2E4».", ar: "أضف رقم الموسم والحلقة إلى العنوان، مثل «Severance S2E4».")
        case .watchlist:
            return text(en, pt: "Encontre os títulos salvos em Biblioteca › Minha lista.", fr: "Retrouvez vos titres enregistrés dans Bibliothèque › À regarder.",
                        es: "Encuentra los títulos guardados en Biblioteca › Mi lista.", de: "Deine gespeicherten Titel findest du in der Mediathek unter „Merkliste“.",
                        it: "Trovi i titoli salvati in Libreria › La mia lista.", ar: "ستجد العناوين المحفوظة ضمن «قائمتي» في المكتبة.")
        case .settings:
            return text(en, pt: "Escolha o reprodutor, as legendas e o tema. Mantenha Ajustes pressionado para rever o guia.",
                        fr: "Choisissez le lecteur, les sous-titres et le thème. Maintenez Réglages pour revoir la visite.",
                        es: "Elige reproductor, subtítulos y tema. Mantén pulsado Ajustes para repetir la guía.",
                        de: "Wähle Player, Untertitel und Design. Halte „Einstellungen“ gedrückt, um die Einführung zu wiederholen.",
                        it: "Scegli lettore, sottotitoli e tema. Tieni premuto Impostazioni per rivedere la guida.",
                        ar: "اختر المشغّل والترجمة والمظهر. اضغط مطولًا على الإعدادات لإعادة الجولة.")
        }
    }
}

extension EnvironmentValues {
    @Entry var vpLanguage: NavigationLanguage = .english
}

extension NavigationLanguage {
    func matchesLanguage(_ query: String) -> Bool {
        let words = "\(languageTitle) navigation language interface language"
        return query.split(whereSeparator: \.isWhitespace).allSatisfy { words.localizedStandardContains(String($0)) }
    }

    var step: String { text("step", pt: "etapa", fr: "étape", es: "paso", de: "Schritt", it: "passaggio", ar: "الخطوة") }
    var goTo: String { text("Go to", pt: "Ir para", fr: "Aller à", es: "Ir a", de: "Gehe zu", it: "Vai a", ar: "انتقل إلى") }
    var movies: String { text("Movies & TV", pt: "Filmes e séries", fr: "Films et séries", es: "Películas y series", de: "Filme und Serien", it: "Film e serie", ar: "أفلام ومسلسلات") }
    var help: String { text("Help", pt: "Ajuda", fr: "Aide", es: "Ayuda", de: "Hilfe", it: "Aiuto", ar: "مساعدة") }
    var back: String { text("Back", pt: "Voltar", fr: "Retour", es: "Atrás", de: "Zurück", it: "Indietro", ar: "رجوع") }
}
