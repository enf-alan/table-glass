import SwiftUI

/// "Set Value > Date Picker...": a calendar and the time of day.
struct DatePickerForm: View {
    @Observable
    final class Picked {
        var value: DateText
        init(_ value: DateText) { self.value = value }
    }

    let name: String
    let zoned: Bool
    @Bindable var picked: Picked
    let done: (String?) -> Void

    init(name: String, zoned: Bool, start: DateText, done: @escaping (String?) -> Void) {
        self.name = name
        self.zoned = zoned
        picked = Picked(start)
        self.done = done
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(name).font(.headline).lineLimit(1)
            if picked.value.parts != .time {
                DatePicker("Date", selection: $picked.value.date, displayedComponents: .date)
                    .datePickerStyle(.graphical)
                    .labelsHidden()
                    .uiID("datePicker.calendar")
            }
            if picked.value.parts != .date {
                HStack {
                    Text("Time")
                    DatePicker("Time", selection: $picked.value.date, displayedComponents: .hourAndMinute)
                        .datePickerStyle(.stepperField)
                        .labelsHidden()
                        .uiID("datePicker.time")
                    if !picked.value.zone.isEmpty {
                        Text(picked.value.zone).foregroundStyle(.secondary).help("The time zone of the value; it stays as it is")
                    }
                }
            }
            Text(picked.value.text)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .uiID("datePicker.text", text: picked.value.text)
            HStack {
                Button("Now") { picked.value = DateText("", parts: picked.value.parts, zoned: zoned) }
                    .help("The date and time of this Mac")
                    .uiID("datePicker.now")
                Spacer()
                Button("Cancel") { done(nil) }
                    .keyboardShortcut(.cancelAction)
                    .uiID("datePicker.cancel")
                Button("Apply") { done(picked.value.text) }
                    .keyboardShortcut(.defaultAction)
                    .uiID("datePicker.apply")
            }
        }
        // The value's own clock: nothing is moved into the zone of this Mac.
        .environment(\.timeZone, TimeZone(identifier: "UTC")!)
        .environment(\.calendar, DateText.calendar)
        .padding(14)
        .frame(width: 270)
    }
}

@MainActor
@Observable
final class HexEditModel {
    let name: String
    var text: String
    init(name: String, data: Data) {
        self.name = name
        text = HexText.text(data)
    }

    var result: Result<Data, Error> { Result { try HexText.data(text) } }
    var problem: String? {
        if case .failure(let error) = result { return error.localizedDescription }
        return nil
    }
}

/// "Set Value > Edit hex...": the bytes as pairs of hex digits.
struct HexEditForm: View {
    nonisolated static let limit = 64 * 1024
    @Bindable var model: HexEditModel
    let done: (Data?) -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(model.name).font(.headline).lineLimit(1)
            TextEditor(text: $model.text)
                .font(.system(.body, design: .monospaced))
                .scrollContentBackground(.hidden)
                .padding(4)
                .background(.quaternary.opacity(0.5), in: RoundedRectangle(cornerRadius: 6))
                .uiID("hex.text", text: model.text)
            let count = (try? model.result.get())?.count
            Text(model.problem ?? "\(count ?? 0) byte\(count == 1 ? "" : "s")")
                .font(.callout)
                .foregroundStyle(model.problem == nil ? AnyShapeStyle(.secondary) : AnyShapeStyle(.red))
                .uiID("hex.status", text: model.problem ?? "\(count ?? 0)")
            HStack {
                Spacer()
                Button("Cancel") { done(nil) }
                    .keyboardShortcut(.cancelAction)
                    .uiID("hex.cancel")
                Button("Apply") { if let data = try? model.result.get() { done(data) } }
                    .disabled(model.problem != nil)
                    .uiID("hex.apply")
            }
        }
        .padding(14)
        .frame(width: 440, height: 300)
    }
}
