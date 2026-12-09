#if DEBUG
import Foundation

// Explicitly synthetic, network-free UI acceptance. Never installed in Release.
final class OfflineFixtureProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        let path = request.url?.path ?? ""
        var status = 200
        let text: String
        switch path {
        case "/api/today": text = Self.day
        case "/api/presets": text = #"{"presets":[{"name":"Synthetic shake","emoji":"🥛","calories":150,"protein":30,"carbs":3,"fat":2.5,"fiber":0,"meal":"Snack","sort_order":1},{"name":"Synthetic bowl","emoji":"🌯","calories":625,"protein":75,"carbs":38,"fat":22,"fiber":0,"meal":"Lunch","sort_order":2}]}"#
        case "/api/log-preset": text = Self.day
        case "/api/presets/edit": text = #"{"presets":[{"name":"Synthetic morning shake","emoji":"🧋","calories":150,"protein":30,"carbs":3,"fat":2.5,"fiber":0,"meal":"Breakfast","sort_order":1},{"name":"Synthetic bowl","emoji":"🌯","calories":625,"protein":75,"carbs":38,"fat":22,"fiber":0,"meal":"Lunch","sort_order":2}]}"#
        case "/api/presets/remove": text = #"{"presets":[{"name":"Synthetic shake","emoji":"🥛","calories":150,"protein":30,"carbs":3,"fat":2.5,"fiber":0,"meal":"Snack","sort_order":1}]}"#
        case let route where route.hasPrefix("/api/meal/") && route.hasSuffix("/repeat"): text = Self.day
        case let route where route.hasPrefix("/api/meal/") && route.hasSuffix("/save-preset"): text = #"{"presets":[{"name":"Synthetic shake","emoji":"🥛","calories":150,"protein":30,"carbs":3,"fat":2.5,"fiber":0,"meal":"Snack","sort_order":1},{"name":"Synthetic bowl","emoji":"🌯","calories":625,"protein":75,"carbs":38,"fat":22,"fiber":0,"meal":"Lunch","sort_order":2},{"name":"Synthetic eggs","emoji":"🍽️","calories":140,"protein":12,"carbs":1,"fat":10,"fiber":0,"meal":"Breakfast","sort_order":3}]}"#
        case "/api/profile": text = #"{"needs_setup":false,"profile":{"height_cm":180.3,"weight_kg":81.6,"age":30,"sex":"male","activity":"moderate","goal":"lose"},"targets":{"calories":2270,"protein":163,"carbs":256,"fat":63,"fiber":32}}"#
        case "/api/workout-stats": text = Self.workoutStats
        case "/api/exercises": text = Self.exercises
        case "/api/workouts/history": text = Self.workoutHistory
        case "/api/workouts/last":
            let query = URLComponents(url: request.url!, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "exercise" }?.value ?? ""
            text = query.lowercased() == "incline dumbbell press" ? Self.lastIncline : #"{"sets":[]}"#
        case "/api/workout":
            let body = Self.readBody(request)
            let entry: [String: Any] = ["id": "d1000000-0000-4000-8000-0000000000\(10 + Self.loggedWorkouts.count)", "exercise": body["exercise"] as? String ?? "",
                                        "workout_type": [body["workout_type"] as? String ?? ""], "muscle_group": ["Chest"], "sets": body["sets"] as? [[String: Any]] ?? [],
                                        "date": body["date"] as? String ?? "2026-11-16", "created_time": "2026-11-16T19:00:00Z"]
            Self.loggedWorkouts.append(entry)
            text = String(data: (try? JSONSerialization.data(withJSONObject: entry)) ?? Data(), encoding: .utf8) ?? "{}"
        case let route where route.hasPrefix("/api/workout/") && request.httpMethod == "DELETE":
            let id = String(route.dropFirst("/api/workout/".count))
            Self.deletedWorkouts.insert(id)
            text = #"{"deleted":"\#(id)"}"#
        case let route where route.hasPrefix("/api/workouts/"): text = Self.workoutDay
        case "/api/trends": text = #"{"days":[{"date":"2026-11-16","day_label":"Mon","calories":100,"protein":0,"carbs":0,"fat":0,"target_calories":2000,"target_protein":150,"macros_complete":false}],"weekly":[],"weight":{"current_kg":0,"goal_kg":0}}"#
        default:
            if path.hasPrefix("/api/agent-canvas/") && path.hasSuffix("/turn") {
                let body = Self.readBody(request)
                if body["message"] as? String == "00016000275287" {
                    text = #"{"reply":"Synthetic barcode preview. 1 serving, 100 kcal. Log this meal?","approval":null,"quickReplies":["Log it","Cancel"]}"#
                } else if body["message"] as? String == "a banana" {
                    text = Self.cardTurn(0, labels: ["Log it", "Cancel"])
                } else if body["message"] as? String == "Log it" {
                    text = Self.cardTurn(1)
                } else if ["What's left today?", "How much protein today?", "Show my daily totals"].contains(body["message"] as? String ?? "") {
                    text = Self.cardTurn(3)
                } else if body["message"] as? String == "simulate save failure" {
                    text = Self.cardTurn(2)
                } else if body["message"] as? String == "simulate safe retry" {
                    text = Self.cardTurn(2, safe: true)
                } else if body["message"] as? String == "simulate changed nutrition" {
                    text = Self.cardTurn(0, labels: ["Log it", "Cancel"], notice: "Nutrition changed. Review the updated amounts and confirm again.")
                } else if body["message"] as? String == "simulate failed edit" {
                    text = Self.cardTurn(0, labels: ["Log it", "Cancel"], notice: "I couldn't process that change. Nothing was saved. Here is the unchanged preview.")
                } else if body["message"] as? String == "simulate modified meal" {
                    text = Self.cardTurn(0, labels: ["Log it", "Cancel"], modified: true)
                } else if body["message"] as? String == "fractional totals" {
                    text = Self.cardTurn(3, fractional: true)
                } else {
                    text = #"{"reply":"Synthetic reply received. No backend writes occurred.","approval":null,"quickReplies":[]}"#
                }
            } else { status = 400; text = #"{"error":"Unsupported offline fixture route"}"# }
        }
        guard let url = request.url, let response = HTTPURLResponse(url: url, statusCode: status, httpVersion: nil, headerFields: ["Content-Type":"application/json"]) else { return }
        client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
        client?.urlProtocol(self, didLoad: Data(text.utf8))
        client?.urlProtocolDidFinishLoading(self)
    }
    static let surfaceExamples = #"{"reply":"Synthetic offline fixtures. No backend writes occurred.","approval":null,"quickReplies":["Log it","Cancel"],"surfaces":[{"kind":"meal_preview","date":"2026-11-16","meal":"Snack","foods":[{"name":"Synthetic banana","portion":"1 banana","assumed":false,"calories":100,"protein":null,"carbs":20,"fat":1,"fiber":2,"source":"Synthetic offline fixture","not_counted_reason":null}],"totals":{"calories":100,"protein":null,"carbs":20,"fat":1,"fiber":2},"macros_complete":false,"day_after":{"totals":{"calories":400,"protein":null,"carbs":50,"fat":11,"fiber":7},"targets":{"calories":2000,"protein":150,"carbs":200,"fat":60,"fiber":25},"macros_complete":false,"target_source":"configured"}},{"kind":"meal_receipt","date":"2026-11-16","meal":"Snack","entries":[{"id":"c1000000-0000-4000-8000-000000000001","name":"Synthetic banana","calories":100,"protein":null,"carbs":20,"fat":1,"fiber":2}],"totals":{"calories":100,"protein":null,"carbs":20,"fat":1,"fiber":2},"macros_complete":false,"day_after":{"totals":{"calories":400,"protein":null,"carbs":50,"fat":11,"fiber":7},"targets":{"calories":2000,"protein":150,"carbs":200,"fat":60,"fiber":25},"macros_complete":false,"target_source":"configured"}},{"kind":"save_failed","reason":"Review the saved day before trying again.","retry_safe":false},{"kind":"day_totals","date":"2026-11-16","totals":{"calories":400,"protein":null,"carbs":50,"fat":11,"fiber":7},"targets":{"calories":2000,"protein":150,"carbs":200,"fat":60,"fiber":25},"remaining":{"calories":1600,"protein":null,"carbs":150,"fat":49,"fiber":18},"macros_complete":false,"target_source":"configured"}]}"#

    static func cardTurn(_ index: Int, labels: [String] = [], safe: Bool = false, notice: String? = nil, modified: Bool = false, fractional: Bool = false) -> String {
        guard var object = try? JSONSerialization.jsonObject(with: Data(surfaceExamples.utf8)) as? [String: Any],
              let cards = object["surfaces"] as? [[String: Any]], cards.indices.contains(index) else { return "{}" }
        var card = cards[index]
        if safe { card["retry_safe"] = true }
        if let notice { card["notice"] = notice }
        if modified, var foods = card["foods"] as? [[String: Any]], !foods.isEmpty {
            foods[0]["name"] = "Synthetic restaurant meal"
            foods[0]["modifications"] = "remove tomato"
            foods[0]["recipe_note"] = "STANDARD recipe; nutrition unchanged for minor garnish changes"
            card["foods"] = foods
        }
        if fractional, var totals = card["totals"] as? [String: Any], var remaining = card["remaining"] as? [String: Any] {
            totals["calories"] = 400.25
            remaining["calories"] = 1599.75
            card["totals"] = totals
            card["remaining"] = remaining
        }
        object["surfaces"] = [card]
        object["quickReplies"] = labels
        guard let data = try? JSONSerialization.data(withJSONObject: object), let text = String(data: data, encoding: .utf8) else { return "{}" }
        return text
    }

    override func stopLoading() {}
    private static func readBody(_ request: URLRequest) -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var bytes = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable { let count = stream.read(&bytes, maxLength: bytes.count); if count <= 0 { break }; data.append(contentsOf: bytes.prefix(count)) }
        }
        return (try? JSONSerialization.jsonObject(with: data) as? [String: Any]) ?? [:]
    }
    static var loggedWorkouts: [[String: Any]] = []
    static var deletedWorkouts = Set<String>()
    static let benchToday: [String: Any] = ["id": "d1000000-0000-4000-8000-000000000001", "exercise": "Bench Press", "workout_type": ["Push"], "muscle_group": ["Chest", "Triceps"],
                                            "sets": [["weight": 185, "reps": 8], ["weight": 185, "reps": 8], ["weight": 185, "reps": 7]], "date": "2026-11-16", "created_time": "2026-11-16T18:02:00Z"]
    static var workoutDay: String {
        let rows = ([benchToday] + loggedWorkouts).filter { !deletedWorkouts.contains($0["id"] as? String ?? "") }
        let object: [String: Any] = ["date": "2026-11-16", "day_label": "Monday", "workouts": rows]
        return String(data: (try? JSONSerialization.data(withJSONObject: object)) ?? Data(), encoding: .utf8) ?? "{}"
    }
    static let workoutStats = #"{"today":{"date":"2026-11-16","entries":1,"exercises":[{"name":"Bench Press","sets":3,"weight":"185","reps":"8"}]},"week":{"week_start":"2026-11-16","week_label":"Nov 16 to Nov 22","days_logged":1,"total_sets":3,"total_volume":4255,"streak_weeks":6},"coverage":{"muscle_groups":{"Chest":1},"workout_types":{"Push":1},"untouched":["Back","Legs"],"muscle_coverage_complete":true,"unclassified_days":[],"note":null},"prs":[{"exercise":"Deadlift","max_weight":315,"date":"2026-11-13"},{"exercise":"Bench Press","max_weight":205,"date":"2026-11-09"},{"exercise":"Back Squat","max_weight":255,"date":"2026-11-11"}],"plan":{"today":{"type":"Push","exercises":["Bench Press","Incline Dumbbell Press","Overhead Press","Tricep Pushdown"],"done":false},"next":[{"type":"Pull","exercises":["Deadlift","Lat Pulldown"]},{"type":"Legs","exercises":["Back Squat"]}]}}"#
    static let exercises = #"{"exercises":[{"name":"Bench Press","workout_type":["Push"],"muscle_group":["Chest"],"equipment":"Barbell","difficulty":"Intermediate","swaps":[]},{"name":"Incline Dumbbell Press","workout_type":["Push"],"muscle_group":["Chest"],"equipment":"Dumbbell","difficulty":"Intermediate","swaps":[]},{"name":"Overhead Press","workout_type":["Push"],"muscle_group":["Shoulders"],"equipment":"Barbell","difficulty":"Intermediate","swaps":[]},{"name":"Deadlift","workout_type":["Pull"],"muscle_group":["Back"],"equipment":"Barbell","difficulty":"Advanced","swaps":[]},{"name":"Lat Pulldown","workout_type":["Pull"],"muscle_group":["Back"],"equipment":"Cable","difficulty":"Beginner","swaps":[]},{"name":"Back Squat","workout_type":["Legs"],"muscle_group":["Quads"],"equipment":"Barbell","difficulty":"Intermediate","swaps":[]}]}"#
    static let lastIncline = #"{"exercise":"Incline Dumbbell Press","sets":[{"weight":60,"reps":10},{"weight":60,"reps":10},{"weight":60,"reps":9}],"date":"2026-11-12","workout_type":["Push"]}"#
    static let workoutHistory = #"{"workouts":[{"id":"d1000000-0000-4000-8000-000000000001","exercise":"Bench Press","workout_type":["Push"],"muscle_group":["Chest"],"sets":[{"weight":185,"reps":8},{"weight":185,"reps":8},{"weight":185,"reps":7}],"date":"2026-11-16","created_time":"2026-11-16T18:02:00Z"},{"id":"d1000000-0000-4000-8000-000000000002","exercise":"Deadlift","workout_type":["Pull"],"muscle_group":["Back"],"sets":[{"weight":315,"reps":3},{"weight":295,"reps":5}],"date":"2026-11-13","created_time":"2026-11-13T18:00:00Z"},{"id":"d1000000-0000-4000-8000-000000000003","exercise":"Lat Pulldown","workout_type":["Pull"],"muscle_group":["Back"],"sets":[{"weight":140,"reps":10},{"weight":140,"reps":10},{"weight":140,"reps":9}],"date":"2026-11-13","created_time":"2026-11-13T18:20:00Z"},{"id":"d1000000-0000-4000-8000-000000000004","exercise":"Incline Dumbbell Press","workout_type":["Push"],"muscle_group":["Chest"],"sets":[{"weight":60,"reps":10},{"weight":60,"reps":10},{"weight":60,"reps":9}],"date":"2026-11-12","created_time":"2026-11-12T18:00:00Z"},{"id":"d1000000-0000-4000-8000-000000000005","exercise":"Back Squat","workout_type":["Legs"],"muscle_group":["Quads"],"sets":[{"weight":255,"reps":5},{"weight":235,"reps":8},{"weight":235,"reps":8}],"date":"2026-11-11","created_time":"2026-11-11T18:00:00Z"},{"id":"d1000000-0000-4000-8000-000000000006","exercise":"Pull-up","workout_type":["Pull"],"muscle_group":["Back"],"sets":[{"weight":0,"reps":10},{"weight":0,"reps":8}],"date":"2026-11-10","created_time":"2026-11-10T18:00:00Z"}]}"#
    static let day = #"{"date":"2026-11-16","day_label":"Monday","day_timing":{"time_zone":"America/New_York","rollover_hour":4,"effective_date":"2026-11-16"},"has_targets":false,"macros_complete":false,"macro_note":"Synthetic calorie-only fixture. Nutrients unknown.","totals":{"calories":100,"protein":0,"carbs":0,"fat":0,"fiber":0},"targets":{"calories":2000,"protein":150,"carbs":200,"fat":60,"fiber":25},"remaining":{"calories":1900,"protein":150,"carbs":200,"fat":60,"fiber":25},"meals":[{"id":"synthetic-entry","name":"Synthetic calorie-only meal","meal":"Snack","calories":100,"protein":null,"carbs":null,"fat":null,"fiber":null},{"id":"c1000000-0000-4000-8000-000000000001","name":"Synthetic eggs","meal":"Breakfast","calories":140,"protein":12,"carbs":1,"fat":10,"fiber":0}]}"#
}
#endif
