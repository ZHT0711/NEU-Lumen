import Foundation

/// Offline regular student shuttle timetable published by the university.
/// It does not represent live capacity, booking availability, or actual operation.
enum CampusShuttle {
    static let source = URL(string: "https://hnxqgwh.neu.edu.cn/xsbc/list.htm")!

    static let reminderLeads = [5, 10, 15, 20, 30, 45, 60]

    struct Reminder: Equatable {
        let id: String
        let title: String
        let body: String
        let fireAt: Date
    }

    static var calendar: Calendar {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "Asia/Shanghai")!
        return calendar
    }

    static func origin(in search: String) -> Campus? {
        let names: [(String, Campus)] = [("浑南", .hunnan), ("南湖", .nanhu)]
        return names.compactMap { name, campus in
            search.range(of: name).map { ($0.lowerBound, campus) }
        }.min { $0.0 < $1.0 }?.1
    }

    static func stop(from campus: Campus) -> String {
        switch campus {
        case .hunnan:
            return "学生第一宿舍东侧学生班车站点"
        case .nanhu:
            return "图书馆北广场"
        }
    }

    static func departures(from campus: Campus, on date: Date) -> [Date] {
        let calendar = calendar
        return departureTimes(from: campus).map { hour, minute in
            guard let departure = calendar.date(bySettingHour: hour, minute: minute, second: 0, of: date) else {
                preconditionFailure("Unable to construct campus shuttle departure")
            }
            return departure
        }
    }

    static func next(from campus: Campus, after date: Date) -> Date {
        let todaysDepartures = departures(from: campus, on: date)
        if let next = todaysDepartures.first(where: { $0 > date }) {
            return next
        }
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: date),
              let first = departures(from: campus, on: tomorrow).first else {
            preconditionFailure("Unable to find the next campus shuttle departure")
        }
        return first
    }

    static func time(_ date: Date) -> String {
        let components = calendar.dateComponents([.hour, .minute], from: date)
        return String(format: "%02d:%02d", components.hour ?? 0, components.minute ?? 0)
    }

    /// Stable identifier for a departure, expressed on the fixed Beijing calendar.
    static func reminderID(from campus: Campus, departure: Date) -> String {
        let components = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: departure)
        let day = String(format: "%04d%02d%02d", components.year ?? 0, components.month ?? 0, components.day ?? 0)
        let clock = String(format: "%02d%02d", components.hour ?? 0, components.minute ?? 0)
        return "shuttle.\(campus.rawValue).\(day).\(clock)"
    }

    static func reminder(from campus: Campus, departure: Date, leadMinutes: Int, now: Date) -> Reminder? {
        guard reminderLeads.contains(leadMinutes),
              departure.timeIntervalSinceReferenceDate.isFinite,
              departures(from: campus, on: departure).contains(departure) else { return nil }
        let fireAt = departure.addingTimeInterval(-Double(leadMinutes) * 60)
        guard fireAt > now else { return nil }
        let destination: Campus = campus == .hunnan ? .nanhu : .hunnan
        return Reminder(
            id: reminderID(from: campus, departure: departure),
            title: "班车出发提醒",
            body: "\(campus.title) → \(destination.title)班车将于北京时间 \(time(departure)) 发车，请前往\(stop(from: campus))候车。请以校方公告为准。",
            fireAt: fireAt
        )
    }

    private static func departureTimes(from campus: Campus) -> [(hour: Int, minute: Int)] {
        switch campus {
        case .hunnan:
            return [(8, 0), (13, 30), (17, 30)]
        case .nanhu:
            return [(11, 30), (16, 30), (21, 10)]
        }
    }
}
