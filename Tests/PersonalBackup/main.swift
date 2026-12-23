import Foundation

func expectInvalid(_ operation: () throws -> Void) throws {
    do {
        try operation()
        preconditionFailure("Invalid personal backup was accepted")
    } catch PersonalBackup.BackupError.invalidFile {}
}

let settings = PersonalBackup.Settings(
    quickServiceCount: 8,
    campus: "hunnan",
    semester: .bundled,
    smartHolidays: false,
    schoolDayOverrides: ["2026-10-01": .normal, "2026-10-02": .rest],
    replacementDays: ["2026-10-01": "2026-09-28"]
)
let savedAt = Date(timeIntervalSince1970: 1_800_000_000)
let remoteOverlap = PlannerEvent(id: "shared", name: "远端标题", dateIso: "2026-11-24", startMinutes: 510, endMinutes: 555)
let remoteOnly = PlannerEvent(id: "remote", name: "远端新增", dateIso: "2026-11-27", startMinutes: 1439, endMinutes: 1440,
                              room: "活动室", note: "准备材料")
let original = PersonalBackup(settings: settings, favoriteIDs: ["service.2", "service.1"],
                              events: [remoteOverlap, remoteOnly], savedAt: savedAt)
let data = try original.encoded()
let restored = try PersonalBackup.decode(data)
precondition(restored.version == 1 && restored.savedAt == savedAt)
precondition(restored.settings.quickServiceCount == 8 && restored.settings.campus == "hunnan")
precondition(restored.settings.semester == .bundled && !restored.settings.smartHolidays)
precondition(restored.settings.schoolDayOverrides == settings.schoolDayOverrides)
precondition(restored.settings.replacementDays == settings.replacementDays)
precondition(restored.favoriteIDs == original.favoriteIDs && restored.events == original.events)
let reencoded = try restored.encoded()
precondition(data == reencoded, "Round-tripping should preserve the canonical backup")

let json = try JSONSerialization.jsonObject(with: data) as! [String: Any]
precondition(Set(json.keys) == ["version", "savedAt", "settings", "favoriteIDs", "events"])
let settingKeys = (json["settings"] as! [String: Any]).keys
precondition(Set(settingKeys) == ["quickServiceCount", "campus", "semester", "smartHolidays", "schoolDayOverrides", "replacementDays"])
precondition(restored.settings.personalSemesters == [.bundled], "Single-semester backups should stay on the legacy field")

var localOverlap = remoteOverlap
localOverlap.name = "保留本机改动"
var localOnly = remoteOverlap
localOnly.id = "local"
let merged = restored.mergingEvents(into: [localOverlap, localOnly])
precondition(merged == [localOverlap, localOnly, remoteOnly])
precondition(restored.mergingEvents(into: merged) == merged, "Repeated restore should not duplicate events")

let defaults = PersonalBackup.Settings(quickServiceCount: 4, campus: nil, semester: nil,
                                       smartHolidays: true, schoolDayOverrides: [:], replacementDays: [:])
let empty = try PersonalBackup(settings: defaults, favoriteIDs: [], events: []).encoded()
let emptyRoundTrip = try PersonalBackup.decode(empty)
precondition(emptyRoundTrip.favoriteIDs.isEmpty && emptyRoundTrip.events.isEmpty)
precondition(emptyRoundTrip.settings.campus == nil && emptyRoundTrip.settings.semester == nil)
precondition(emptyRoundTrip.settings.personalSemesters.isEmpty)
let emptyJSON = try JSONSerialization.jsonObject(with: empty) as! [String: Any]
let emptySettingKeys = Set((emptyJSON["settings"] as! [String: Any]).keys)
precondition(emptySettingKeys == ["quickServiceCount", "smartHolidays", "schoolDayOverrides", "replacementDays"],
             "Backups without personal semesters must keep the v1 shape")

do {
    _ = try PersonalBackup.decode(Data(#"{"version": 3}"#.utf8))
    preconditionFailure("A future backup version was accepted")
} catch PersonalBackup.BackupError.unsupportedVersion {}
try expectInvalid { _ = try PersonalBackup.decode(Data(#"{"version": 2}"#.utf8)) }
var missingList = emptyJSON
missingList["version"] = 2
try expectInvalid { _ = try PersonalBackup.decode(JSONSerialization.data(withJSONObject: missingList)) }
try expectInvalid { _ = try PersonalBackup.decode(Data("not a backup".utf8)) }
try expectInvalid {
    _ = try PersonalBackup(settings: settings, favoriteIDs: ["service.1", "service.1"], events: []).encoded()
}
try expectInvalid {
    _ = try PersonalBackup(settings: settings, favoriteIDs: [], events: [remoteOverlap, remoteOverlap]).encoded()
}

for invalidEvent in [
    PlannerEvent(id: "badDate", name: "无效日期", dateIso: "2026-02-30", startMinutes: 510, endMinutes: 555),
    PlannerEvent(id: "badTime", name: "无效时间", dateIso: "2026-11-24", startMinutes: 610, endMinutes: 555),
    PlannerEvent(id: "overflow", name: "超界时间", dateIso: "2026-11-24", startMinutes: .max, endMinutes: .max),
    PlannerEvent(id: "emptyName", name: " \n", dateIso: "2026-11-24", startMinutes: 510, endMinutes: 555),
    PlannerEvent(id: "closed", name: "非自建日程", dateIso: "2026-11-24", startMinutes: 510, endMinutes: 555, deletable: false),
] {
    try expectInvalid { _ = try PersonalBackup(settings: settings, favoriteIDs: [], events: [invalidEvent]).encoded() }
}

var malformed = json
var changedSettings = json["settings"] as! [String: Any]
changedSettings["replacementDays"] = ["2026-10-02": "2026-09-28"]
malformed["settings"] = changedSettings
try expectInvalid { _ = try PersonalBackup.decode(JSONSerialization.data(withJSONObject: malformed)) }
var changedEvents = json["events"] as! [[String: Any]]
changedEvents[0]["kind"] = "exam"
malformed = json
malformed["events"] = changedEvents
try expectInvalid { _ = try PersonalBackup.decode(JSONSerialization.data(withJSONObject: malformed)) }

var firstSemester = SemesterConfiguration.bundled
firstSemester.name = "个人第一学期"
firstSemester.firstWeekSunday = "2026-08-30"
firstSemester.teachingWeeks = 16
firstSemester.examWeeks = 2
var secondSemester = SemesterConfiguration.bundled
secondSemester.name = "个人第二学期"
secondSemester.firstWeekSunday = "2027-02-28"
secondSemester.teachingWeeks = 18
secondSemester.examWeeks = 2
var thirdSemester = SemesterConfiguration.bundled
thirdSemester.name = "个人第三学期"
thirdSemester.firstWeekSunday = "2027-08-29"
thirdSemester.teachingWeeks = 16
thirdSemester.examWeeks = 1
var overlappingSemester = firstSemester
overlappingSemester.name = "时间冲突学期"
overlappingSemester.firstWeekSunday = "2026-09-06"
precondition(SemesterConfiguration.isValidSet([firstSemester, secondSemester]))
precondition(!SemesterConfiguration.isValidSet([secondSemester, secondSemester]))
precondition(!SemesterConfiguration.isValidSet([firstSemester, overlappingSemester]))

let multiSettings = PersonalBackup.Settings(
    quickServiceCount: 4,
    campus: "hunnan",
    semester: secondSemester,
    semesters: [firstSemester, secondSemester],
    smartHolidays: true,
    schoolDayOverrides: [:],
    replacementDays: [:]
)
let multiOriginal = PersonalBackup(settings: multiSettings, favoriteIDs: [], events: [], savedAt: savedAt)
let multiData = try multiOriginal.encoded()
let multiRestored = try PersonalBackup.decode(multiData)
precondition(multiOriginal.version == 2 && multiRestored.version == 2,
             "A legacy v1 decoder must reject a multi-semester backup before dropping the array")
precondition(multiRestored.settings.semester == secondSemester)
precondition(multiRestored.settings.semesters == [firstSemester, secondSemester])
precondition(multiRestored.settings.personalSemesters == [firstSemester, secondSemester])
let multiReencoded = try multiRestored.encoded()
precondition(multiReencoded == multiData, "Multi-semester backup should round-trip canonically")

let multiJSON = try JSONSerialization.jsonObject(with: multiData) as! [String: Any]
var transitional = multiJSON
transitional["version"] = 1
let migrated = try PersonalBackup.decode(JSONSerialization.data(withJSONObject: transitional))
let rewritten = try migrated.encoded()
precondition(migrated.settings.personalSemesters == [firstSemester, secondSemester] && rewritten == multiData)
let multiSettingJSON = multiJSON["settings"] as! [String: Any]
precondition(Set(multiSettingJSON.keys) == [
    "quickServiceCount", "campus", "semester", "semesters", "smartHolidays", "schoolDayOverrides", "replacementDays"
])
let multiSemesterRows = multiSettingJSON["semesters"] as! [[String: Any]]
precondition(multiSemesterRows.compactMap { $0["name"] as? String } == ["个人第一学期", "个人第二学期"])
precondition((multiSettingJSON["semester"] as! NSDictionary) == (multiSemesterRows.last! as NSDictionary),
             "The legacy field should keep the most recently edited personal semester")

func semesterJSON(_ value: SemesterConfiguration) throws -> Any {
    try JSONSerialization.jsonObject(with: JSONEncoder().encode(value))
}

func multiBackupData(legacy: Any?, semesters: Any) throws -> Data {
    var object = multiJSON
    var settingsObject = multiSettingJSON
    if let legacy { settingsObject["semester"] = legacy }
    else { settingsObject.removeValue(forKey: "semester") }
    settingsObject["semesters"] = semesters
    object["settings"] = settingsObject
    return try JSONSerialization.data(withJSONObject: object)
}

try expectInvalid {
    _ = try PersonalBackup.decode(multiBackupData(legacy: try semesterJSON(thirdSemester),
                                                   semesters: [try semesterJSON(firstSemester), try semesterJSON(secondSemester)]))
}
try expectInvalid {
    _ = try PersonalBackup.decode(multiBackupData(legacy: try semesterJSON(secondSemester),
                                                   semesters: [try semesterJSON(firstSemester)]))
}
try expectInvalid {
    _ = try PersonalBackup.decode(multiBackupData(legacy: try semesterJSON(firstSemester),
                                                   semesters: [try semesterJSON(firstSemester), try semesterJSON(firstSemester)]))
}
try expectInvalid {
    _ = try PersonalBackup.decode(multiBackupData(legacy: try semesterJSON(firstSemester),
                                                   semesters: [try semesterJSON(firstSemester), try semesterJSON(overlappingSemester)]))
}
try expectInvalid {
    _ = try PersonalBackup.decode(multiBackupData(legacy: nil,
                                                   semesters: [try semesterJSON(firstSemester), try semesterJSON(secondSemester)]))
}
var invalidSemester = firstSemester
invalidSemester.name = " "
try expectInvalid {
    _ = try PersonalBackup.decode(multiBackupData(legacy: try semesterJSON(firstSemester),
                                                   semesters: [try semesterJSON(firstSemester), try semesterJSON(invalidSemester)]))
}
try expectInvalid {
    _ = try PersonalBackup.decode(multiBackupData(legacy: try semesterJSON(firstSemester), semesters: "not-a-list"))
}
precondition(PersonalBackup.BackupError.semesterRestoreFailed.errorDescription?.contains("个人学期校准") == true)

print("PASS: Personal backup versioning, legacy/single/multi-semester payloads, validation, round-trip and idempotent schedule merge")
