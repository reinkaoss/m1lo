import SwiftUI

struct RemindersView: View {
    let store: ReminderStore
    @State private var editing: Reminder?
    @State private var adding = false

    var body: some View {
        List {
            if !store.overdue.isEmpty {
                Section("Missed") { ForEach(store.overdue) { row($0) } }
            }
            Section("Upcoming") {
                ForEach(store.upcoming) { row($0) }
            }
            if !store.completed.isEmpty {
                Section("Done") { ForEach(store.completed.prefix(30)) { row($0) } }
            }
            if let days = store.daysUntilExpiry {
                Section {
                    Label(days <= 0 ? "Milo's install has expired or expires today." : "Milo's install expires in \(days) day\(days == 1 ? "" : "s").",
                          systemImage: "clock.badge.exclamationmark")
                } footer: {
                    Text("Free-signed apps stop opening after 7 days. Reminders scheduled before then should still arrive, but this can't be guaranteed, so refresh Milo in SideStore every week.")
                }
            }
        }
        .overlay {
            if store.reminders.isEmpty {
                ContentUnavailableView("No reminders", systemImage: "bell",
                                       description: Text("Ask Milo: \u{201C}remind me to call Mum tomorrow at 6pm\u{201D}."))
            }
        }
        .navigationTitle("Reminders")
        .toolbar { Button("Add reminder", systemImage: "plus") { adding = true } }
        .sheet(item: $editing) { r in
            ReminderEditor(draft: ReminderDraft(title: r.title, date: r.anchor, recurrence: r.recurrence, notes: r.notes)) { d in
                var r = r; r.title = d.title; r.anchor = d.date; r.recurrence = d.recurrence; r.notes = d.notes; r.completed = false
                store.update(r)
            }
        }
        .sheet(isPresented: $adding) {
            ReminderEditor(draft: ReminderDraft(title: "", date: Calendar.current.date(byAdding: .hour, value: 1, to: .now)!)) { store.add($0) }
        }
        .alert("Reminders", isPresented: Binding(get: { store.problem != nil }, set: { if !$0 { store.problem = nil } })) {
            Button("OK") {}
        } message: { Text(store.problem ?? "") }
    }

    private func row(_ r: Reminder) -> some View {
        Button { editing = r } label: {
            VStack(alignment: .leading, spacing: 2) {
                Text(r.title).foregroundStyle(r.completed ? .secondary : .primary).strikethrough(r.completed)
                Text(ReminderFormat.describe(r.nextFire(after: .now) ?? r.anchor, recurrence: r.recurrence).capitalisedFirst)
                    .font(.caption).foregroundStyle(r.isOverdue(now: .now) ? .orange : .secondary)
            }
        }
        .swipeActions {
            Button("Delete", role: .destructive) { store.delete(r) }
            if r.completed {
                Button("Restore") { store.setCompleted(r, false) }.tint(.blue)
            } else {
                Button(r.recurrence == .none ? "Done" : "Stop") { store.setCompleted(r, true) }.tint(.green)
            }
        }
    }
}

private struct ReminderEditor: View {
    @State var draft: ReminderDraft
    let save: (ReminderDraft) -> Void
    @Environment(\.dismiss) private var dismiss

    private var problems: [ToolRequestValidator.Problem] { ToolRequestValidator.validate(draft) }

    var body: some View {
        NavigationStack {
            Form {
                TextField("Remind me to…", text: $draft.title)
                DatePicker("When", selection: $draft.date, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                Picker("Repeat", selection: $draft.recurrence) {
                    ForEach(Recurrence.allCases, id: \.self) { Text($0.label).tag($0) }
                }
                TextField("Notes", text: $draft.notes, axis: .vertical).lineLimit(1...4)
                if let p = problems.first { Text(p.errorDescription ?? "").foregroundStyle(.orange).font(.footnote) }
            }
            .navigationTitle("Reminder")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save(draft); dismiss() }.disabled(!problems.isEmpty)
                }
            }
        }
    }
}
