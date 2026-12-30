/// The page a `keptDestination` opens is worked out just after the panel behind it. A button on it may, for that moment,
/// still belong to the film or track before. These rules say whether such a press is still for what plays now.
enum PlayerPagePress {
    /// The delay of a track inside the film. A retry, a reconnect to the same file and a change of engine or screen
    /// normally keep the stream's id, so they refuse nothing. Only when two copies in the list would share an id does it
    /// depend on the link's ticket; the page is then drawn again with the new one.
    static func admitsDelay(madeFor stream: String, now current: String) -> Bool {
        stream == current
    }

    /// Translate This Track copies the track it was drawn for. `selected` is nil when that kind of track is no longer
    /// chosen, for instance because a loaded one is.
    static func admitsTranslation(madeFor track: String, now selected: String?) -> Bool {
        track == selected
    }

    /// The copy Translate This Track asked for is ready, perhaps long after the press. It is shown, with its page, only
    /// if Subtitle Tools is still open on that same track and no other page lies over it. Otherwise it stays among the
    /// loaded tracks and nothing the viewer sees changes; within the same opening of the film the next press finds it.
    static func showsFinishedCopy(of track: String, now selected: String?, toolsAreOpen: Bool, isCovered: Bool) -> Bool {
        toolsAreOpen && !isCovered && admitsTranslation(madeFor: track, now: selected)
    }
}
