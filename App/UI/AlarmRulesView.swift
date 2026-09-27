import SwiftUI

/// The alarm list, ported from Trio's `GlucoseAlertsRootView` + `AddGlucoseAlertSheet`.
///
/// A list, not five number fields, because that is the configuration a real user wants: two Low alarms
/// with different limits, a tighter one overnight, one for "will be low soon" and one for "is low".
struct AlarmRulesView: View {
    @ObservedObject var store: AppStore
    @State private var editing: AlarmRule?
    @State private var adding: AlarmType?

    private var unitLabel: String { store.displayUnits == .mmol ? "mmol/l" : "mg/dl" }

    var body: some View {
        List {
            Section {
                ForEach(store.alarmRules) { rule in
                    Button { editing = rule } label: { row(rule) }
                        .buttonStyle(.plain)
                }
                .onDelete { offsets in
                    store.removeAlarmRules(ids: Set(offsets.map { store.alarmRules[$0].id }))
                }
            } header: {
                Text("alarm.rules_title")
            } footer: {
                VStack(alignment: .leading, spacing: 6) {
                    Text(String(localized: "alarm.rules_caption"))
                    Text(String(localized: "alarm.rules_no_data_note"))
                }
            }

            Section("alarm.rules_schedule") {
                minuteStepper(
                    "alarm.rules_day_start",
                    value: $store.alarmSchedule.dayStartMinutes
                )
                minuteStepper(
                    "alarm.rules_night_start",
                    value: $store.alarmSchedule.nightStartMinutes
                )
            }

            Section {
                Menu {
                    ForEach(AlarmType.allCases.filter(\.isConfigurable), id: \.self) { type in
                        Button(type.defaultRuleName) { adding = type }
                    }
                } label: {
                    Label("alarm.rules_add", systemImage: "plus")
                }
            }
        }
        .navigationTitle("alarm.rules_title")
        .sheet(item: $editing) { rule in
            AlarmRuleEditor(store: store, rule: rule, unitLabel: unitLabel)
        }
        .sheet(item: $adding) { type in
            AlarmRuleEditor(store: store, rule: AlarmRule(type: type), unitLabel: unitLabel)
        }
    }

    private func row(_ rule: AlarmRule) -> some View {
        HStack {
            VStack(alignment: .leading, spacing: 2) {
                Text(rule.name)
                    .font(.body)
                    .foregroundColor(rule.isEnabled ? .primary : .secondary)
                HStack(spacing: 6) {
                    Text(thresholdText(rule))
                        .font(.caption)
                        .foregroundColor(.secondary)
                    if rule.schedule != .always {
                        Text(rule.schedule.title)
                            .font(.caption2)
                            .padding(.horizontal, 6).padding(.vertical, 2)
                            .background(Color.secondary.opacity(0.15))
                            .clipShape(Capsule())
                    }
                    if let until = rule.snoozedUntil, until > Date() {
                        Text(String(localized: "alarm.rules_snoozed"))
                            .font(.caption2)
                            .foregroundColor(.orange)
                    }
                }
            }
            Spacer()
            Image(systemName: "chevron.right")
                .font(.caption)
                .foregroundStyle(.tertiary)
        }
    }

    private func thresholdText(_ rule: AlarmRule) -> String {
        if store.displayUnits == .mmol {
            return String(format: "%.1f %@", Double(rule.thresholdMgdl) / glucoseMmolFactor, unitLabel)
        }
        return "\(rule.thresholdMgdl) \(unitLabel)"
    }

    /// Minutes since midnight, edited as a clock the picker can show. `Binding<Int>` on purpose: the
    /// stored value is minutes, but a "minutes since midnight" stepper is unusable.
    private func minuteStepper(_ titleKey: String, value: Binding<Int>) -> some View {
        DatePicker(
            String(localized: String.LocalizationValue(titleKey)),
            selection: Binding(
                get: {
                    let minutes = value.wrappedValue % 1440
                    return Calendar.current.date(
                        bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: Date()
                    ) ?? Date()
                },
                set: { date in
                    let parts = Calendar.current.dateComponents([.hour, .minute], from: date)
                    value.wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
                }
            ),
            displayedComponents: .hourAndMinute
        )
    }
}

extension AlarmType: @retroactive Identifiable {
    var id: String { rawValue }
}

/// Add / edit one rule. Deliberately four fields — everything else about an alarm in Trio (custom
/// sounds, critical-alert overrides) needs bundled audio or an Apple-granted entitlement, and this
/// app has neither.
struct AlarmRuleEditor: View {
    @ObservedObject var store: AppStore
    @State var rule: AlarmRule
    let unitLabel: String
    @Environment(\.dismiss) private var dismiss

    private var isNew: Bool { !store.alarmRules.contains { $0.id == rule.id } }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    Picker("alarm.rules_name", selection: $rule.name) {
                        ForEach(AlarmType.allCases.filter(\.isConfigurable), id: \.self) { type in
                            Text(type.defaultRuleName).tag(type.defaultRuleName)
                        }
                    }
                    Toggle("alarm.rules_enabled", isOn: $rule.isEnabled)
                    thresholdField
                    Picker("alarm.rules_schedule", selection: $rule.schedule) {
                        ForEach(AlarmScheduleOption.allCases) { option in
                            Text(option.title).tag(option)
                        }
                    }
                }
                if !isNew {
                    Section {
                        Button(role: .destructive) {
                            store.removeAlarmRules(ids: [rule.id])
                            dismiss()
                        } label: {
                            Label("alarm.rules_delete", systemImage: "trash")
                        }
                    }
                }
            }
            .navigationTitle(isNew ? "alarm.new_rule" : "alarm.rules_title")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) {
                    Button(String(localized: "action.cancel")) { dismiss() }
                }
                ToolbarItem(placement: .confirmationAction) {
                    Button(String(localized: "action.save")) {
                        if isNew { store.addAlarmRule(of: rule.type) }
                        // `addAlarmRule` made its own UUID, so write the edited rule over the list.
                        var edited = store.alarmRules
                        if let index = edited.firstIndex(where: { $0.id == rule.id }) {
                            edited[index] = rule
                            store.updateAlarmRules(edited)
                        } else if let last = edited.indices.last {
                            edited[last] = rule
                            store.updateAlarmRules(edited)
                        }
                        dismiss()
                    }
                }
            }
        }
    }

    /// Typed in the user's units, stored in mg/dl like every other glucose number in this app.
    @ViewBuilder
    private var thresholdField: some View {
        if store.displayUnits == .mmol {
            TextField(String(localized: "alarm.rules_threshold"), value: mmolBinding, format: .number)
                .keyboardType(.decimalPad)
            Text(String(format: "= %.0f mg/dl", rule.thresholdMgdl))
                .font(.caption2)
                .foregroundColor(.secondary)
        } else {
            TextField(String(localized: "alarm.rules_threshold"), value: $rule.thresholdMgdl, format: .number)
                .keyboardType(.numberPad)
        }
    }

    private var mmolBinding: Binding<Double> {
        Binding(
            get: { Double(rule.thresholdMgdl) / glucoseMmolFactor },
            set: { rule.thresholdMgdl = Int(($0 * glucoseMmolFactor).rounded()) }
        )
    }
}
