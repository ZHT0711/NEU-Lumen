import SwiftUI

struct TimetableDatePicker: View {
    @State private var date: Date
    let finish: (Date?) -> Void

    init(date: Date, finish: @escaping (Date?) -> Void) {
        _date = State(initialValue: date)
        self.finish = finish
    }

    var body: some View {
        NavigationStack {
            ScrollView {
                DatePicker("查看课表日期", selection: $date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .environment(\.calendar, Self.calendar)
                    .environment(\.locale, Locale(identifier: "zh_CN"))
                    .padding(.horizontal)
                Button("回到今天") { date = Date() }
                    .buttonStyle(.bordered)
            }
            .navigationTitle("按日期查看课表")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("取消") { finish(nil) } }
                ToolbarItem(placement: .confirmationAction) { Button("查看") { finish(date) } }
            }
        }
    }

    private static var calendar: Calendar {
        var value = Semester.calendar
        value.firstWeekday = 2
        return value
    }
}
