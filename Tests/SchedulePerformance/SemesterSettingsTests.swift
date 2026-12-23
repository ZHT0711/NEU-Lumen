import Foundation

func runSemesterSettingsTests() {
    let autumn = SemesterConfiguration(
        name: "2026 秋", firstWeekSunday: "2026-08-30", teachingWeeks: 16, examWeeks: 2
    )
    let spring = SemesterConfiguration(
        name: "2027 春", firstWeekSunday: "2027-01-03", teachingWeeks: 16, examWeeks: 2
    )
    let winterAcrossYears = SemesterConfiguration(
        name: "跨年学期", firstWeekSunday: "2026-12-27", teachingWeeks: 16, examWeeks: 2
    )
    let afterWinter = SemesterConfiguration(
        name: "跨年后学期", firstWeekSunday: "2027-05-02", teachingWeeks: 8, examWeeks: 0
    )
    let overlap = SemesterConfiguration(
        name: "重叠学期", firstWeekSunday: "2026-12-27", teachingWeeks: 16, examWeeks: 2
    )

    precondition(SemesterConfiguration.isValidSet([]))
    precondition(SemesterConfiguration.isValidSet([autumn, spring]), "Adjacent semesters are allowed")
    precondition(SemesterConfiguration.isValidSet([winterAcrossYears, afterWinter]), "Cross-year weeks must use civil anchors")
    precondition(!SemesterConfiguration.isValidSet([autumn, autumn]), "Exact duplicate semesters are invalid")
    precondition(!SemesterConfiguration.isValidSet([autumn, overlap]), "Overlapping week ranges are invalid")
    precondition(!SemesterConfiguration.isValidSet([winterAcrossYears, spring]), "Cross-year overlap is invalid")
    precondition(!SemesterConfiguration.isValidSet([winterAcrossYears, winterAcrossYears]))

    var monday = autumn
    monday.firstWeekSunday = "2026-08-31"
    precondition(monday.isValid)
    precondition(monday.anchor() == autumn.anchor(), "A date within the week resolves to the same Sunday key")
    precondition(!SemesterConfiguration.isValidSet([monday, autumn]), "Overlap checks normalize to Sunday anchors")

    let badDates = ["2026-8-30", "2026-08-30 ", "2026-02-30", "2026-13-01", "1999-12-26", "2026/08/30", "+2026-08-30"]
    for date in badDates {
        var value = autumn
        value.firstWeekSunday = date
        precondition(!value.isValid && !SemesterConfiguration.isValidSet([value]), "Strict date rejected: \(date)")
    }

    var invalid = autumn
    invalid.name = " \n\t "
    precondition(!SemesterConfiguration.isValidSet([invalid]))
    invalid = autumn
    invalid.teachingWeeks = 0
    precondition(!SemesterConfiguration.isValidSet([invalid]))
    invalid = autumn
    invalid.teachingWeeks = 41
    precondition(!SemesterConfiguration.isValidSet([invalid]))
    invalid = autumn
    invalid.examWeeks = -1
    precondition(!SemesterConfiguration.isValidSet([invalid]))
    invalid = autumn
    invalid.examWeeks = 9
    precondition(!SemesterConfiguration.isValidSet([invalid]))
    invalid = SemesterConfiguration(name: "溢出", firstWeekSunday: "2026-08-30", teachingWeeks: Int.max, examWeeks: Int.max)
    precondition(!SemesterConfiguration.isValidSet([invalid]), "Out-of-range integers must be rejected before week arithmetic")

    var gregorian = Calendar(identifier: .gregorian)
    gregorian.timeZone = TimeZone(identifier: "Asia/Shanghai")!
    let pickedMonday = gregorian.date(from: DateComponents(year: 2027, month: 3, day: 1))!
    let calibrated = SemesterConfiguration.calibrated(
        name: " 校准 ", firstWeekDay: pickedMonday, teachingWeeks: 18, examWeeks: 2, calendar: gregorian
    )
    precondition(calibrated.name == "校准" && calibrated.firstWeekSunday == "2027-02-28" && calibrated.totalWeeks == 20)

    let suite = "NEU-Lumen.SemesterSettingsTests." + UUID().uuidString
    let defaults = UserDefaults(suiteName: suite)!
    defer { defaults.removePersistentDomain(forName: suite) }

    func storageKey(_ account: String) -> String { "lumen.semester." + account }
    func rawData(_ account: String) -> Data? { defaults.data(forKey: storageKey(account)) }
    func storedList(_ account: String) -> [SemesterConfiguration]? {
        rawData(account).flatMap { try? JSONDecoder().decode([SemesterConfiguration].self, from: $0) }
    }

    // Legacy single-object data is read without being rewritten; the first later mutation stores a list.
    let legacy = SemesterConfiguration(
        name: "旧版单学期", firstWeekSunday: "2027-02-28", teachingWeeks: 18, examWeeks: 2
    )
    let legacyData = try! JSONEncoder().encode(legacy)
    defaults.set(legacyData, forKey: storageKey("legacy"))
    let legacySettings = SemesterSettings(defaults: defaults)
    precondition(!legacySettings.isActive(for: "legacy"))
    legacySettings.activate(account: "legacy")
    precondition(legacySettings.isActive(for: "legacy"))
    precondition(!legacySettings.isActive(for: "other") && !legacySettings.isActive(for: ""))
    precondition(legacySettings.configurations == [legacy])
    precondition(legacySettings.configuration == legacy && legacySettings.isCustomized)
    precondition(rawData("legacy") == legacyData, "Reading legacy data must not destroy or rewrite it")

    let legacyBeforeSave = legacySettings.configurations
    precondition(legacySettings.save(overlap) == false)
    precondition(legacySettings.configurations == legacyBeforeSave && rawData("legacy") == legacyData)
    precondition(legacySettings.save(autumn))
    precondition(legacySettings.configurations == [legacy, autumn])
    precondition(storedList("legacy") == [legacy, autumn], "The first write must use the list representation")
    precondition(legacySettings.configuration == autumn && legacySettings.isCustomized)

    let restartedLegacy = SemesterSettings(defaults: defaults)
    restartedLegacy.activate(account: "legacy")
    precondition(restartedLegacy.configurations == [legacy, autumn])
    precondition(restartedLegacy.configuration == autumn)

    // Account isolation, idempotent add, ordering, deletion and legacy reset behavior.
    let profiles = SemesterSettings(defaults: defaults)
    profiles.activate(account: "account-a")
    precondition(!profiles.isActive(for: "account-b"))
    precondition(profiles.save(autumn))
    precondition(profiles.save(spring), "Adjacent semester can be added")
    precondition(profiles.configurations == [autumn, spring] && profiles.configuration == spring)
    precondition(profiles.save(autumn), "Saving an existing identical value is idempotent")
    precondition(profiles.configurations == [spring, autumn])
    precondition(profiles.configurations.filter { $0 == autumn }.count == 1)
    precondition(profiles.configuration == autumn)
    let repeatSave = rawData("account-a")
    precondition(profiles.save(autumn) && rawData("account-a") == repeatSave)

    profiles.activate(account: "account-b")
    precondition(profiles.isActive(for: "account-b") && !profiles.isActive(for: "account-a"))
    precondition(profiles.configurations.isEmpty && profiles.configuration == .bundled && !profiles.isCustomized)
    precondition(rawData("account-b") == nil)
    precondition(profiles.save(winterAcrossYears))
    precondition(profiles.configurations == [winterAcrossYears])

    profiles.activate(account: "account-a")
    precondition(profiles.configurations == [spring, autumn] && profiles.configuration == autumn)
    precondition(profiles.remove(autumn), "Removing the latest item selects the preceding one")
    precondition(profiles.configurations == [spring] && profiles.configuration == spring && profiles.isCustomized)
    precondition(storedList("account-a") == [spring])
    precondition(profiles.remove(spring))
    precondition(profiles.configurations.isEmpty && profiles.configuration == .bundled && !profiles.isCustomized)
    precondition(storedList("account-a") == [], "An empty personal list remains an explicit list")
    let emptyData = rawData("account-a")
    precondition(!profiles.remove(spring) && rawData("account-a") == emptyData)

    // Failed replacements/overlaps and stale writers must preserve both memory and persisted data.
    let guarded = SemesterSettings(defaults: defaults)
    guarded.activate(account: "guarded")
    precondition(guarded.save(autumn) && guarded.save(spring))
    let beforeFailures = rawData("guarded")
    precondition(!guarded.save(overlap), "Adding an overlapping semester must not overwrite")
    precondition(guarded.configurations == [autumn, spring])
    precondition(rawData("guarded") == beforeFailures && guarded.configuration == spring)

    var invalidReplacement = spring
    invalidReplacement.name = " "
    precondition(!guarded.save(invalidReplacement, replacing: spring))
    precondition(guarded.configurations == [autumn, spring] && rawData("guarded") == beforeFailures)

    let autumnUpdated = SemesterConfiguration(
        name: "2026 秋（修订）", firstWeekSunday: "2026-08-30", teachingWeeks: 15, examWeeks: 2
    )
    precondition(guarded.save(autumnUpdated, replacing: autumn))
    precondition(guarded.configurations == [spring, autumnUpdated] && guarded.configuration == autumnUpdated)
    let afterReplacement = rawData("guarded")
    precondition(!guarded.save(afterWinter, replacing: autumn), "A stale original value must fail")
    precondition(guarded.configurations == [spring, autumnUpdated] && rawData("guarded") == afterReplacement)

    let firstWriter = SemesterSettings(defaults: defaults)
    let staleWriter = SemesterSettings(defaults: defaults)
    firstWriter.activate(account: "concurrent")
    staleWriter.activate(account: "concurrent")
    precondition(firstWriter.save(autumn))
    precondition(!staleWriter.save(spring), "A writer whose snapshot is stale must not overwrite")
    precondition(staleWriter.configurations.isEmpty)
    precondition(storedList("concurrent") == [autumn])
    let freshReader = SemesterSettings(defaults: defaults)
    freshReader.activate(account: "concurrent")
    precondition(freshReader.configurations == [autumn])

    // Restore, restart and empty-list fallback receive the same validation and snapshot guards.
    let restoreSettings = SemesterSettings(defaults: defaults)
    restoreSettings.activate(account: "restore")
    precondition(restoreSettings.restore([spring, autumn]))
    precondition(restoreSettings.configurations == [spring, autumn])
    precondition(restoreSettings.configuration == autumn && restoreSettings.isCustomized)
    let restoredData = rawData("restore")
    precondition(!restoreSettings.restore([spring, spring]), "Duplicate restore input is invalid")
    precondition(!restoreSettings.restore([autumn, winterAcrossYears]), "Overlapping restore input is invalid")
    precondition(restoreSettings.configurations == [spring, autumn] && rawData("restore") == restoredData)

    let restarted = SemesterSettings(defaults: defaults)
    restarted.activate(account: "restore")
    precondition(restarted.configurations == [spring, autumn] && restarted.configuration == autumn)

    restarted.reset()
    precondition(rawData("restore") == nil && restarted.configurations.isEmpty)
    precondition(restarted.configuration == .bundled && !restarted.isCustomized)
    precondition(restarted.restore([autumn, spring]))
    precondition(restarted.configurations == [autumn, spring] && restarted.configuration == spring)
    precondition(restarted.restore([]))
    precondition(restarted.configurations.isEmpty && restarted.configuration == .bundled && !restarted.isCustomized)
    precondition(storedList("restore") == [], "Empty restore stores an empty list instead of the bundled calendar")

    let restartedEmpty = SemesterSettings(defaults: defaults)
    restartedEmpty.activate(account: "restore")
    precondition(restartedEmpty.configurations.isEmpty && restartedEmpty.configuration == .bundled && !restartedEmpty.isCustomized)

    let inactive = SemesterSettings(defaults: defaults)
    precondition(!inactive.save(autumn))
    precondition(!inactive.restore([autumn]))
    precondition(!inactive.remove(autumn))
    precondition(inactive.configurations.isEmpty && inactive.configuration == .bundled)

    print("PASS: semester settings validation, legacy migration, account isolation, CRUD, conflict safety, restore and restart")
}
