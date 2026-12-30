import Foundation
import Testing
@testable import VPStudio

/// Day labels come from one formatter per template and locale instead of a new
/// formatter per label. The strings must be exactly what a fresh formatter gives.
@Suite("Release calendar day labels")
struct ReleaseCalendarDayLabelsTests {
    private static let templates = ["EEEEE", "EEEE", "MMM d", "MMM d y", "EEEE MMMM d", "EEEE MMMM d yyyy", "LLLL yyyy", "yyyyMMdd"]
    private static let locales = ["en_US", "en_GB", "fr_FR", "de_DE", "ar", "ja_JP"].map(Locale.init(identifier:))
    private static let days = ["2024-02-29", "2026-01-01", "2026-12-23", "2027-07-04"].compactMap(ReleaseCalendarDay.init(rawValue:))
    private static var utc: Calendar { ReleaseCalendarDay.gregorianUTC }

    /// The label as it was built before: a formatter of its own.
    private func fresh(_ day: ReleaseCalendarDay, _ template: String, _ locale: Locale) -> String {
        let formatter = DateFormatter()
        formatter.locale = locale
        formatter.calendar = ReleaseCalendarDay.gregorianUTC
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.setLocalizedDateFormatFromTemplate(template)
        return formatter.string(from: day.date)
    }

    @Test func everyLabelIsWhatAFreshFormatterGives() {
        #expect(Self.days.count == 4)
        for locale in Self.locales {
            for template in Self.templates {
                for day in Self.days {
                    // Twice: the first call builds the formatter, the second reuses it.
                    let first = day.label(template: template, locale: locale)
                    let second = day.label(template: template, locale: locale)
                    let expected = fresh(day, template, locale)
                    #expect(first == expected, "\(locale.identifier) \(template) \(day.rawValue)")
                    #expect(second == expected, "\(locale.identifier) \(template) \(day.rawValue), reused")
                }
            }
        }
    }

    @Test func aMonthOfLabelsBuildsOneFormatterPerTemplate() throws {
        let labels = ReleaseCalendarDayLabels()
        let locale = Locale(identifier: "en_US")
        var day = try #require(ReleaseCalendarDay(rawValue: "2026-11-29"))
        var seen = Set<String>()
        for _ in 0..<42 {
            seen.insert(labels.string(for: day.date, template: "EEEE MMMM d yyyy", locale: locale, calendar: Self.utc))
            _ = labels.string(for: day.date, template: "EEEEE", locale: locale, calendar: Self.utc)
            day = try #require(day.adding(days: 1))
        }
        #expect(seen.count == 42, "42 different days gave \(seen.count) labels")
        #expect(labels.builtCount == 2)
    }

    @Test func eachLocaleGetsItsOwnFormatter() throws {
        let labels = ReleaseCalendarDayLabels()
        let day = try #require(ReleaseCalendarDay(rawValue: "2026-12-23"))
        let english = labels.string(for: day.date, template: "EEEE MMMM d", locale: Locale(identifier: "en_US"), calendar: Self.utc)
        let french = labels.string(for: day.date, template: "EEEE MMMM d", locale: Locale(identifier: "fr_FR"), calendar: Self.utc)
        #expect(english != french, "\(english) / \(french)")
        #expect(labels.string(for: day.date, template: "EEEE MMMM d", locale: Locale(identifier: "en_US"), calendar: Self.utc) == english)
        #expect(labels.builtCount == 2)
    }

    @Test func labelsAskedForFromSeveralThreadsAtOnceAreAllRight() async throws {
        let labels = ReleaseCalendarDayLabels()
        let locale = Locale(identifier: "en_US")
        let day = try #require(ReleaseCalendarDay(rawValue: "2026-12-23"))
        let date = day.date
        let utc = Self.utc
        let expected = fresh(day, "EEEE MMMM d yyyy", locale)
        let wrong = await withTaskGroup(of: Int.self) { group in
            for _ in 0..<8 {
                group.addTask {
                    var mismatches = 0
                    for _ in 0..<200 where labels.string(for: date, template: "EEEE MMMM d yyyy", locale: locale, calendar: utc) != expected {
                        mismatches += 1
                    }
                    return mismatches
                }
            }
            var total = 0
            for await count in group { total += count }
            return total
        }
        #expect(wrong == 0)
        #expect(labels.builtCount == 1)
    }

    @Test func theStoreOfFormattersCannotGrowWithoutEnd() throws {
        let labels = ReleaseCalendarDayLabels()
        let day = try #require(ReleaseCalendarDay(rawValue: "2026-12-23"))
        let locale = Locale(identifier: "en_US")
        for index in 0..<200 {
            // Distinct templates: a literal suffix changes the template, not the date fields.
            _ = labels.string(for: day.date, template: "MMM d y '\(index)'", locale: locale, calendar: Self.utc)
        }
        #expect(labels.builtCount == 200)
        #expect(labels.heldCount <= 64, "\(labels.heldCount) formatters held")
        #expect(labels.string(for: day.date, template: "MMM d", locale: locale, calendar: Self.utc) == fresh(day, "MMM d", locale))
    }

    /// A release day is a civil day: its label is formatted in UTC whatever zone the
    /// viewer is in. But the store itself must never hand a formatter built for one
    /// zone or calendar to a request for another.
    @Test func aDifferentZoneOrCalendarIsADifferentFormatterNeverAStaleOne() throws {
        let labels = ReleaseCalendarDayLabels()
        let locale = Locale(identifier: "en_US")
        let day = try #require(ReleaseCalendarDay(rawValue: "2026-12-23"))
        func calendar(_ identifier: Calendar.Identifier, zone: String) throws -> Calendar {
            var calendar = Calendar(identifier: identifier)
            calendar.timeZone = try #require(TimeZone(identifier: zone))
            return calendar
        }
        let utc = labels.string(for: day.date, template: "EEEE MMMM d", locale: locale, calendar: Self.utc)
        #expect(utc == "Wednesday, December 23")
        // Noon UTC is already the next day fourteen hours east, and still the same day eleven hours west.
        let east = labels.string(for: day.date, template: "EEEE MMMM d", locale: locale,
                                 calendar: try calendar(.gregorian, zone: "Pacific/Kiritimati"))
        let west = labels.string(for: day.date, template: "EEEE MMMM d", locale: locale,
                                 calendar: try calendar(.gregorian, zone: "Pacific/Pago_Pago"))
        #expect(east == "Thursday, December 24", "\(east)")
        #expect(west == "Wednesday, December 23", "\(west)")
        let other = labels.string(for: day.date, template: "EEEE MMMM d y", locale: locale,
                                  calendar: try calendar(.buddhist, zone: "UTC"))
        #expect(other.contains("2569"), "the Buddhist calendar's year: \(other)")
        // And the first zone's answer is unchanged afterwards.
        #expect(labels.string(for: day.date, template: "EEEE MMMM d", locale: locale, calendar: Self.utc) == utc)
        #expect(labels.builtCount == 4)
    }

    /// After a system locale, zone or clock change no formatter built before it is used
    /// again: the store is empty, and the next label comes from a formatter built after
    /// the change. Counted one step at a time, so a formatter that survived the change
    /// would show as an ask that built nothing.
    @Test func aSystemLocaleOrZoneChangeStartsAgainFromNothing() throws {
        let center = NotificationCenter()
        let labels = ReleaseCalendarDayLabels(notifications: center)
        let day = try #require(ReleaseCalendarDay(rawValue: "2026-12-23"))
        let locale = Locale(identifier: "en_US")
        func ask() -> String { labels.string(for: day.date, template: "MMM d", locale: locale, calendar: Self.utc) }

        let first = ask()
        #expect(labels.builtCount == 1 && labels.heldCount == 1)
        #expect(ask() == first)
        #expect(labels.builtCount == 1, "a second ask with nothing changed built another formatter")

        var built = 1
        for name in [NSLocale.currentLocaleDidChangeNotification, Notification.Name.NSSystemTimeZoneDidChange,
                     Notification.Name.NSSystemClockDidChange] {
            center.post(name: name, object: nil)
            #expect(labels.heldCount == 0, "\(name.rawValue) left a formatter behind")
            #expect(labels.builtCount == built, "\(name.rawValue) built a formatter by itself")
            #expect(ask() == first)
            built += 1
            #expect(labels.builtCount == built, "after \(name.rawValue) the label came from a formatter built before it")
            #expect(labels.heldCount == 1)
            // And that new one is then reused until the next change.
            #expect(ask() == first)
            #expect(labels.builtCount == built)
        }
        // One to begin with and one after each of the three changes.
        #expect(labels.builtCount == 4)
    }

    /// The app's own labels do not move when the viewer's zone does: the day shown is the release's.
    @Test func theAppsLabelsAreTheSameCivilDayInEveryZone() throws {
        let day = try #require(ReleaseCalendarDay(rawValue: "2026-12-31"))
        let label = day.label(template: "EEEE MMMM d y", locale: Locale(identifier: "en_US"))
        #expect(label == "Thursday, December 31, 2026", "\(label)")
        #expect(ReleaseCalendarDay.gregorianUTC.timeZone.secondsFromGMT() == 0)
    }
}
