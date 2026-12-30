import Foundation

/// The player dock in the navigation language. Unknown titles stay as given,
/// so a new control shows English rather than a key.
enum PlayerDockText {
    private typealias Row = (pt: String, fr: String, es: String, de: String, it: String, ar: String)

    private static let table: [String: Row] = [
        "Mute": ("Silenciar", "Couper le son", "Silenciar", "Stumm", "Muto", "كتم الصوت"),
        "Unmute": ("Ativar som", "Rétablir le son", "Activar sonido", "Ton an", "Audio", "إلغاء الكتم"),
        "Player Tools": ("Ferramentas do player", "Outils du lecteur", "Herramientas del reproductor", "Player-Werkzeuge", "Strumenti del player", "أدوات المشغل"),
        "Tools": ("Ferramentas", "Outils", "Herramientas", "Werkzeuge", "Strumenti", "الأدوات"),
        "Speed": ("Velocidade", "Vitesse", "Velocidad", "Tempo", "Velocità", "السرعة"),
        "Playback speed": ("Velocidade de reprodução", "Vitesse de lecture", "Velocidad de reproducción", "Wiedergabetempo", "Velocità di riproduzione", "سرعة التشغيل"),
        "Subtitles": ("Legendas", "Sous-titres", "Subtítulos", "Untertitel", "Sottotitoli", "الترجمة"),
        "Expand": ("Expandir", "Agrandir", "Expandir", "Erweitern", "Espandi", "توسيع"),
        "Expand view": ("Expandir visualização", "Agrandir la vue", "Expandir vista", "Ansicht erweitern", "Espandi vista", "توسيع العرض"),
        "Exit fullscreen": ("Sair da tela cheia", "Quitter le plein écran", "Salir de pantalla completa", "Vollbild beenden", "Esci da schermo intero", "إنهاء ملء الشاشة"),
        "Resize": ("Redimensionar", "Redimensionner", "Redimensionar", "Größe", "Ridimensiona", "تغيير الحجم"),
        "Free Resize": ("Redimensionar livremente", "Redimensionnement libre", "Tamaño libre", "Freie Größe", "Ridimensionamento libero", "تغيير الحجم بحرية"),
        "Fit": ("Ajustar", "Ajuster", "Ajustar", "Anpassen", "Adatta", "ملاءمة"),
        "Fit window to video": ("Ajustar janela ao vídeo", "Ajuster la fenêtre à la vidéo", "Ajustar ventana al vídeo", "Fenster an Video anpassen", "Adatta finestra al video", "ملاءمة النافذة للفيديو"),
        "Viewing": ("Visualização", "Affichage", "Visualización", "Ansicht", "Visione", "العرض"),
        "Viewing & Environments": ("Visualização e ambientes", "Affichage et environnements", "Visualización y entornos", "Ansicht und Umgebungen", "Visione e ambienti", "العرض والبيئات"),
        "Picture": ("Imagem", "Image", "Imagen", "Bild", "Immagine", "الصورة"),
        "Audio": ("Áudio", "Audio", "Audio", "Audio", "Audio", "الصوت"),
        "Chapters": ("Capítulos", "Chapitres", "Capítulos", "Kapitel", "Capitoli", "الفصول"),
        "Episodes": ("Episódios", "Épisodes", "Episodios", "Folgen", "Episodi", "الحلقات"),
        "Jump": ("Pular para", "Aller à", "Saltar", "Springen", "Vai a", "انتقال"),
        "Versions": ("Versões", "Versions", "Versiones", "Versionen", "Versioni", "الإصدارات"),
        "Zoom": ("Zoom", "Zoom", "Zoom", "Zoom", "Zoom", "التكبير"),
        "Window fit": ("Ajuste da janela", "Ajustement de la fenêtre", "Ajuste de ventana", "Fensteranpassung", "Adattamento finestra", "ملاءمة النافذة"),
        "Play": ("Reproduzir", "Lecture", "Reproducir", "Abspielen", "Riproduci", "تشغيل"),
        "Pause": ("Pausar", "Pause", "Pausa", "Pause", "Pausa", "إيقاف مؤقت"),
        "Replay": ("Assistir de novo", "Revoir", "Volver a ver", "Erneut abspielen", "Riguarda", "إعادة التشغيل"),
        "Retry": ("Tentar novamente", "Réessayer", "Reintentar", "Erneut versuchen", "Riprova", "إعادة المحاولة"),
        "Close": ("Fechar", "Fermer", "Cerrar", "Schließen", "Chiudi", "إغلاق"),
        "Close player": ("Fechar player", "Fermer le lecteur", "Cerrar reproductor", "Player schließen", "Chiudi player", "إغلاق المشغل"),
        // Title page.
        "Resume on YAWF": ("Retomar no YAWF", "Reprendre sur YAWF", "Reanudar en YAWF", "Auf YAWF fortsetzen", "Riprendi su YAWF", "استئناف على YAWF"),
        "Resume": ("Retomar", "Reprendre", "Reanudar", "Fortsetzen", "Riprendi", "استئناف"),
        "Select Episode": ("Escolher episódio", "Choisir un épisode", "Elegir episodio", "Folge wählen", "Scegli episodio", "اختر حلقة"),
        "Next Episode": ("Próximo episódio", "Épisode suivant", "Siguiente episodio", "Nächste Folge", "Episodio successivo", "الحلقة التالية"),
        "Opening…": ("Abrindo…", "Ouverture…", "Abriendo…", "Wird geöffnet…", "Apertura…", "جارٍ الفتح…"),
        "Watchlist": ("Minha lista", "Ma liste", "Mi lista", "Merkliste", "La mia lista", "قائمة المشاهدة"),
        "Sources": ("Fontes", "Sources", "Fuentes", "Quellen", "Fonti", "المصادر"),
        "Cancel": ("Cancelar", "Annuler", "Cancelar", "Abbrechen", "Annulla", "إلغاء"),
        "Cancel opening video": ("Cancelar abertura do vídeo", "Annuler l’ouverture de la vidéo", "Cancelar apertura del vídeo", "Öffnen abbrechen", "Annulla apertura del video", "إلغاء فتح الفيديو"),
        "Add to Watchlist": ("Adicionar à Minha lista", "Ajouter à Ma liste", "Añadir a Mi lista", "Zur Merkliste hinzufügen", "Aggiungi alla mia lista", "إضافة إلى قائمة المشاهدة"),
        "Remove from Watchlist": ("Remover da Minha lista", "Retirer de Ma liste", "Quitar de Mi lista", "Von der Merkliste entfernen", "Rimuovi dalla mia lista", "إزالة من قائمة المشاهدة"),
        "Add to Favorites": ("Adicionar aos favoritos", "Ajouter aux favoris", "Añadir a favoritos", "Zu Favoriten hinzufügen", "Aggiungi ai preferiti", "إضافة إلى المفضلة"),
        "Remove from Favorites": ("Remover dos favoritos", "Retirer des favoris", "Quitar de favoritos", "Aus Favoriten entfernen", "Rimuovi dai preferiti", "إزالة من المفضلة"),
        "Rate title": ("Avaliar título", "Noter le titre", "Valorar título", "Titel bewerten", "Valuta titolo", "تقييم العنوان"),
        "Edit rating": ("Editar avaliação", "Modifier la note", "Editar valoración", "Bewertung ändern", "Modifica valutazione", "تعديل التقييم"),
        "Browse Episodes": ("Ver episódios", "Parcourir les épisodes", "Ver episodios", "Folgen durchsuchen", "Sfoglia episodi", "تصفح الحلقات"),
        "On this device": ("Neste dispositivo", "Sur cet appareil", "En este dispositivo", "Auf diesem Gerät", "Su questo dispositivo", "على هذا الجهاز"),
        "Rate": ("Avaliar", "Noter", "Valorar", "Bewerten", "Valuta", "تقييم"),
        "Watched": ("Assistido", "Vu", "Visto", "Gesehen", "Visto", "تمت المشاهدة"),
        "In Progress": ("Em andamento", "En cours", "En curso", "Begonnen", "In corso", "قيد المشاهدة"),
        "Not watched": ("Não assistido", "Non vu", "No visto", "Nicht gesehen", "Non visto", "لم تتم المشاهدة"),
        "Not in this device’s history": ("Não está no histórico deste dispositivo", "Pas dans l’historique de cet appareil", "No está en el historial de este dispositivo", "Nicht im Verlauf dieses Geräts", "Non è nella cronologia di questo dispositivo", "ليس في سجل هذا الجهاز"),
        "Select an episode": ("Escolha um episódio", "Choisissez un épisode", "Elige un episodio", "Folge auswählen", "Scegli un episodio", "اختر حلقة"),
        "Rewatch in Progress": ("Revendo", "Revisionnage en cours", "Volviendo a ver", "Erneut begonnen", "Rivisione in corso", "إعادة مشاهدة جارية"),
        "Mark Watched": ("Marcar como assistido", "Marquer comme vu", "Marcar como visto", "Als gesehen markieren", "Segna come visto", "تحديد كمُشاهد"),
        "Mark Unwatched": ("Marcar como não assistido", "Marquer comme non vu", "Marcar como no visto", "Als ungesehen markieren", "Segna come non visto", "تحديد كغير مُشاهد"),
        "Like": ("Gostei", "J’aime", "Me gusta", "Gefällt mir", "Mi piace", "أعجبني"),
        "Dislike": ("Não gostei", "Je n’aime pas", "No me gusta", "Gefällt mir nicht", "Non mi piace", "لم يعجبني"),
        "Clear rating": ("Limpar avaliação", "Effacer la note", "Borrar valoración", "Bewertung löschen", "Cancella valutazione", "مسح التقييم"),
        "Clear Watched Mark": ("Desmarcar assistido", "Retirer la marque vu", "Quitar marca de visto", "Markierung entfernen", "Rimuovi segno di visto", "إزالة علامة المشاهدة"),
        "Would I Like This?": ("Vou gostar disto?", "Est-ce que ça me plaira ?", "¿Me gustará?", "Gefällt mir das?", "Mi piacerà?", "هل سيعجبني؟"),
        "Movie": ("Filme", "Film", "Película", "Film", "Film", "فيلم"),
        "TV Show": ("Série", "Série", "Serie", "Serie", "Serie TV", "مسلسل"),
        // Spoken values.
        "Playing": ("Reproduzindo", "En lecture", "Reproduciendo", "Wird abgespielt", "In riproduzione", "قيد التشغيل"),
        "Paused": ("Pausado", "En pause", "En pausa", "Pausiert", "In pausa", "متوقف مؤقتًا"),
        "Buffering": ("Carregando", "Mise en mémoire tampon", "Cargando", "Puffern", "Caricamento", "جارٍ التحميل"),
        "Preparing": ("Preparando", "Préparation", "Preparando", "Wird vorbereitet", "Preparazione", "جارٍ التحضير"),
        "Ended": ("Terminado", "Terminé", "Terminado", "Beendet", "Terminato", "انتهى"),
        "Failed": ("Falhou", "Échec", "Error", "Fehlgeschlagen", "Non riuscito", "فشل"),
        "On": ("Ativado", "Activé", "Activado", "Ein", "Attivo", "تشغيل"),
        "Off": ("Desativado", "Désactivé", "Desactivado", "Aus", "Disattivato", "إيقاف"),
        // Title page bar and Home's Featured banner.
        "Back": ("Voltar", "Retour", "Atrás", "Zurück", "Indietro", "رجوع"),
        "Share title": ("Compartilhar título", "Partager le titre", "Compartir título", "Titel teilen", "Condividi titolo", "مشاركة العنوان"),
        "More Info": ("Mais informações", "Plus d’infos", "Más información", "Mehr Infos", "Altre info", "مزيد من المعلومات"),
        "Checking…": ("Verificando…", "Vérification…", "Comprobando…", "Wird geprüft…", "Verifica…", "جارٍ التحقق…"),
        "In Watchlist": ("Na Minha lista", "Dans Ma liste", "En Mi lista", "Auf der Merkliste", "Nella mia lista", "في قائمة المشاهدة"),
        // Dock shortcuts, the expand control and the timeline (acceptance, candidate 58).
        "Browse episodes": ("Ver episódios", "Parcourir les épisodes", "Ver episodios", "Folgen durchsuchen", "Sfoglia episodi", "تصفح الحلقات"),
        "Expand view options": ("Opções de visualização expandida", "Options de la vue agrandie", "Opciones de vista expandida", "Optionen für erweiterte Ansicht", "Opzioni vista espansa", "خيارات العرض الموسع"),
        "Expand…": ("Expandir…", "Agrandir…", "Expandir…", "Erweitern…", "Espandi…", "توسيع…"),
        "Cancel expansion": ("Cancelar expansão", "Annuler l’agrandissement", "Cancelar expansión", "Erweitern abbrechen", "Annulla espansione", "إلغاء التوسيع"),
        "Changing view": ("Mudando a visualização", "Changement de vue", "Cambiando la vista", "Ansicht wird geändert", "Cambio vista", "جارٍ تغيير العرض"),
        // Why a control in the dock, or the room's Subtitles, waits.
        "Reconnecting": ("Reconectando", "Reconnexion", "Reconectando", "Verbindung wird wiederhergestellt", "Riconnessione", "جارٍ إعادة الاتصال"),
        "Getting ready": ("Preparando", "Préparation", "Preparando", "Wird vorbereitet", "Preparazione", "جارٍ التحضير"),
        "Press Play first": ("Toque em Reproduzir primeiro", "Touchez d’abord Lecture", "Pulsa antes Reproducir", "Zuerst Abspielen drücken", "Premi prima Riproduci", "اضغط على تشغيل أولاً"),
        "Shown in the room": ("Disponível no ambiente", "Disponible dans l’environnement", "Disponible en el entorno", "In der Umgebung verfügbar", "Disponibile nell’ambiente", "متاح في البيئة"),
        "Not available in a room": ("Indisponível em um ambiente", "Non disponible dans un environnement", "No disponible en un entorno", "In einer Umgebung nicht verfügbar", "Non disponibile in un ambiente", "غير متاح داخل بيئة"),
        "Not available after the end": ("Indisponível após o fim", "Non disponible après la fin", "No disponible tras el final", "Nach dem Ende nicht verfügbar", "Non disponibile dopo la fine", "غير متاح بعد النهاية"),
        "Not available for this video": ("Indisponível para este vídeo", "Non disponible pour cette vidéo", "No disponible para este vídeo", "Für dieses Video nicht verfügbar", "Non disponibile per questo video", "غير متاح لهذا الفيديو"),
        // Subtitle Sync, the row that matches a spoken line.
        "Match a line": ("Combinar uma fala", "Associer une réplique", "Ajustar a una frase", "Zeile zuordnen", "Abbina una battuta", "مطابقة جملة"),
        "Tap as the line starts": ("Toque quando a fala começar", "Touchez quand la réplique commence", "Pulsa cuando empiece la frase", "Beim Beginn der Zeile tippen", "Tocca quando inizia la battuta", "اضغط عند بدء الجملة"),
        "Only for subtitle files": ("Só para arquivos de legenda", "Seulement pour les fichiers de sous-titres", "Solo para archivos de subtítulos", "Nur für Untertiteldateien", "Solo per file di sottotitoli", "لملفات الترجمة فقط"),
        "Opening": ("Abrindo", "Ouverture", "Abriendo", "Öffnet", "Apertura", "فتح"),
        "Playback position": ("Posição de reprodução", "Position de lecture", "Posición de reproducción", "Wiedergabeposition", "Posizione di riproduzione", "موضع التشغيل"),
        "Volume": ("Volume", "Volume", "Volumen", "Lautstärke", "Volume", "مستوى الصوت"),
        // Next-episode actions (PlayerSessionRequest.nextActionTitle and the dock), lead's wording, candidate 60.
        "Play Next": ("Reproduzir o próximo", "Lire le suivant", "Reproducir siguiente", "Nächstes abspielen", "Riproduci successivo", "تشغيل التالي"),
        "Choose Version": ("Escolher versão", "Choisir la version", "Elegir versión", "Version wählen", "Scegli versione", "اختيار الإصدار"),
        "Resume Next Episode": ("Retomar o próximo episódio", "Reprendre l’épisode suivant", "Reanudar el siguiente episodio", "Nächste Folge fortsetzen", "Riprendi l’episodio successivo", "استئناف الحلقة التالية"),
        // The dock Next button's drawn fallback when no episode number is known.
        "Next": ("Próximo", "Suivant", "Siguiente", "Nächste", "Prossimo", "التالي"),
    ]

    /// Dock captions sit under a 60 pt button. Where the full name runs
    /// long, the caption uses a shorter word; the label keeps the full name.
    private static let captions: [String: Row] = [
        "Mute": ("Mudo", "Muet", "Silencio", "Stumm", "Muto", "كتم"),
        "Unmute": ("Som", "Son", "Sonido", "Ton", "Audio", "صوت"),
        "Resize": ("Tamanho", "Taille", "Tamaño", "Größe", "Misura", "الحجم"),
        "Viewing": ("Ver", "Vue", "Vista", "Ansicht", "Vista", "العرض"),
        "Replay": ("De novo", "Revoir", "Repetir", "Erneut", "Riguarda", "إعادة"),
    ]

    /// A short caption for the dock face, falling back to the full name.
    static func caption(_ english: String, _ language: NavigationLanguage) -> String {
        guard language != .system, language != .english, let row = captions[english] else { return text(english, language) }
        switch language {
        case .system, .english: return english
        case .portuguese: return row.pt
        case .french: return row.fr
        case .spanish: return row.es
        case .german: return row.de
        case .italian: return row.it
        case .arabic: return row.ar
        }
    }

    static func text(_ english: String, _ language: NavigationLanguage) -> String {
        guard let row = table[english] else { return english }
        switch language {
        case .system, .english: return english
        case .portuguese: return row.pt
        case .french: return row.fr
        case .spanish: return row.es
        case .german: return row.de
        case .italian: return row.it
        case .arabic: return row.ar
        }
    }

    static func skip(backward: Bool, seconds: Int, _ language: NavigationLanguage) -> String {
        switch language {
        case .system, .english: return backward ? "Back \(seconds) seconds" : "Forward \(seconds) seconds"
        case .portuguese: return backward ? "Voltar \(seconds) segundos" : "Avançar \(seconds) segundos"
        case .french: return backward ? "Reculer de \(seconds) secondes" : "Avancer de \(seconds) secondes"
        case .spanish: return backward ? "Retroceder \(seconds) segundos" : "Avanzar \(seconds) segundos"
        case .german: return backward ? "\(seconds) Sekunden zurück" : "\(seconds) Sekunden vor"
        case .italian: return backward ? "Indietro di \(seconds) secondi" : "Avanti di \(seconds) secondi"
        case .arabic: return backward ? "رجوع \(seconds) ثانية" : "تقديم \(seconds) ثانية"
        }
    }

    static var translatedTitles: [String] { Array(table.keys) }

    /// An action's spoken label with the title it acts on. English keeps its
    /// sentence ("Play Dune"); other languages say the action, then the title
    /// ("Lecture, Dune"), so no sentence is built from translated pieces.
    static func action(_ english: String, title: String, _ language: NavigationLanguage) -> String {
        switch language {
        case .system, .english: return "\(english) \(title)"
        default: return "\(text(english, language)), \(title)"
        }
    }

    /// The timeline's spoken position, one whole phrase per language: "1:24 of 5:00".
    static func position(_ elapsed: String, of total: String, _ language: NavigationLanguage) -> String {
        switch language {
        case .system, .english: return "\(elapsed) of \(total)"
        case .portuguese: return "\(elapsed) de \(total)"
        case .french: return "\(elapsed) sur \(total)"
        case .spanish: return "\(elapsed) de \(total)"
        case .german: return "\(elapsed) von \(total)"
        case .italian: return "\(elapsed) di \(total)"
        case .arabic: return "\(elapsed) من \(total)"
        }
    }

    static func from(_ time: String, _ language: NavigationLanguage) -> String {
        switch language {
        case .system, .english: return "From \(time)"
        case .portuguese: return "A partir de \(time)"
        case .french: return "À partir de \(time)"
        case .spanish: return "Desde \(time)"
        case .german: return "Ab \(time)"
        case .italian: return "Da \(time)"
        case .arabic: return "من \(time)"
        }
    }

    static func speed(_ rate: Float, _ language: NavigationLanguage) -> String {
        let value = String(format: "%g", rate)
        switch language {
        case .system, .english: return "\(value) times"
        case .portuguese: return "\(value) vezes"
        case .french: return "\(value) fois"
        case .spanish: return "\(value) veces"
        case .german: return "\(value)-fach"
        case .italian: return "\(value) volte"
        case .arabic: return "\(value) مرة"
        }
    }
}
