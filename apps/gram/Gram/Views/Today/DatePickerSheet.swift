import SwiftUI

struct DatePickerSheet: View {
    @Binding var selectedDateString: String
    let availableDateStrings: [String]

    @Environment(\.dismiss) private var dismiss

    private var sortedDates: [String] {
        Array(Set(availableDateStrings)).sorted(by: >)
    }

    var body: some View {
        NavigationStack {
            List(sortedDates, id: \.self) { dateString in
                Button {
                    selectedDateString = dateString
                    dismiss()
                } label: {
                    HStack {
                        Text(formattedDate(dateString))
                            .foregroundStyle(.primary)
                        Spacer()
                        if dateString == selectedDateString {
                            Image(systemName: "checkmark")
                                .foregroundStyle(.blue)
                        }
                    }
                }
            }
            .navigationTitle("Select Day")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button("Cancel") { dismiss() }
                }
            }
        }
    }

    private func formattedDate(_ dateString: String) -> String {
        guard let date = Date.fromISODateString(dateString) else { return dateString }
        if Calendar.current.isDateInToday(date) { return "Today" }
        if Calendar.current.isDateInYesterday(date) { return "Yesterday" }
        return date.formatted(date: .complete, time: .omitted)
    }
}
