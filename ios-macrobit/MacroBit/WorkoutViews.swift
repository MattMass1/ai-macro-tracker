import SwiftUI

enum WorkoutFormat {
    private static let parser: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "yyyy-MM-dd"
        formatter.isLenient = false
        return formatter
    }()
    private static let display: DateFormatter = {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(identifier: "UTC")
        formatter.dateFormat = "EEE, MMM d"
        return formatter
    }()

    static func day(_ key: String) -> String {
        guard let date = parser.date(from: key) else { return key }
        return display.string(from: date)
    }
    static func weight(_ value: Double) -> String {
        value.formatted(.number.precision(.fractionLength(0...1)).grouping(.never))
    }
    static func set(_ item: WorkoutSet) -> String {
        item.weight > 0 ? "\(weight(item.weight)) × \(item.reps)" : "\(item.reps) reps"
    }
    static func sets(_ items: [WorkoutSet]) -> String {
        items.isEmpty ? "Rest" : items.map(set).joined(separator: " · ")
    }
    static func volume(_ value: Double) -> String {
        guard value.isFinite, value > 0 else { return "0" }
        if value >= 10_000 { return "\((value / 1000).formatted(.number.precision(.fractionLength(0...1))))K" }
        return Int(value.rounded()).formatted(.number.grouping(.never))
    }
}

struct WorkoutDraft: Equatable {
    struct Row: Equatable, Identifiable {
        var id = UUID()
        var weight = ""
        var reps = ""
    }

    enum Problem: Error, Equatable {
        case noExercise
        case noType
        case noSets
        case missingReps(Int)
        case badReps(Int)
        case badWeight(Int)

        var message: String {
            switch self {
            case .noExercise: return "Pick or type an exercise."
            case .noType: return "Pick a workout type."
            case .noSets: return "Enter at least one set."
            case .missingReps(let set): return "Add reps for set \(set)."
            case .badReps(let set): return "Set \(set): reps must be a whole number from 1 to \(WorkoutDraft.maxReps)."
            case .badWeight(let set): return "Set \(set): weight must be from 0 to \(Int(WorkoutDraft.maxWeight)) lb."
            }
        }
    }

    static let maxSets = 4
    static let maxWeight = 2000.0
    static let maxReps = 300
    static let standardTypes = ["Push", "Pull", "Legs", "Abs", "Cardio", "Full Body"]

    var exercise = ""
    var workoutType = ""
    var rows: [Row] = [Row()]

    var trimmedExercise: String { exercise.trimmingCharacters(in: .whitespacesAndNewlines) }
    var canAddSet: Bool { rows.count < Self.maxSets }

    static func types(planToday: String?, planNext: [String]) -> [String] {
        var seen = Set<String>()
        var result = [String]()
        for name in [planToday].compactMap({ $0 }) + planNext + standardTypes {
            let clean = name.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !clean.isEmpty, clean != "Unplanned", seen.insert(clean.lowercased()).inserted else { continue }
            result.append(clean)
        }
        return result
    }

    mutating func addSet() {
        guard canAddSet else { return }
        rows.append(Row(weight: rows.last?.weight ?? "", reps: ""))
    }

    mutating func removeSet(_ id: Row.ID) {
        guard rows.count > 1 else { return }
        rows.removeAll { $0.id == id }
    }

    mutating func choose(_ known: KnownExercise, allowed: [String]) {
        exercise = known.name
        if let match = known.workoutType.first(where: { type in allowed.contains { $0.caseInsensitiveCompare(type) == .orderedSame } }),
           let canonical = allowed.first(where: { $0.caseInsensitiveCompare(match) == .orderedSame }) {
            workoutType = canonical
        }
    }

    mutating func copy(_ last: LastWorkoutPayload) {
        let sets = Array(last.sets.prefix(Self.maxSets))
        guard !sets.isEmpty else { return }
        rows = sets.map { Row(weight: $0.weight > 0 ? WorkoutFormat.weight($0.weight) : "", reps: String($0.reps)) }
    }

    func validated() -> Result<[WorkoutSet], Problem> {
        guard !trimmedExercise.isEmpty else { return .failure(.noExercise) }
        guard !workoutType.trimmingCharacters(in: .whitespaces).isEmpty else { return .failure(.noType) }
        var sets = [WorkoutSet]()
        for (index, row) in rows.enumerated() {
            let number = index + 1
            let weightText = row.weight.trimmingCharacters(in: .whitespaces)
            let repsText = row.reps.trimmingCharacters(in: .whitespaces)
            if weightText.isEmpty && repsText.isEmpty { continue }
            guard !repsText.isEmpty else { return .failure(.missingReps(number)) }
            guard let reps = Int(repsText), (1...Self.maxReps).contains(reps) else { return .failure(.badReps(number)) }
            let weight: Double
            if weightText.isEmpty { weight = 0 } else {
                guard let value = Double(weightText.replacingOccurrences(of: ",", with: ".")), value.isFinite,
                      (0...Self.maxWeight).contains(value) else { return .failure(.badWeight(number)) }
                weight = value
            }
            sets.append(WorkoutSet(weight: weight, reps: reps))
        }
        return sets.isEmpty ? .failure(.noSets) : .success(sets)
    }

    func body(date: String?) -> LogWorkoutBody? {
        guard case .success(let sets) = validated() else { return nil }
        return LogWorkoutBody(exercise: trimmedExercise, sets: sets, workoutType: workoutType, date: date)
    }

    var problem: Problem? {
        if case .failure(let problem) = validated() { return problem }
        return nil
    }
}

enum WorkoutHistoryGroups {
    struct Day: Identifiable, Equatable {
        var id: String { date }
        let date: String
        let entries: [WorkoutHistoryEntry]
        var types: [String] {
            var seen = Set<String>()
            return entries.flatMap(\.workoutType).filter { seen.insert($0.lowercased()).inserted }
        }
    }

    static func days(_ entries: [WorkoutHistoryEntry], excluding today: String?) -> [Day] {
        var order = [String]()
        var buckets = [String: [WorkoutHistoryEntry]]()
        for entry in entries where entry.date != today {
            if buckets[entry.date] == nil { order.append(entry.date) }
            buckets[entry.date, default: []].append(entry)
        }
        return order.sorted(by: >).map { Day(date: $0, entries: buckets[$0] ?? []) }
    }
}

struct PixelChip: View {
    let title: String
    var selected = false
    let action: () -> Void
    var body: some View {
        Button(action: action) {
            Text(title).font(Theme.pixelFont(18)).lineLimit(1)
                .foregroundStyle(selected ? Color.white : Theme.accent)
                .padding(.horizontal, 12).frame(minHeight: 44)
                .background(selected ? Theme.accent : Theme.accentTint, in: PixelPanelShape())
                .overlay(PixelPanelShape().stroke(selected ? Theme.accentDark : Theme.edgeStrong, lineWidth: selected ? 2 : 1))
                .contentShape(PixelPanelShape())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct WorkoutStage: View {
    let subtitle: String
    let busy: Bool
    @AppStorage(CompanionPreferences.characterKey) private var characterRaw = CompanionCharacter.male.rawValue
    @AppStorage(CompanionPreferences.visibleKey) private var showsCompanion = true

    var body: some View {
        ZStack(alignment: .bottom) {
            GeometryReader { geometry in
                Image("studio-background").resizable().interpolation(.none).antialiased(false)
                    .aspectRatio(contentMode: .fill)
                    .frame(width: geometry.size.width, height: geometry.size.height, alignment: .center)
                    .clipped()
            }.accessibilityHidden(true)
            HStack(alignment: .bottom, spacing: 8) {
                VStack(alignment: .leading, spacing: 2) {
                    Text("Workouts").font(Theme.pixelFont(StudioLayout.titleSize, relativeTo: .largeTitle))
                        .accessibilityAddTraits(.isHeader)
                    Text(subtitle).font(Theme.pixelFont(18)).foregroundStyle(Theme.sectionInk).lineLimit(2)
                }
                .padding(.horizontal, 12).padding(.vertical, 8)
                .background(PixelPanelShape().fill(Theme.surface.opacity(0.94)))
                .overlay(PixelPanelShape().stroke(Theme.edgeStrong, lineWidth: 1))
                Spacer(minLength: 0)
                if let character = PixelFigureSelection.resolve(raw: characterRaw, visible: showsCompanion) {
                    CompanionView(character: character, state: busy ? .writing : .rest)
                        .frame(width: 104, height: 104)
                        .accessibilityIdentifier("workouts.companion")
                }
            }.padding(.horizontal, 12).padding(.bottom, 6)
        }
        .frame(height: 164)
        .clipShape(PixelPanelShape())
        .overlay(PixelPanelShape().stroke(Theme.edgeStrong, lineWidth: 1))
        .foregroundStyle(Theme.ink)
    }
}

struct WorkoutsView: View {
    @EnvironmentObject private var store: AppStore
    @State private var logging = false
    @State private var deleting: WorkoutEntry?
    @State private var historyDays = 7

    private var today: String? { store.workoutDate }
    private var loggedToday: [WorkoutEntry] { store.workoutDay?.workouts ?? [] }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                WorkoutStage(subtitle: subtitle, busy: store.isMutating || store.isLoadingWorkouts)
                if let error = store.workoutError {
                    VStack(alignment: .leading, spacing: 8) {
                        Text(error).foregroundStyle(Theme.danger).accessibilityIdentifier("workouts.error")
                        Button("Try again") { Task { await store.loadWorkouts() } }.buttonStyle(PixelSecondaryButtonStyle())
                    }.frame(maxWidth: .infinity, alignment: .leading).appCard()
                }
                if let stats = store.workoutStats {
                    planCard(stats)
                    Button { logging = true } label: { Label("Log sets", systemImage: "plus") }
                        .buttonStyle(PixelPrimaryButtonStyle())
                        .disabled(store.isMutating)
                        .accessibilityIdentifier("workouts.log")
                    todayCard
                    weekCard(stats.week)
                    if !stats.prs.isEmpty { recordsCard(stats.prs) }
                    historySection
                } else if store.workoutError == nil {
                    ProgressView("Loading workouts. The server can take about a minute.")
                        .frame(maxWidth: .infinity, alignment: .leading).appCard()
                }
            }.padding(16)
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.ink)
        .task { await store.loadWorkouts() }
        .refreshable { await store.loadWorkouts() }
        .sheet(isPresented: $logging) { NavigationStack { WorkoutLogSheet { logging = false } } }
        .confirmationDialog("Delete this exercise from today?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible) {
            if let entry = deleting {
                Button("Delete \(entry.exercise)", role: .destructive) { Task { _ = await store.deleteWorkout(entry.id); deleting = nil } }
                    .accessibilityIdentifier("workout-delete-confirm")
            }
            Button("Cancel", role: .cancel) { deleting = nil }
        } message: { Text("Its sets leave today's log and your stats.") }
    }

    private var subtitle: String {
        guard let stats = store.workoutStats else { return "Your training log" }
        let type = stats.plan.today.type
        return type == "Unplanned" ? "No plan for today" : "Today: \(type)"
    }

    private func planCard(_ stats: WorkoutStatsPayload) -> some View {
        let plan = stats.plan.today
        let done = Set(loggedToday.map { $0.exercise.lowercased() })
        return VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .firstTextBaseline) {
                SectionLabel(text: "Today's plan")
                Spacer()
                if plan.done == true {
                    Text("DONE").font(Theme.pixelFont(16)).foregroundStyle(.white)
                        .padding(.horizontal, 8).padding(.vertical, 2).background(Theme.accent, in: PixelPanelShape())
                        .accessibilityIdentifier("workouts.plan.done")
                }
            }
            if plan.type == "Unplanned" && plan.exercises.isEmpty {
                Text("No plan set").font(Theme.pixelFont(26))
                Text("Log any exercise with Log sets.").font(.subheadline).foregroundStyle(Theme.muted)
            } else {
                Text(plan.type.uppercased()).font(Theme.pixelFont(30, relativeTo: .title))
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(plan.exercises, id: \.self) { name in
                        let finished = done.contains(name.lowercased())
                        HStack(spacing: 10) {
                            Group {
                                if finished { PixelGlyphView(glyph: .check).foregroundStyle(Theme.accent) }
                                else { Rectangle().stroke(Theme.edgeStrong, lineWidth: 2).frame(width: 14, height: 14).frame(width: 20, height: 20) }
                            }
                            Text(name).font(.subheadline.weight(finished ? .regular : .semibold))
                                .foregroundStyle(finished ? Theme.muted : Theme.ink)
                                .strikethrough(finished, color: Theme.muted)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(finished ? "\(name), logged" : name)
                    }
                }
            }
            if !stats.plan.next.isEmpty {
                Text("NEXT: " + stats.plan.next.prefix(3).map(\.type).joined(separator: " · ").uppercased())
                    .font(Theme.pixelFont(16)).foregroundStyle(Theme.muted)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workouts.plan")
    }

    private var todayCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                SectionLabel(text: "Logged today")
                Spacer()
                if !loggedToday.isEmpty { Text(loggedToday.count == 1 ? "1 EXERCISE" : "\(loggedToday.count) EXERCISES").font(Theme.pixelFont(15)).foregroundStyle(Theme.muted) }
            }
            if loggedToday.isEmpty {
                Text("Nothing logged yet today.").font(.subheadline).foregroundStyle(Theme.muted)
                    .accessibilityIdentifier("workouts.today.empty")
            }
            ForEach(loggedToday) { entry in
                HStack(alignment: .top, spacing: 8) {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(entry.exercise).font(.headline)
                        Text(WorkoutFormat.sets(entry.sets)).font(Theme.pixelFont(18)).foregroundStyle(Theme.sectionInk)
                        if !entry.workoutType.isEmpty {
                            Text(entry.workoutType.joined(separator: " · ").uppercased()).font(Theme.pixelFont(14)).foregroundStyle(Theme.muted)
                        }
                    }
                    Spacer()
                    Button { deleting = entry } label: { Image(systemName: "trash").frame(width: 44, height: 44) }
                        .foregroundStyle(Theme.muted)
                        .accessibilityLabel("Delete \(entry.exercise)")
                        .accessibilityIdentifier("workout-delete-\(entry.exercise)")
                        .disabled(store.isMutating)
                }
                .padding(10)
                .background(Theme.paper, in: PixelPanelShape())
                .overlay(PixelPanelShape().stroke(Theme.divider, lineWidth: 1))
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("workout-entry-\(entry.exercise)")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workouts.today")
    }

    private func weekCard(_ week: WorkoutStatsPayload.Week) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                SectionLabel(text: "This week")
                Spacer()
                Text(week.weekLabel.uppercased()).font(Theme.pixelFont(15)).foregroundStyle(Theme.muted)
            }
            HStack(spacing: 4) {
                ForEach(0..<7, id: \.self) { index in
                    Rectangle().fill(index < week.daysLogged ? Theme.accent : Theme.divider).frame(height: 14)
                }
            }
            .padding(2)
            .overlay(Rectangle().stroke(Theme.edgeStrong, lineWidth: 1))
            .accessibilityHidden(true)
            HStack(spacing: 8) {
                statTile("DAYS", "\(week.daysLogged)")
                statTile("SETS", "\(week.totalSets)")
                statTile("VOLUME", WorkoutFormat.volume(week.totalVolume))
                statTile("STREAK", "\(week.streakWeeks)W")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workouts.week")
    }

    private func statTile(_ label: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            Text(value).font(Theme.pixelFont(26)).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(Theme.pixelFont(13)).foregroundStyle(Theme.muted)
        }
        .frame(maxWidth: .infinity, minHeight: 56)
        .background(Theme.accentTint, in: PixelPanelShape())
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label.capitalized) \(value)")
    }

    private func recordsCard(_ records: [WorkoutStatsPayload.PR]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionLabel(text: "Personal records")
            ForEach(records) { record in
                HStack(alignment: .firstTextBaseline) {
                    Text("★").font(Theme.pixelFont(18)).foregroundStyle(Theme.carbs)
                    Text(record.exercise).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Text("\(WorkoutFormat.weight(record.maxWeight)) LB").font(Theme.pixelFont(20))
                    Text(WorkoutFormat.day(record.date).uppercased()).font(Theme.pixelFont(14)).foregroundStyle(Theme.muted)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .appCard()
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workouts.prs")
    }

    private var historySection: some View {
        let days = WorkoutHistoryGroups.days(store.workoutHistory, excluding: today)
        return VStack(alignment: .leading, spacing: 10) {
            SectionLabel(text: "Recent workouts")
            if days.isEmpty {
                EmptyState(icon: "dumbbell.fill", title: "No history yet", message: "Logged workouts show up here.")
            }
            ForEach(days.prefix(historyDays)) { day in
                VStack(alignment: .leading, spacing: 6) {
                    HStack(alignment: .firstTextBaseline) {
                        Text(WorkoutFormat.day(day.date).uppercased()).font(Theme.pixelFont(20))
                        Spacer()
                        Text(day.types.joined(separator: " · ").uppercased()).font(Theme.pixelFont(15)).foregroundStyle(Theme.accent).lineLimit(1)
                    }
                    ForEach(day.entries) { entry in
                        HStack(alignment: .firstTextBaseline, spacing: 8) {
                            Text(entry.exercise).font(.subheadline).lineLimit(1)
                            Spacer(minLength: 8)
                            Text(WorkoutFormat.sets(entry.sets)).font(.caption.monospacedDigit()).foregroundStyle(Theme.muted)
                                .lineLimit(1).minimumScaleFactor(0.8)
                        }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .appCard(padding: 12)
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("workouts.history.\(day.date)")
            }
            if days.count > historyDays {
                Button("Show more") { historyDays += 7 }.buttonStyle(PixelSecondaryButtonStyle(fullWidth: true))
                    .accessibilityIdentifier("workouts.history.more")
            }
        }
    }
}

struct WorkoutLogSheet: View {
    @EnvironmentObject private var store: AppStore
    let done: () -> Void
    @State private var draft = WorkoutDraft()
    @State private var last: LastWorkoutPayload?
    @State private var showProblem = false
    @FocusState private var focus: String?

    private var planExercises: [String] { store.workoutStats?.plan.today.exercises ?? [] }
    private var types: [String] {
        WorkoutDraft.types(planToday: store.workoutStats?.plan.today.type, planNext: store.workoutStats?.plan.next.map(\.type) ?? [])
    }
    private var matches: [KnownExercise] {
        let query = draft.trimmedExercise.lowercased()
        guard query.count >= 2 else { return [] }
        return Array(store.exercises.filter { $0.name.lowercased().contains(query) && $0.name.lowercased() != query }.prefix(6))
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Exercise")
                    TextField("e.g. Bench Press", text: $draft.exercise)
                        .textInputAutocapitalization(.words).autocorrectionDisabled()
                        .focused($focus, equals: "exercise")
                        .padding(.horizontal, 12).frame(minHeight: 48)
                        .background(Theme.paper, in: PixelPanelShape())
                        .overlay(PixelPanelShape().stroke(focus == "exercise" ? Theme.accent : Theme.edgeStrong, lineWidth: focus == "exercise" ? 2 : 1))
                        .accessibilityIdentifier("log.exercise")
                    if !matches.isEmpty {
                        VStack(alignment: .leading, spacing: 0) {
                            ForEach(matches) { item in
                                Button { draft.choose(item, allowed: types); focus = nil } label: {
                                    HStack {
                                        Text(item.name).font(.subheadline)
                                        Spacer()
                                        Text(item.workoutType.joined(separator: " · ").uppercased()).font(Theme.pixelFont(14)).foregroundStyle(Theme.muted)
                                    }.padding(.horizontal, 12).frame(minHeight: 44).contentShape(Rectangle())
                                }.buttonStyle(.plain).accessibilityIdentifier("log.match.\(item.name)")
                                Divider().overlay(Theme.divider)
                            }
                        }.background(Theme.surface, in: PixelPanelShape()).overlay(PixelPanelShape().stroke(Theme.divider))
                    }
                    if !planExercises.isEmpty {
                        Text("FROM TODAY'S PLAN").font(Theme.pixelFont(14)).foregroundStyle(Theme.muted).padding(.top, 4)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 8) {
                                ForEach(planExercises, id: \.self) { name in
                                    PixelChip(title: name, selected: draft.trimmedExercise.caseInsensitiveCompare(name) == .orderedSame) {
                                        pickPlanned(name)
                                    }.accessibilityIdentifier("log.plan.\(name)")
                                }
                            }.padding(.vertical, 2)
                        }
                    }
                }
                VStack(alignment: .leading, spacing: 8) {
                    SectionLabel(text: "Workout type")
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 8) {
                            ForEach(types, id: \.self) { type in
                                PixelChip(title: type.uppercased(), selected: draft.workoutType == type) { draft.workoutType = type }
                                    .accessibilityIdentifier("log.type.\(type)")
                            }
                        }.padding(.vertical, 2)
                    }
                }
                if let last, !last.sets.isEmpty {
                    HStack(alignment: .center, spacing: 10) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("LAST TIME\(last.date.map { " · " + WorkoutFormat.day($0).uppercased() } ?? "")").font(Theme.pixelFont(14)).foregroundStyle(Theme.muted)
                            Text(WorkoutFormat.sets(last.sets)).font(Theme.pixelFont(19)).foregroundStyle(Theme.sectionInk)
                        }
                        Spacer()
                        Button("Copy") { draft.copy(last) }.buttonStyle(PixelSecondaryButtonStyle())
                            .accessibilityIdentifier("log.copy-last")
                    }
                    .padding(12)
                    .background(Theme.accentTint, in: PixelPanelShape())
                    .overlay(PixelPanelShape().stroke(Theme.edgeStrong, lineWidth: 1))
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("log.last")
                }
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        SectionLabel(text: "Sets")
                        Spacer()
                        Text("WEIGHT LB · REPS").font(Theme.pixelFont(14)).foregroundStyle(Theme.muted)
                    }
                    ForEach(Array(draft.rows.enumerated()), id: \.element.id) { index, row in
                        setRow(index: index, id: row.id)
                    }
                    if draft.canAddSet {
                        Button { draft.addSet() } label: { Label("Add set", systemImage: "plus") }
                            .buttonStyle(PixelSecondaryButtonStyle(fullWidth: true))
                            .accessibilityIdentifier("log.add-set")
                    }
                    Text("Leave weight empty for bodyweight. Up to 4 sets per exercise.").font(.caption2).foregroundStyle(Theme.muted)
                }
                if showProblem, let problem = draft.problem {
                    Text(problem.message).font(.footnote.weight(.semibold)).foregroundStyle(Theme.danger)
                        .accessibilityIdentifier("log.problem")
                }
                if let error = store.workoutError {
                    Text(error).font(.footnote).foregroundStyle(Theme.danger)
                }
                Button(store.isMutating ? "Saving…" : "Save workout") { save() }
                    .buttonStyle(PixelPrimaryButtonStyle())
                    .disabled(store.isMutating)
                    .accessibilityIdentifier("log.save")
            }.padding(16)
        }
        .background(Theme.canvas)
        .foregroundStyle(Theme.ink)
        .navigationTitle("Log sets").navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { done() }.accessibilityIdentifier("log.cancel") }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focus = nil }
            }
        }
        .onAppear {
            store.workoutError = nil
            if draft.workoutType.isEmpty, let first = types.first { draft.workoutType = first }
        }
        .task { if store.exercises.isEmpty { await store.loadExercises() } }
        .task(id: draft.trimmedExercise.lowercased()) {
            let name = draft.trimmedExercise
            last = nil
            guard name.count >= 2 else { return }
            try? await Task.sleep(for: .milliseconds(450))
            guard !Task.isCancelled else { return }
            let result = await store.lastSets(for: name)
            guard !Task.isCancelled, name == draft.trimmedExercise else { return }
            last = result
        }
    }

    private func pickPlanned(_ name: String) {
        if let known = store.exercises.first(where: { $0.name.caseInsensitiveCompare(name) == .orderedSame }) {
            draft.choose(known, allowed: types)
        } else {
            draft.exercise = name
        }
        focus = nil
    }

    private func setRow(index: Int, id: WorkoutDraft.Row.ID) -> some View {
        let weight = Binding(get: { draft.rows.first { $0.id == id }?.weight ?? "" },
                             set: { value in if let at = draft.rows.firstIndex(where: { $0.id == id }) { draft.rows[at].weight = value } })
        let reps = Binding(get: { draft.rows.first { $0.id == id }?.reps ?? "" },
                           set: { value in if let at = draft.rows.firstIndex(where: { $0.id == id }) { draft.rows[at].reps = value } })
        return HStack(spacing: 10) {
            Text("\(index + 1)").font(Theme.pixelFont(22)).foregroundStyle(.white)
                .frame(width: 32, height: 32).background(Theme.accent, in: PixelPanelShape())
                .accessibilityHidden(true)
            numberField("lb", weight, key: "w\(index)", decimal: true)
                .accessibilityLabel("Set \(index + 1) weight in pounds")
                .accessibilityIdentifier("log.set.\(index).weight")
            Text("×").font(Theme.pixelFont(22)).foregroundStyle(Theme.muted).accessibilityHidden(true)
            numberField("reps", reps, key: "r\(index)", decimal: false)
                .accessibilityLabel("Set \(index + 1) reps")
                .accessibilityIdentifier("log.set.\(index).reps")
            if draft.rows.count > 1 {
                Button { draft.removeSet(id) } label: { Image(systemName: "minus.circle").frame(width: 44, height: 44) }
                    .foregroundStyle(Theme.muted)
                    .accessibilityLabel("Remove set \(index + 1)")
            }
        }
    }

    private func numberField(_ prompt: String, _ text: Binding<String>, key: String, decimal: Bool) -> some View {
        TextField(prompt, text: text)
            .keyboardType(decimal ? .decimalPad : .numberPad)
            .font(.body.monospacedDigit())
            .multilineTextAlignment(.center)
            .focused($focus, equals: key)
            .frame(minHeight: 44)
            .background(Theme.paper, in: PixelPanelShape())
            .overlay(PixelPanelShape().stroke(focus == key ? Theme.accent : Theme.edgeStrong, lineWidth: focus == key ? 2 : 1))
    }

    private func save() {
        focus = nil
        guard let body = draft.body(date: store.workoutDate) else { showProblem = true; return }
        showProblem = false
        Task { if await store.logWorkout(body) { done() } }
    }
}
