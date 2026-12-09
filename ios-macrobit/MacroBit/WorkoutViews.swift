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
            HStack(spacing: 6) {
                if selected { PixelGlyphView(glyph: .check) }
                Text(title).font(Theme.pixelFont(21)).lineLimit(1).fixedSize()
            }
            .padding(.horizontal, 14).frame(minHeight: 44).contentShape(PixelPanelShape())
        }
        .buttonStyle(PixelActionStyle(secondary: !selected))
        .accessibilityLabel(title)
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

struct PixelWell<Content: View>: View {
    @ViewBuilder let content: () -> Content
    var body: some View {
        content()
            .padding(12)
            .frame(maxWidth: .infinity, alignment: .leading)
            .background(PixelPanelShape().fill(Theme.profileCanvas.opacity(0.75)))
            .overlay(PixelPanelShape().stroke(Theme.profileOutline, lineWidth: 2))
    }
}

struct WorkoutsView: View {
    @EnvironmentObject private var store: AppStore
    @State private var logging = false
    @State private var deleting: WorkoutEntry?
    @State private var historyDays = 7
    @AppStorage(CompanionPreferences.characterKey) private var characterRaw = CompanionCharacter.male.rawValue
    @AppStorage(CompanionPreferences.visibleKey) private var showsCompanion = true

    private var today: String? { store.workoutDate }
    private var loggedToday: [WorkoutEntry] { store.workoutDay?.workouts ?? [] }
    private var busy: Bool { store.isMutating || store.isLoadingWorkouts }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 20) {
                header
                if let error = store.workoutError {
                    PixelStatus(state: .error(error)).accessibilityIdentifier("workouts.error")
                    PixelAction(title: "Try again", secondary: true, glyph: nil) { Task { await store.loadWorkouts() } }
                }
                if let stats = store.workoutStats {
                    planPanel(stats)
                    todayPanel
                    weekPanel(stats.week)
                    if !stats.prs.isEmpty { recordsPanel(stats.prs) }
                    historyPanel
                } else if store.workoutError == nil {
                    PixelStatus(state: .busy("Loading workouts. The server can take about a minute."), announce: false)
                }
            }.padding(20)
        }
        .background { PixelSceneBackground() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if store.workoutStats != nil {
                PixelAction(title: "Log sets", state: store.isMutating ? .disabled : .ready, glyph: .chevron) { logging = true }
                    .accessibilityIdentifier("workouts.log")
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(Theme.profileCanvas.opacity(0.96))
            }
        }
        .foregroundStyle(Theme.profileInk)
        .tint(Theme.profileAccent)
        .environment(\.colorScheme, .dark)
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
        return type == "Unplanned" ? "Free training day" : "Today: \(type)"
    }

    private var header: some View {
        PixelArtworkSlot(character: PixelFigureSelection.resolve(raw: characterRaw, visible: showsCompanion), companionState: busy ? .writing : .rest) {
            VStack(alignment: .leading, spacing: 2) {
                Text("Workouts").font(Theme.pixelFont(34, relativeTo: .largeTitle)).accessibilityAddTraits(.isHeader)
                Text(subtitle).font(Theme.pixelFont(21)).foregroundStyle(Theme.profileAccent).lineLimit(2)
            }
            .padding(.horizontal, 14).padding(.vertical, 10)
            .background(PixelBevel())
        }
    }

    private func planPanel(_ stats: WorkoutStatsPayload) -> some View {
        let plan = stats.plan.today
        let done = Set(loggedToday.map { $0.exercise.lowercased() })
        return PixelPanel(title: "Today's plan", glyph: .leaf) {
            if plan.type == "Unplanned" && plan.exercises.isEmpty {
                Text("NO PLAN SET").font(Theme.pixelFont(30)).foregroundStyle(Theme.profileAccent)
                Text("Log any exercise with Log sets.").font(.subheadline).foregroundStyle(Theme.profileMuted)
            } else {
                HStack(alignment: .firstTextBaseline) {
                    Text(plan.type.uppercased()).font(Theme.pixelFont(34, relativeTo: .title)).foregroundStyle(Theme.profileAccent)
                    Spacer()
                    if plan.done == true {
                        Text("CLEAR").font(Theme.pixelFont(19)).foregroundStyle(Theme.profileWellInk)
                            .padding(.horizontal, 10).padding(.vertical, 2)
                            .background(Theme.profileAccent, in: PixelPanelShape())
                            .accessibilityIdentifier("workouts.plan.done")
                    }
                }
                VStack(alignment: .leading, spacing: 10) {
                    ForEach(plan.exercises, id: \.self) { name in
                        let finished = done.contains(name.lowercased())
                        HStack(spacing: 12) {
                            Group {
                                if finished { PixelGlyphView(glyph: .check).foregroundStyle(Theme.profileAccent) }
                                else { Rectangle().stroke(Theme.profileOutline, lineWidth: 3).frame(width: 14, height: 14).frame(width: 20, height: 20) }
                            }
                            Text(name).font(.body.weight(finished ? .regular : .semibold))
                                .foregroundStyle(finished ? Theme.profileMuted : Theme.profileInk)
                                .strikethrough(finished, color: Theme.profileMuted)
                        }
                        .accessibilityElement(children: .ignore)
                        .accessibilityLabel(finished ? "\(name), logged" : name)
                    }
                }
            }
            if !stats.plan.next.isEmpty {
                Text("NEXT ▸ " + stats.plan.next.prefix(3).map(\.type).joined(separator: " · ").uppercased())
                    .font(Theme.pixelFont(18)).foregroundStyle(Theme.profileMuted)
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workouts.plan")
    }

    private var todayPanel: some View {
        PixelPanel(title: loggedToday.isEmpty ? "Logged today" : "Logged today · \(loggedToday.count)", glyph: .check) {
            if loggedToday.isEmpty {
                Text("Nothing logged yet today.").font(.subheadline).foregroundStyle(Theme.profileMuted)
                    .accessibilityIdentifier("workouts.today.empty")
            }
            ForEach(loggedToday) { entry in
                PixelWell {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(entry.exercise).font(.headline)
                            Text(WorkoutFormat.sets(entry.sets)).font(Theme.pixelFont(21)).foregroundStyle(Theme.profileAccent)
                            if !entry.workoutType.isEmpty {
                                Text(entry.workoutType.joined(separator: " · ").uppercased()).font(Theme.pixelFont(16)).foregroundStyle(Theme.profileMuted)
                            }
                        }
                        Spacer()
                        Button { deleting = entry } label: { Image(systemName: "trash").frame(width: 44, height: 44) }
                            .foregroundStyle(Theme.profileMuted)
                            .accessibilityLabel("Delete \(entry.exercise)")
                            .accessibilityIdentifier("workout-delete-\(entry.exercise)")
                            .disabled(store.isMutating)
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("workout-entry-\(entry.exercise)")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workouts.today")
    }

    private func weekPanel(_ week: WorkoutStatsPayload.Week) -> some View {
        PixelPanel(title: "This week") {
            Text(week.weekLabel.uppercased()).font(Theme.pixelFont(17)).foregroundStyle(Theme.profileMuted)
            HStack(spacing: 4) {
                ForEach(0..<7, id: \.self) { index in
                    Rectangle().fill(index < week.daysLogged ? Theme.profileAccent : Theme.profileOutline.opacity(0.45)).frame(height: 16)
                }
            }
            .padding(3)
            .overlay(Rectangle().stroke(Theme.profileWellInk, lineWidth: 2))
            .accessibilityHidden(true)
            HStack(spacing: 8) {
                statTile("DAYS", "\(week.daysLogged)")
                statTile("SETS", "\(week.totalSets)")
                statTile("VOL", WorkoutFormat.volume(week.totalVolume))
                statTile("STREAK", "\(week.streakWeeks)W")
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workouts.week")
    }

    private func statTile(_ label: String, _ value: String) -> some View {
        VStack(spacing: 0) {
            Text(value).font(Theme.pixelFont(28)).foregroundStyle(Theme.profileAccent).lineLimit(1).minimumScaleFactor(0.6)
            Text(label).font(Theme.pixelFont(15)).foregroundStyle(Theme.profileMuted)
        }
        .frame(maxWidth: .infinity, minHeight: 60)
        .background(PixelBevel(face: Theme.profileCanvas))
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("\(label.capitalized) \(value)")
    }

    private func recordsPanel(_ records: [WorkoutStatsPayload.PR]) -> some View {
        PixelPanel(title: "Personal records") {
            ForEach(records) { record in
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Text("★").font(Theme.pixelFont(21)).foregroundStyle(Theme.profileAccent)
                    Text(record.exercise).font(.subheadline.weight(.semibold)).lineLimit(1)
                    Spacer()
                    Text("\(WorkoutFormat.weight(record.maxWeight)) LB").font(Theme.pixelFont(22)).foregroundStyle(Theme.profileAccent)
                    Text(WorkoutFormat.day(record.date).uppercased()).font(Theme.pixelFont(15)).foregroundStyle(Theme.profileMuted)
                }
            }
        }
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("workouts.prs")
    }

    private var historyPanel: some View {
        let days = WorkoutHistoryGroups.days(store.workoutHistory, excluding: today)
        return PixelPanel(title: "Recent workouts") {
            if days.isEmpty {
                Text("Logged workouts show up here.").font(.subheadline).foregroundStyle(Theme.profileMuted)
            }
            ForEach(days.prefix(historyDays)) { day in
                PixelWell {
                    VStack(alignment: .leading, spacing: 6) {
                        HStack(alignment: .firstTextBaseline) {
                            Text(WorkoutFormat.day(day.date).uppercased()).font(Theme.pixelFont(21))
                            Spacer()
                            Text(day.types.joined(separator: " · ").uppercased()).font(Theme.pixelFont(17)).foregroundStyle(Theme.profileAccent).lineLimit(1)
                        }
                        ForEach(day.entries) { entry in
                            HStack(alignment: .firstTextBaseline, spacing: 8) {
                                Text(entry.exercise).font(.subheadline).lineLimit(1)
                                Spacer(minLength: 8)
                                Text(WorkoutFormat.sets(entry.sets)).font(.caption.monospacedDigit()).foregroundStyle(Theme.profileMuted)
                                    .lineLimit(1).minimumScaleFactor(0.8)
                            }
                        }
                    }
                }
                .accessibilityElement(children: .contain)
                .accessibilityIdentifier("workouts.history.\(day.date)")
            }
            if days.count > historyDays {
                PixelAction(title: "Show more", secondary: true, glyph: nil) { historyDays += 7 }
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
            VStack(alignment: .leading, spacing: 20) {
                PixelPanel(title: "Exercise", glyph: .leaf) {
                    PixelValueField(label: "Exercise name", text: $draft.exercise, id: "log.exercise", numeric: false, focus: $focus)
                    if !matches.isEmpty {
                        VStack(spacing: 8) {
                            ForEach(matches) { item in
                                Button { draft.choose(item, allowed: types); focus = nil } label: {
                                    HStack {
                                        Text(item.name).font(Theme.pixelFont(21))
                                        Spacer()
                                        Text(item.workoutType.joined(separator: " · ").uppercased()).font(Theme.pixelFont(16)).foregroundStyle(Theme.profileMuted)
                                    }.padding(.horizontal, 12).frame(minHeight: 44).contentShape(PixelPanelShape())
                                }
                                .buttonStyle(PixelActionStyle(secondary: true))
                                .accessibilityIdentifier("log.match.\(item.name)")
                            }
                        }
                    }
                    if !planExercises.isEmpty {
                        Text("FROM TODAY'S PLAN").font(Theme.pixelFont(17)).foregroundStyle(Theme.profileMuted)
                        ScrollView(.horizontal, showsIndicators: false) {
                            HStack(spacing: 10) {
                                ForEach(planExercises, id: \.self) { name in
                                    PixelChip(title: name, selected: draft.trimmedExercise.caseInsensitiveCompare(name) == .orderedSame) { pickPlanned(name) }
                                        .accessibilityIdentifier("log.plan.\(name)")
                                }
                            }.padding(.vertical, 6).padding(.horizontal, 2)
                        }
                    }
                }
                PixelPanel(title: "Workout type") {
                    ScrollView(.horizontal, showsIndicators: false) {
                        HStack(spacing: 10) {
                            ForEach(types, id: \.self) { type in
                                PixelChip(title: type.uppercased(), selected: draft.workoutType == type) { draft.workoutType = type }
                                    .accessibilityIdentifier("log.type.\(type)")
                            }
                        }.padding(.vertical, 6).padding(.horizontal, 2)
                    }
                }
                if let last, !last.sets.isEmpty {
                    HStack(alignment: .center, spacing: 12) {
                        VStack(alignment: .leading, spacing: 2) {
                            Text("LAST TIME\(last.date.map { " · " + WorkoutFormat.day($0).uppercased() } ?? "")").font(Theme.pixelFont(16)).foregroundStyle(Theme.profileMuted)
                            Text(WorkoutFormat.sets(last.sets)).font(Theme.pixelFont(21)).foregroundStyle(Theme.profileAccent)
                        }
                        Spacer()
                        Button { draft.copy(last) } label: {
                            Text("Copy").font(Theme.pixelFont(21)).padding(.horizontal, 16).frame(minHeight: 44).contentShape(PixelPanelShape())
                        }
                        .buttonStyle(PixelActionStyle())
                        .accessibilityIdentifier("log.copy-last")
                    }
                    .padding(14)
                    .background(PixelBevel())
                    .accessibilityElement(children: .contain)
                    .accessibilityIdentifier("log.last")
                }
                PixelPanel(title: "Sets") {
                    HStack {
                        Spacer()
                        Text("WEIGHT LB · REPS").font(Theme.pixelFont(16)).foregroundStyle(Theme.profileMuted)
                    }
                    ForEach(Array(draft.rows.enumerated()), id: \.element.id) { index, row in
                        setRow(index: index, id: row.id)
                    }
                    if draft.canAddSet {
                        PixelAction(title: "Add set", secondary: true, glyph: nil) { draft.addSet() }
                            .accessibilityIdentifier("log.add-set")
                    }
                    Text("Leave weight empty for bodyweight. Up to 4 sets per exercise.").font(.footnote).foregroundStyle(Theme.profileMuted)
                }
                if showProblem, let problem = draft.problem {
                    HStack(alignment: .top, spacing: 12) {
                        PixelGlyphView(glyph: .error)
                        Text(problem.message).font(.body).accessibilityIdentifier("log.problem")
                    }
                    .padding(14).background(PixelBevel()).foregroundStyle(Theme.profileDanger)
                }
                if let error = store.workoutError {
                    PixelStatus(state: .error(error))
                }
            }.padding(20)
        }
        .scrollDismissesKeyboard(.interactively)
        .background { PixelSceneBackground() }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            if focus == nil {
                PixelAction(title: "Save workout", state: store.isMutating ? .busy("Saving…") : .ready, busyTitle: "Saving…") { save() }
                    .accessibilityIdentifier("log.save")
                    .padding(.horizontal, 20).padding(.vertical, 12)
                    .background(Theme.profileCanvas.opacity(0.96))
            }
        }
        .foregroundStyle(Theme.profileInk)
        .tint(Theme.profileAccent)
        .environment(\.colorScheme, .dark)
        .navigationTitle("Log sets").navigationBarTitleDisplayMode(.inline)
        .toolbarBackground(Theme.profileCanvas, for: .navigationBar)
        .toolbarBackground(.visible, for: .navigationBar)
        .toolbarColorScheme(.dark, for: .navigationBar)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) {
                Button { done() } label: {
                    Text("Cancel").font(Theme.pixelFont(21)).padding(.horizontal, 12).frame(minHeight: 40).contentShape(PixelPanelShape())
                }
                .buttonStyle(PixelActionStyle(secondary: true))
                .accessibilityIdentifier("log.cancel")
            }
            ToolbarItemGroup(placement: .keyboard) {
                Spacer()
                Button("Done") { focus = nil }
            }
        }
        .presentationBackground(Theme.profileCanvas)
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
            Text("\(index + 1)").font(Theme.pixelFont(24)).foregroundStyle(Theme.profileWellInk)
                .frame(width: 40, height: 44).background(PixelBevel(face: Theme.profileAccent))
                .accessibilityHidden(true)
            numberField("lb", weight, key: "w\(index)", decimal: true)
                .accessibilityLabel("Set \(index + 1) weight in pounds")
                .accessibilityIdentifier("log.set.\(index).weight")
            Text("×").font(Theme.pixelFont(24)).foregroundStyle(Theme.profileMuted).accessibilityHidden(true)
            numberField("reps", reps, key: "r\(index)", decimal: false)
                .accessibilityLabel("Set \(index + 1) reps")
                .accessibilityIdentifier("log.set.\(index).reps")
            if draft.rows.count > 1 {
                Button { draft.removeSet(id) } label: { Image(systemName: "minus").font(.body.weight(.bold)).frame(width: 44, height: 44) }
                    .foregroundStyle(Theme.profileMuted)
                    .accessibilityLabel("Remove set \(index + 1)")
            }
        }
    }

    private func numberField(_ prompt: String, _ text: Binding<String>, key: String, decimal: Bool) -> some View {
        TextField("", text: text, prompt: Text(prompt).foregroundStyle(Theme.profileWellMuted))
            .keyboardType(decimal ? .decimalPad : .numberPad)
            .font(Theme.pixelFont(24).monospacedDigit())
            .multilineTextAlignment(.center)
            .focused($focus, equals: key)
            .foregroundStyle(Theme.profileWellInk).tint(Theme.profileWellInk)
            .frame(minHeight: 48)
            .background(PixelBevel(face: Theme.profileMint, inset: true, focused: focus == key))
    }

    private func save() {
        focus = nil
        guard let body = draft.body(date: store.workoutDate) else { showProblem = true; return }
        showProblem = false
        Task { if await store.logWorkout(body) { done() } }
    }
}
