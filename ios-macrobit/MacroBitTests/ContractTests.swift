import XCTest
@testable import MacroBit

final class FixtureProtocol: URLProtocol {
    static var handler: ((URLRequest) throws -> (Int, Data))?
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        do {
            guard let handler = Self.handler else { throw URLError(.badServerResponse) }
            let (status, data) = try handler(request)
            let response = HTTPURLResponse(url: request.url!, statusCode: status, httpVersion: nil, headerFields: ["Content-Type": "application/json"])!
            client?.urlProtocol(self, didReceive: response, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch { client?.urlProtocol(self, didFailWithError: error) }
    }
    override func stopLoading() {}
}

@MainActor
final class ContractTests: XCTestCase {
    let dayJSON = Data(#"{"date":"2026-11-16","day_label":"Monday","day_timing":{"time_zone":"America/New_York","rollover_hour":4,"effective_date":"2026-11-16"},"has_targets":false,"macros_complete":false,"macro_note":"Protein is unknown","totals":{"calories":100,"protein":0,"carbs":0,"fat":0,"fiber":0},"targets":{"calories":2000,"protein":150,"carbs":200,"fat":60,"fiber":25},"remaining":{"calories":1900,"protein":150,"carbs":200,"fat":60,"fiber":25},"meals":[{"id":"fixture-meal","name":"Calorie-only","meal":"Snack","calories":100,"protein":null,"carbs":null,"fat":null,"fiber":null}]}"#.utf8)

    func client(onUnauthorized: @escaping () -> Void = {}) -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        return APIClient(baseURL: URL(string: "https://fixture.invalid")!, tokenProvider: { "not-a-credential" }, session: URLSession(configuration: config), onUnauthorized: onUnauthorized)
    }

    func body(_ request: URLRequest) throws -> [String: Any] {
        if let data = request.httpBody { return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any]) }
        let stream = try XCTUnwrap(request.httpBodyStream)
        stream.open(); defer { stream.close() }
        var data = Data(); var buffer = [UInt8](repeating: 0, count: 1024)
        while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(contentsOf: buffer.prefix(count)) }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func testEveryAllowedRouteHeadersKeysAndTimeouts() async throws {
        var calls = [(String, String)]()
        FixtureProtocol.handler = { request in
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer not-a-credential")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Content-Type"), "application/json")
            XCTAssertEqual(request.value(forHTTPHeaderField: "X-Nutrient-Contract"), "nullable-v1")
            let path = request.url!.path
            calls.append((request.httpMethod!, path))
            XCTAssertEqual(request.timeoutInterval, path.contains("agent-canvas") ? 120 : 45)
            if path.contains("agent-canvas") {
                let json = try self.body(request)
                XCTAssertEqual(Set(json.keys), ["turn_id", "message"])
                return (200, Data(#"{"reply":"Preview","approval":null,"quickReplies":["Log it","Cancel"]}"#.utf8))
            }
            if path == "/api/log" {
                let json = try self.body(request)
                XCTAssertEqual(Set(json.keys), ["name","calories","protein","carbs","fat","fiber","macro_source","meal","date"])
                XCTAssertEqual(json["date"] as? String, "2026-11-16")
            }
            if path == "/api/log-preset" {
                XCTAssertEqual(Set(try self.body(request).keys), ["preset_name","servings","meal","date"])
            }
            if path == "/api/presets" { return (200, Data(#"{"presets":[]}"#.utf8)) }
            if path == "/api/trends" { XCTAssertEqual(request.url!.query, "days=7"); return (200, Data(#"{"days":[],"weekly":[],"weight":{"current_kg":0,"goal_kg":0}}"#.utf8)) }
            return (200, self.dayJSON)
        }
        let api = client()
        _ = try await api.today(); _ = try await api.day("2026-11-16"); _ = try await api.presets()
        _ = try await api.logMeal(LogMealBody(name: "Test", calories: 100, protein: 1, carbs: 2, fat: 3, fiber: 4, macroSource: "Nutrition label", meal: "Snack", day: "2026-11-16"))
        _ = try await api.logPreset(LogPresetBody(presetName: "Preset", servings: 1, meal: "Lunch", day: "2026-11-16"))
        _ = try await api.deleteMeal("fixture-meal"); _ = try await api.trends(days: 7)
        _ = try await api.turn(sessionID: UUID(), turnID: UUID(), message: "a banana")
        XCTAssertEqual(calls.count, 8)
        XCTAssertEqual(Set(calls.map { $0.1 }), ["/api/today","/api/day/2026-11-16","/api/presets","/api/log","/api/log-preset","/api/meal/fixture-meal","/api/trends", calls.last!.1])
    }

    func testAppleSignInSendsTokenNonceAndNameWithoutBearer() async throws {
        FixtureProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/auth/apple")
            XCTAssertNil(request.value(forHTTPHeaderField: "Authorization"))
            let json = try self.body(request)
            XCTAssertEqual(Set(json.keys), ["identity_token", "nonce", "name"])
            XCTAssertEqual(json["nonce"] as? String, "raw-nonce")
            return (200, Data(#"{"token":"mmd_fixture","user_id":"u1","display_name":"Matt","is_new":true}"#.utf8))
        }
        let result = try await client().signInWithApple(AppleSignInBody(identityToken: "a.b.c", nonce: "raw-nonce", name: "Matt"))
        XCTAssertEqual(result, AppleSignInPayload(token: "mmd_fixture", userId: "u1", displayName: "Matt", isNew: true))
    }

    func testAppleSignInRefusalIsNotTreatedAsSignOut() async throws {
        var unauthorized = 0
        FixtureProtocol.handler = { _ in (401, Data(#"{"error":"Apple sign-in could not be verified."}"#.utf8)) }
        do { _ = try await client(onUnauthorized: { unauthorized += 1 }).signInWithApple(AppleSignInBody(identityToken: "a.b.c", nonce: "n", name: nil)); XCTFail("expected refusal") }
        catch let error as APIError { XCTAssertEqual(error.errorDescription, "Apple sign-in could not be verified.") }
        XCTAssertEqual(unauthorized, 0)
    }

    func testAppleSignInStoresIssuedTokenOnlyAfterTodayAccepts() async {
        var paths: [String] = []
        FixtureProtocol.handler = { request in
            paths.append(request.url?.path ?? "")
            if request.url?.path == "/api/auth/apple" { return (200, Data(#"{"token":"mmd_issued","user_id":"u1","display_name":"Matt","is_new":false}"#.utf8)) }
            if request.url?.path == "/api/today" {
                XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer mmd_issued")
                return (200, self.dayJSON)
            }
            return (200, Data(#"{"presets":[]}"#.utf8))
        }
        let vault = MemoryVault()
        let store = AppStore(api: client(), vault: vault)
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        store.candidateClient = { provider in APIClient(baseURL: URL(string: "https://fixture.invalid")!, tokenProvider: provider, session: URLSession(configuration: config)) }
        let ok = await store.signInWithApple(identityToken: "a.b.c", nonce: "raw-nonce-raw-nonce", name: nil)
        XCTAssertTrue(ok); XCTAssertTrue(store.isSignedIn)
        XCTAssertEqual(vault.value, "mmd_issued")
        XCTAssertEqual(Array(paths.prefix(2)), ["/api/auth/apple", "/api/today"])
    }

    func testAppleSignInFailureStoresNothing() async {
        FixtureProtocol.handler = { _ in (401, Data(#"{"error":"Apple sign-in could not be verified."}"#.utf8)) }
        let vault = MemoryVault()
        let store = AppStore(api: client(), vault: vault)
        let ok = await store.signInWithApple(identityToken: "a.b.c", nonce: "raw-nonce-raw-nonce", name: nil)
        XCTAssertFalse(ok); XCTAssertFalse(store.isSignedIn); XCTAssertNil(vault.value)
        XCTAssertEqual(store.errorMessage, "Apple sign-in could not be verified.")
    }

    func testSignOutEverywhereRevokesBearerThenClears() async {
        var revoked: [String?] = []
        FixtureProtocol.handler = { request in
            XCTAssertEqual(request.url?.path, "/api/auth/sign-out"); XCTAssertEqual(request.httpMethod, "POST")
            revoked.append(request.value(forHTTPHeaderField: "Authorization"))
            return (200, Data(#"{"signed_out":true}"#.utf8))
        }
        let vault = MemoryVault(); vault.value = "not-a-credential"
        let store = AppStore(api: client(), vault: vault)
        store.isSignedIn = true
        await store.signOutEverywhere()
        XCTAssertEqual(revoked, ["Bearer not-a-credential"])
        XCTAssertFalse(store.isSignedIn); XCTAssertNil(vault.value)
    }

    func testSignOutEverywhereStillClearsWhenServerUnreachable() async {
        FixtureProtocol.handler = { _ in throw URLError(.notConnectedToInternet) }
        let vault = MemoryVault(); vault.value = "not-a-credential"
        let store = AppStore(api: client(), vault: vault)
        store.isSignedIn = true
        await store.signOutEverywhere()
        XCTAssertFalse(store.isSignedIn); XCTAssertNil(vault.value)
    }

    func testAppleNonceIsRandomAndHashedForApple() {
        let a = AppleNonce.make(), b = AppleNonce.make()
        XCTAssertEqual(a.count, 32); XCTAssertNotEqual(a, b)
        XCTAssertEqual(AppleNonce.sha256("abc"), "ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad")
    }

    func testTurnSerializesCanonicalUUIDsWithoutChangingValuesOrMessage() async throws {
        let sessionID = try XCTUnwrap(UUID(uuidString: "ABCDEFAB-CDEF-4ABC-8DEF-ABCDEFABCDEF"))
        let turnID = try XCTUnwrap(UUID(uuidString: "FEDCBAFE-DCBA-4FED-9CBA-FEDCBAFEDCBA"))
        let message = "Log ABCDEFAB-CDEF-4ABC-8DEF-ABCDEFABCDEF exactly AS IS"
        var calls = 0
        FixtureProtocol.handler = { request in
            calls += 1
            XCTAssertEqual(request.httpMethod, "POST")
            XCTAssertEqual(request.url?.path, "/api/agent-canvas/abcdefab-cdef-4abc-8def-abcdefabcdef/turn")
            let json = try self.body(request)
            XCTAssertEqual(Set(json.keys), ["turn_id", "message"])
            XCTAssertEqual(json["turn_id"] as? String, "fedcbafe-dcba-4fed-9cba-fedcbafedcba")
            XCTAssertEqual(json["message"] as? String, message)
            XCTAssertEqual(request.url?.pathComponents.dropLast().last.flatMap(UUID.init(uuidString:)), sessionID)
            XCTAssertEqual((json["turn_id"] as? String).flatMap(UUID.init(uuidString:)), turnID)
            return (200, Data(#"{"reply":"OK","quickReplies":[]}"#.utf8))
        }
        _ = try await client().turn(sessionID: sessionID, turnID: turnID, message: message)
        XCTAssertEqual(calls, 1)
        XCTAssertEqual(sessionID.uuidString, "ABCDEFAB-CDEF-4ABC-8DEF-ABCDEFABCDEF")
        XCTAssertEqual(turnID.uuidString, "FEDCBAFE-DCBA-4FED-9CBA-FEDCBAFEDCBA")
    }

    func testStringRouteIdentifierPreservesCase() async throws {
        var calls = 0
        FixtureProtocol.handler = { request in
            calls += 1
            XCTAssertEqual(request.httpMethod, "DELETE")
            XCTAssertEqual(request.url?.path, "/api/meal/ABCDEFAB-CDEF-4ABC-8DEF-ABCDEFABCDEF")
            return (200, self.dayJSON)
        }
        _ = try await client().deleteMeal("ABCDEFAB-CDEF-4ABC-8DEF-ABCDEFABCDEF")
        XCTAssertEqual(calls, 1)
    }

    func testNullsAndAuthoritativeEffectiveDate() async throws {
        FixtureProtocol.handler = { _ in (200, self.dayJSON) }
        let store = AppStore(api: client(), vault: MemoryVault())
        await store.refreshToday()
        XCTAssertEqual(store.effectiveDate, "2026-11-16")
        XCTAssertNil(store.day?.meals.first?.protein)
        XCTAssertEqual(nutrientText(store.day?.meals.first?.protein), "Unknown")
        XCTAssertFalse(try XCTUnwrap(store.day).nutrientsComplete)
        XCTAssertEqual(store.day?.macroNote, "Protein is unknown")
    }

    func testMalformedSurfaceDoesNotEraseValidMetricsForm() throws {
        let data = Data(#"{"reply":"Legacy metrics","surfaces":[17,{"components":[{"component":"ProfileMetrics"}]}]}"#.utf8)
        let turn = try JSONDecoder().decode(CoachTurn.self, from: data)
        XCTAssertTrue(turn.wantsMetricsForm)
        XCTAssertEqual(turn.reply, "Legacy metrics")
    }

    func testCanonicalFourSurfaceFixtureDecodes() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Verification/Fixtures/chat-surfaces.json"))
        let turn = try JSONDecoder().decode(CoachTurn.self, from: data)
        XCTAssertEqual(turn.surfaces.count, 4)
        XCTAssertEqual(turn.reply, "Synthetic offline fixtures. No backend writes occurred.")
        let embedded = try JSONDecoder().decode(CoachTurn.self, from: Data(OfflineFixtureProtocol.surfaceExamples.utf8))
        XCTAssertEqual(embedded.surfaces, turn.surfaces)
        XCTAssertEqual(embedded.quickReplies, turn.quickReplies)
        guard case .mealPreview(let preview) = turn.surfaces[0],
              case .mealReceipt(let receipt) = turn.surfaces[1],
              case .saveFailed(let failure) = turn.surfaces[2],
              case .dayTotals(let totals) = turn.surfaces[3] else { return XCTFail("All four discriminated kinds must decode") }
        XCTAssertEqual(preview.foods.first?.nutrition.calories, 100)
        XCTAssertNil(preview.foods.first?.nutrition.protein)
        XCTAssertNil(preview.totals.protein)
        XCTAssertEqual(preview.day_after?.totals.calories, 400)
        XCTAssertFalse(preview.macros_complete)
        XCTAssertEqual(receipt.entries.first?.id, "c1000000-0000-4000-8000-000000000001")
        XCTAssertEqual(receipt.totals, preview.totals)
        XCTAssertFalse(failure.retry_safe)
        XCTAssertEqual(totals.remaining.calories, 1600)
        XCTAssertNil(totals.remaining.protein)
    }

    func testUnknownMalformedAndPrimitiveCardsPreserveValidPeers() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Verification/Fixtures/chat-surfaces.json"))
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let cards = try XCTUnwrap(original["surfaces"] as? [[String: Any]])
        var malformed = cards[0]
        malformed["foods"] = []
        let mixed: [String: Any] = ["reply": "Still readable", "surfaces": [17, NSNull(), ["kind": "future"], malformed, cards[1], cards[3]], "quickReplies": ["Cancel"]]
        let turn = try JSONDecoder().decode(CoachTurn.self, from: JSONSerialization.data(withJSONObject: mixed))
        XCTAssertEqual(turn.surfaces.count, 2)
        XCTAssertEqual(turn.quickReplies, ["Cancel"])
        XCTAssertEqual(turn.reply, "Still readable")
        guard case .mealReceipt = turn.surfaces[0], case .dayTotals = turn.surfaces[1] else { return XCTFail("Valid peers must keep their order") }
    }

    func testSurfaceFormattingPreservesFractionalNumbersAndNulls() {
        for value in [12.25, 400.25, 1599.75, -2.75, 0.000000001] {
            XCTAssertEqual(Double(surfaceNumber(value)), value)
        }
        XCTAssertEqual(surfaceNumber(nil), "Unknown")
        XCTAssertEqual(surfaceNutrientText(nil), "Unknown")
        XCTAssertEqual(surfaceNutrientText(12.25), "12.25g")
    }

    func testCodeOwnedPreviewNoticesAndRecipeDetailsDecode() throws {
        let notice = "Nutrition changed. Review the updated amounts and confirm again."
        let turn = try JSONDecoder().decode(CoachTurn.self, from: Data(OfflineFixtureProtocol.cardTurn(0, notice: notice, modified: true).utf8))
        guard let card = turn.surfaces.first, case .mealPreview(let preview) = card else { return XCTFail("Readable preview required") }
        XCTAssertEqual(preview.notice, notice)
        XCTAssertEqual(preview.foods.first?.modifications, "remove tomato")
        XCTAssertEqual(preview.foods.first?.recipe_note, "STANDARD recipe; nutrition unchanged for minor garnish changes")
    }

    func testInvalidNutrientOrMissingFieldFallsBackToOriginalText() throws {
        let data = try Data(contentsOf: URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("Verification/Fixtures/chat-surfaces.json"))
        let original = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
        let card = try XCTUnwrap((original["surfaces"] as? [[String: Any]])?.first)
        for bad in [["calories": -1, "protein": NSNull(), "carbs": 20, "fat": 1, "fiber": 2], ["calories": 100, "carbs": 20, "fat": 1, "fiber": 2]] as [[String: Any]] {
            var malformed = card; malformed["totals"] = bad
            let turn = try JSONDecoder().decode(CoachTurn.self, from: JSONSerialization.data(withJSONObject: ["reply": "Original text", "surfaces": [malformed]]))
            XCTAssertTrue(turn.surfaces.isEmpty)
            XCTAssertEqual(turn.reply, "Original text")
        }
    }

    func test401SignsOutAndClearsConversation() async {
        let vault = MemoryVault(); vault.value = "not-a-credential"
        let store = AppStore(api: client(), vault: vault)
        store.isSignedIn = true
        FixtureProtocol.handler = { _ in (401, Data(#"{"error":"Revoked"}"#.utf8)) }
        await store.refreshToday()
        XCTAssertFalse(store.isSignedIn); XCTAssertNil(vault.value); XCTAssertNil(store.day)
        XCTAssertTrue(store.messages.isEmpty)
    }

    func testQuickRepliesSendExactLabelAndRefreshAfterReply() async {
        var messages = [String](); var todayReads = 0
        FixtureProtocol.handler = { request in
            if request.url!.path == "/api/today" { todayReads += 1; return (200, self.dayJSON) }
            messages.append(try self.body(request)["message"] as! String)
            return (200, Data(#"{"reply":"Preview","approval":null,"quickReplies":["Log it","Cancel"]}"#.utf8))
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        await store.send("a banana"); await store.sendQuickReply("Log it")
        XCTAssertEqual(messages, ["a banana", "Log it"]); XCTAssertEqual(todayReads, 2)
    }

    func testSurfaceConfirmationSendsLogItOnceAndRefreshesToday() async {
        var sent = [String](); var reads = 0
        FixtureProtocol.handler = { request in
            if request.url!.path == "/api/today" { reads += 1; return (200, self.dayJSON) }
            let message = try self.body(request)["message"] as! String
            sent.append(message)
            return (200, Data(OfflineFixtureProtocol.cardTurn(message == "Log it" ? 1 : 0, labels: message == "Log it" ? [] : ["Log it", "Cancel"]).utf8))
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        await store.send("a banana")
        XCTAssertEqual(store.messages.last?.surfaces.count, 1)
        await store.sendQuickReply("Log it"); await store.sendQuickReply("Log it")
        XCTAssertEqual(sent, ["a banana", "Log it"])
        XCTAssertEqual(reads, 2)
        guard let card = store.messages.last?.surfaces.first, case .mealReceipt = card else { return XCTFail("Receipt must reach the message feed") }
    }

    func testScanOnceDigitsOnlyAnd404AsChat() async {
        var sent = [String]()
        FixtureProtocol.handler = { request in
            sent.append(try self.body(request)["message"] as! String)
            return (404, Data(#"{"error":"I couldn't find that barcode."}"#.utf8))
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        let event = UUID()
        store.acceptScan("00016000275287", eventID: event)
        store.acceptScan("00016000275287", eventID: event)
        store.acceptScan("barcode: 12345678", eventID: UUID())
        await store.drainScans()
        XCTAssertEqual(sent, ["00016000275287"])
        XCTAssertEqual(store.messages.last?.text, "I couldn't find that barcode.")
        XCTAssertEqual(store.messages.last?.role, .coach)
        XCTAssertNil(store.errorMessage)
    }

    func testScanQueuedWhileSendingIsNotDropped() async {
        var sent = [String]()
        FixtureProtocol.handler = { request in
            if request.url!.path == "/api/today" { return (200, self.dayJSON) }
            sent.append(try self.body(request)["message"] as! String)
            return (200, Data(#"{"reply":"OK","quickReplies":[]}"#.utf8))
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        store.isSending = true
        store.acceptScan("00016000275287", eventID: UUID())
        await store.drainScans(); XCTAssertTrue(sent.isEmpty)
        store.isSending = false
        await store.send("how much protein today")
        XCTAssertEqual(sent, ["how much protein today", "00016000275287"])
    }

    func testTimeoutRetryReusesExactTurnAndMessage() async {
        var bodies = [[String: Any]]()
        var paths = [String]()
        FixtureProtocol.handler = { request in
            if request.url!.path == "/api/today" { return (200, self.dayJSON) }
            paths.append(request.url!.path)
            bodies.append(try self.body(request))
            if bodies.count == 1 { throw URLError(.timedOut) }
            return (200, Data(#"{"reply":"Saved once","quickReplies":[]}"#.utf8))
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        await store.send("Log it")
        XCTAssertNotNil(store.retryTurn)
        let pendingID = store.retryTurn?.id
        await store.retryLastTurn()
        XCTAssertEqual(bodies.count, 2)
        XCTAssertEqual(paths, Array(repeating: "/api/agent-canvas/\(store.sessionID.uuidString.lowercased())/turn", count: 2))
        XCTAssertEqual(bodies[0]["turn_id"] as? String, pendingID?.uuidString.lowercased())
        XCTAssertEqual(bodies[0]["turn_id"] as? String, bodies[1]["turn_id"] as? String)
        XCTAssertEqual(bodies[0]["message"] as? String, bodies[1]["message"] as? String)
        XCTAssertNil(store.retryTurn)
    }

    func test409DoesNotOfferRetryOrAutomaticallyResend() async {
        var calls = 0
        FixtureProtocol.handler = { _ in calls += 1; return (409, Data(#"{"error":"busy"}"#.utf8)) }
        let store = AppStore(api: client(), vault: MemoryVault())
        await store.send("Log it"); await store.retryLastTurn()
        XCTAssertEqual(calls, 1); XCTAssertNil(store.retryTurn)
        XCTAssertEqual(store.messages.last?.text, "Still working on your last message")
    }

    func testRejectOversizedAndTooManyQuickReplies() async throws {
        for payload in [Data(#"{"reply":"OK","quickReplies":["1","2","3","4","5"]}"#.utf8), Data((#"{"reply":""# + String(repeating: "x", count: 48_000) + #"","quickReplies":[]}"#).utf8)] {
            FixtureProtocol.handler = { _ in (200, payload) }
            do { _ = try await client().turn(sessionID: UUID(), turnID: UUID(), message: "test"); XCTFail("Must reject unreadable envelope") }
            catch { XCTAssertTrue(error is PayloadError) }
        }
    }

    func testUserRequestedResendGetsNewTurnID() async {
        var ids = [String]()
        FixtureProtocol.handler = { request in
            if request.url!.path == "/api/today" { return (200, self.dayJSON) }
            ids.append(try self.body(request)["turn_id"] as! String)
            if ids.count == 1 { throw URLError(.networkConnectionLost) }
            return (200, Data(#"{"reply":"OK","quickReplies":[]}"#.utf8))
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        await store.send("a banana"); await store.resendAsNewTurn()
        XCTAssertEqual(ids.count, 2); XCTAssertNotEqual(ids.first, ids.last)
    }

    /// Repeat and save-preset send only the entry id (plus an empty body): the server owns the numbers.
    func testRepeatAndSaveSendNoNumbers() async throws {
        var calls = [(String, String, [String: Any])]()
        FixtureProtocol.handler = { request in
            let path = request.url!.path
            if request.httpMethod == "POST" { calls.append((request.httpMethod!, path, try self.body(request))) }
            if path.hasSuffix("/save-preset") { return (200, Data(#"{"presets":[{"name":"Eggs","emoji":"🍽️","calories":140,"protein":12,"carbs":1,"fat":10,"fiber":0,"meal":"Breakfast","sort_order":1}]}"#.utf8)) }
            return (200, self.dayJSON)
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        let entry = FoodEntry(id: "c1000000-0000-4000-8000-000000000001", name: "Eggs", meal: "Breakfast", calories: 140, protein: 12, carbs: 1, fat: 10, fiber: 0)
        let repeated = await store.repeatMeal(entry)
        XCTAssertFalse(store.isSavedMeal(entry))
        let saved = await store.saveMealAsPreset(entry)
        XCTAssertTrue(repeated); XCTAssertTrue(saved)
        XCTAssertEqual(calls.map { $0.1 }, ["/api/meal/c1000000-0000-4000-8000-000000000001/repeat", "/api/meal/c1000000-0000-4000-8000-000000000001/save-preset"])
        for call in calls { XCTAssertTrue(call.2.isEmpty, "no numbers or fields sent: \(call.2)") }
        XCTAssertTrue(store.isSavedMeal(entry))
    }

    func testEditAndRemoveSavedMealSendOnlyNamesAndChanges() async throws {
        var bodies = [(String, [String: Any])]()
        FixtureProtocol.handler = { request in
            let path = request.url!.path
            bodies.append((path, try self.body(request)))
            let name = path.hasSuffix("/edit") ? "Morning shake" : "Bowl"
            return (200, Data(#"{"presets":[{"name":"\#(name)","emoji":"🧋","calories":150,"protein":30,"carbs":3,"fat":2.5,"fiber":0,"meal":"Breakfast","sort_order":1}]}"#.utf8))
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        let edited = await store.editPreset(EditPresetBody(name: "Shake", newName: "Morning shake", emoji: "🧋", meal: nil))
        XCTAssertTrue(edited); XCTAssertEqual(store.presets.map(\.name), ["Morning shake"])
        let shake = Preset(name: "Morning shake", emoji: "🧋", calories: 150, protein: 30, carbs: 3, fat: 2.5, fiber: 0, meal: "Breakfast", sortOrder: 1, active: true)
        let removed = await store.removePreset(shake)
        XCTAssertTrue(removed); XCTAssertEqual(store.presets.map(\.name), ["Bowl"])
        XCTAssertEqual(bodies.map(\.0), ["/api/presets/edit", "/api/presets/remove"])
        XCTAssertEqual(Set(bodies[0].1.keys), ["name", "new_name", "emoji"])
        XCTAssertEqual(bodies[0].1["new_name"] as? String, "Morning shake")
        XCTAssertEqual(bodies[1].1 as NSDictionary, ["name": "Morning shake"] as NSDictionary)
    }

    func testSavePresetDeleteEachRefetchToday() async {
        var reads = 0
        FixtureProtocol.handler = { request in
            if request.url!.path == "/api/today" { reads += 1 }
            return (200, self.dayJSON)
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        let manual = await store.logMeal(LogMealBody(name: "Test", calories: 1, protein: 1, carbs: 1, fat: 1, fiber: 1, macroSource: "Label", meal: "Snack", day: nil))
        let preset = await store.logPreset(LogPresetBody(presetName: "Test", servings: 1, meal: "Snack", day: nil))
        let deletion = await store.deleteMeal("fixture-entry")
        XCTAssertTrue(manual); XCTAssertTrue(preset); XCTAssertTrue(deletion); XCTAssertEqual(reads, 3)
    }

    func testChatStartsEmptyAndSessionStaysStableAcrossTurns() async {
        var paths = [String](); var ids = [String]()
        FixtureProtocol.handler = { request in
            if request.url!.path == "/api/today" { return (200, self.dayJSON) }
            paths.append(request.url!.path); ids.append(try self.body(request)["turn_id"] as! String)
            return (200, Data(#"{"reply":"OK","quickReplies":[]}"#.utf8))
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        XCTAssertTrue(store.messages.isEmpty)
        await store.send("one"); await store.send("two")
        XCTAssertEqual(paths.first, paths.last); XCTAssertNotEqual(ids.first, ids.last)
        XCTAssertNotEqual(store.sessionID, AppStore(api: client(), vault: MemoryVault()).sessionID)
    }

    func test422And503RemainChatReplies() async {
        for status in [422, 503, 400, 500, 502] {
            FixtureProtocol.handler = { _ in (status, Data(#"{"error":"Nothing was saved."}"#.utf8)) }
            let store = AppStore(api: client(), vault: MemoryVault())
            await store.send("test")
            XCTAssertEqual(store.messages.last?.role, .coach)
            XCTAssertFalse(store.isSending)
            if status == 422 || status == 400 { XCTAssertEqual(store.messages.last?.text, "Nothing was saved.") }
            if status == 503 { XCTAssertTrue(store.messages.last?.text.contains("waking up") == true) }
        }
    }
}

final class MemoryJournal: ChatJournal {
    var stored: SavedChat?
    func load() -> SavedChat? { stored }
    func save(_ chat: SavedChat) { stored = chat }
    func clear() { stored = nil }
}

@MainActor
final class ChatMemoryTests: XCTestCase {
    let dayJSON = Data(#"{"date":"2026-11-24","day_label":"Tuesday","day_timing":{"time_zone":"America/New_York","rollover_hour":4,"effective_date":"2026-11-24"},"has_targets":false,"macros_complete":true,"macro_note":null,"totals":{"calories":0,"protein":0,"carbs":0,"fat":0,"fiber":0},"targets":{"calories":2000,"protein":150,"carbs":200,"fat":60,"fiber":25},"remaining":{"calories":2000,"protein":150,"carbs":200,"fat":60,"fiber":25},"meals":[]}"#.utf8)
    let noonNY = ISO8601DateFormatter().date(from: "2026-11-24T17:00:00Z")!

    func client() -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        return APIClient(baseURL: URL(string: "https://fixture.invalid")!, tokenProvider: { "not-a-credential" }, session: URLSession(configuration: config))
    }
    func store(_ journal: MemoryJournal, at date: Date) -> AppStore {
        let store = AppStore(api: client(), vault: MemoryVault(), journal: journal)
        store.now = { date }
        return store
    }
    func serve(_ reply: String = "OK") {
        FixtureProtocol.handler = { request in
            if request.url!.path == "/api/today" { return (200, self.dayJSON) }
            return (200, Data("{\"reply\":\"\(reply)\",\"quickReplies\":[]}".utf8))
        }
    }

    func testTodaysChatIsSavedAndComesBackWithTheSameSession() async {
        serve(); let journal = MemoryJournal()
        let first = store(journal, at: noonNY)
        first.restoreChat(); await first.send("two eggs")
        XCTAssertEqual(journal.stored?.day, "2026-11-24")
        XCTAssertEqual(journal.stored?.lines, [SavedChat.Line(fromUser: true, text: "two eggs"), SavedChat.Line(fromUser: false, text: "OK")])
        let reopened = store(journal, at: noonNY.addingTimeInterval(3600))
        reopened.restoreChat()
        XCTAssertEqual(reopened.messages.map(\.text), ["two eggs", "OK"])
        XCTAssertEqual(reopened.sessionID, first.sessionID)
        XCTAssertTrue(reopened.messages.allSatisfy { $0.quickReplies.isEmpty && $0.surfaces.isEmpty })
    }

    func testYesterdaysChatIsClearedOnOpen() {
        let journal = MemoryJournal(); let old = UUID()
        journal.stored = SavedChat(day: "2026-11-23", sessionID: old, lines: [SavedChat.Line(fromUser: true, text: "yesterday")])
        let store = store(journal, at: noonNY)
        store.restoreChat()
        XCTAssertTrue(store.messages.isEmpty); XCTAssertNil(journal.stored); XCTAssertNotEqual(store.sessionID, old)
    }

    func testChatBefore4amStillBelongsToYesterdayThenResetsAt4() async {
        serve(); let journal = MemoryJournal()
        let lateNight = ISO8601DateFormatter().date(from: "2026-11-25T08:30:00Z")!
        var clock = lateNight
        let store = AppStore(api: client(), vault: MemoryVault(), journal: journal)
        store.now = { clock }
        store.restoreChat(); await store.send("midnight snack")
        XCTAssertEqual(journal.stored?.day, "2026-11-24")
        let session = store.sessionID
        clock = ISO8601DateFormatter().date(from: "2026-11-25T09:05:00Z")!
        store.rollChatIfNewDay()
        XCTAssertTrue(store.messages.isEmpty); XCTAssertNil(journal.stored); XCTAssertNotEqual(store.sessionID, session)
        await store.send("breakfast")
        XCTAssertEqual(journal.stored?.day, "2026-11-25"); XCTAssertEqual(journal.stored?.lines.first?.text, "breakfast")
    }

    func testSignOutDeletesTheSavedChat() {
        let journal = MemoryJournal()
        journal.stored = SavedChat(day: "2026-11-24", sessionID: UUID(), lines: [SavedChat.Line(fromUser: true, text: "x")])
        let store = store(journal, at: noonNY)
        store.signOut()
        XCTAssertNil(journal.stored); XCTAssertTrue(store.messages.isEmpty)
    }

    func testSuggestionsLoadAndMakeButtonSendsOnlyTheEntryId() async throws {
        var posted: [(String, Bool)] = []
        FixtureProtocol.handler = { request in
            let path = request.url!.path
            if path == "/api/meal-suggestions" {
                return (200, Data(#"{"days":30,"suggestions":[{"entry_id":"c1000000-0000-4000-8000-000000000009","name":"Oats","meal":"Breakfast","times":3,"calories":320,"protein":20,"carbs":null,"fat":9,"fiber":4}]}"#.utf8))
            }
            posted.append((path, try ContractTests().body(request).isEmpty))
            return (200, Data(#"{"presets":[{"name":"Oats","emoji":"🍽️","calories":320,"protein":20,"carbs":0,"fat":9,"fiber":4,"meal":"Breakfast","sort_order":1}]}"#.utf8))
        }
        let store = store(MemoryJournal(), at: noonNY)
        await store.loadSuggestions()
        XCTAssertEqual(store.suggestions.map(\.name), ["Oats"]); XCTAssertNil(store.suggestions[0].carbs); XCTAssertEqual(store.suggestions[0].times, 3)
        let saved = await store.saveSuggestion(store.suggestions[0])
        XCTAssertTrue(saved); XCTAssertTrue(store.suggestions.isEmpty); XCTAssertEqual(store.presets.map(\.name), ["Oats"])
        XCTAssertEqual(posted.map(\.0), ["/api/meal/c1000000-0000-4000-8000-000000000009/save-preset"])
        XCTAssertEqual(posted.first?.1, true)
    }

    func testSuggestionsFailQuietly() async {
        FixtureProtocol.handler = { _ in (404, Data(#"{"error":"Not found."}"#.utf8)) }
        let store = store(MemoryJournal(), at: noonNY)
        await store.loadSuggestions()
        XCTAssertTrue(store.suggestions.isEmpty); XCTAssertNil(store.errorMessage)
    }
}

@MainActor
final class OnboardingTests: XCTestCase {
    let dayJSON = ChatMemoryTests().dayJSON
    func client() -> APIClient { ChatMemoryTests().client() }

    func testUSUnitsConvertAndRangeIsChecked() {
        let a = ProfileAnswers.fromUS(feet: 5, inches: 11, pounds: 180, age: 30, sex: .male, activity: .moderate, goal: .lose)
        XCTAssertEqual(a.heightCm, 180.3); XCTAssertEqual(a.weightKg, 81.6); XCTAssertTrue(a.isInRange)
        XCTAssertFalse(ProfileAnswers.fromUS(feet: 5, inches: 11, pounds: 180, age: 9, sex: .male, activity: .moderate, goal: .lose).isInRange)
    }

    func testNewAccountWithoutTargetsIsSentToSetupThenSaveSendsSnakeCaseAndClearsIt() async throws {
        var posted: [String: Any] = [:]; var todayReads = 0
        FixtureProtocol.handler = { request in
            let path = request.url!.path
            if path == "/api/today" { todayReads += 1; return (200, self.dayJSON) }
            if path == "/api/profile" && request.httpMethod == "GET" { return (200, Data(#"{"needs_setup":true,"profile":null,"targets":null}"#.utf8)) }
            if path == "/api/profile" {
                posted = try ContractTests().body(request)
                return (200, Data(#"{"needs_setup":false,"profile":{"height_cm":180.3,"weight_kg":81.6,"age":30,"sex":"male","activity":"very_active","goal":"lose"},"targets":{"calories":2260,"protein":160,"carbs":263,"fat":63,"fiber":32}}"#.utf8))
            }
            return (200, Data(#"{"presets":[]}"#.utf8))
        }
        let store = AppStore(api: client(), vault: MemoryVault(), journal: MemoryJournal())
        await store.checkSetup(); XCTAssertTrue(store.needsSetup)
        let answers = ProfileAnswers.fromUS(feet: 5, inches: 11, pounds: 180, age: 30, sex: .male, activity: .veryActive, goal: .lose)
        let ok = await store.saveProfile(answers)
        XCTAssertTrue(ok); XCTAssertFalse(store.needsSetup); XCTAssertEqual(todayReads, 1)
        XCTAssertEqual(Set(posted.keys), ["height_cm", "weight_kg", "age", "sex", "activity", "goal"])
        XCTAssertEqual(posted["activity"] as? String, "very_active"); XCTAssertEqual(posted["goal"] as? String, "lose")
    }

    func testAccountWithTargetsSkipsSetupAndAnErrorNeverTrapsTheUser() async {
        FixtureProtocol.handler = { _ in (200, Data(#"{"needs_setup":false,"profile":null,"targets":{"calories":2000,"protein":150,"carbs":200,"fat":60,"fiber":25}}"#.utf8)) }
        let store = AppStore(api: client(), vault: MemoryVault(), journal: MemoryJournal())
        await store.checkSetup(); XCTAssertFalse(store.needsSetup)
        FixtureProtocol.handler = { _ in (503, Data(#"{"error":"Setup is not available yet."}"#.utf8)) }
        store.needsSetup = true; await store.checkSetup(); XCTAssertFalse(store.needsSetup)
    }

    func testBadSaveKeepsSetupOpenWithTheServerMessage() async {
        FixtureProtocol.handler = { _ in (400, Data(#"{"error":"Height, weight, age, sex, activity and goal are all required and must be in range."}"#.utf8)) }
        let store = AppStore(api: client(), vault: MemoryVault(), journal: MemoryJournal()); store.needsSetup = true
        let ok = await store.saveProfile(ProfileAnswers.fromUS(feet: 5, inches: 11, pounds: 180, age: 30, sex: .male, activity: .moderate, goal: .maintain))
        XCTAssertFalse(ok); XCTAssertTrue(store.needsSetup); XCTAssertTrue(store.errorMessage?.contains("must be in range") == true)
    }
}

@MainActor
final class AccountSettingsTests: XCTestCase {
    func client() -> APIClient { ChatMemoryTests().client() }

    func testDeleteSendsExplicitConfirmThenSignsOutAndClearsEverything() async throws {
        var body: [String: Any] = [:]; var path = ""
        FixtureProtocol.handler = { request in
            path = request.url!.path; body = try ContractTests().body(request)
            return (200, Data(#"{"deleted":true}"#.utf8))
        }
        let vault = MemoryVault(); vault.value = "not-a-credential"
        let journal = MemoryJournal(); journal.stored = SavedChat(day: "2026-11-25", sessionID: UUID(), lines: [SavedChat.Line(fromUser: true, text: "x")])
        let store = AppStore(api: client(), vault: vault, journal: journal); store.isSignedIn = true
        let ok = await store.deleteAccount()
        XCTAssertTrue(ok); XCTAssertEqual(path, "/api/account/delete"); XCTAssertEqual(body["confirm"] as? String, "DELETE")
        XCTAssertFalse(store.isSignedIn); XCTAssertNil(vault.value); XCTAssertNil(journal.stored); XCTAssertNil(store.profile)
    }

    func testFailedDeleteKeepsTheUserSignedIn() async {
        FixtureProtocol.handler = { _ in (503, Data(#"{"error":"Account deletion is not available yet."}"#.utf8)) }
        let vault = MemoryVault(); vault.value = "not-a-credential"
        let store = AppStore(api: client(), vault: vault, journal: MemoryJournal()); store.isSignedIn = true
        let ok = await store.deleteAccount()
        XCTAssertFalse(ok); XCTAssertTrue(store.isSignedIn); XCTAssertEqual(vault.value, "not-a-credential"); XCTAssertNotNil(store.errorMessage)
    }

    func testSavedAnswersConvertBackToFeetInchesAndPounds() async {
        FixtureProtocol.handler = { _ in (200, Data(#"{"needs_setup":false,"profile":{"height_cm":180.3,"weight_kg":81.6,"age":30,"sex":"male","activity":"active","goal":"gain"},"targets":{"calories":3060,"protein":147,"carbs":420,"fat":85,"fiber":43}}"#.utf8)) }
        let store = AppStore(api: client(), vault: MemoryVault(), journal: MemoryJournal())
        await store.checkSetup()
        let p = try? XCTUnwrap(store.profile?.profile)
        XCTAssertEqual(p?.usHeight.feet, 5); XCTAssertEqual(p?.usHeight.inches, 11); XCTAssertEqual(p?.pounds, 180)
        XCTAssertEqual(store.profile?.targets?.calories, 3060); XCTAssertEqual(p?.activity, .active)
    }
}

final class MemoryVault: TokenVault {
    var value: String?
    func read() -> String? { value }
    func save(_ token: String) -> Bool { value = token; return true }
    func clear() { value = nil }
}


@MainActor
final class WorkoutTests: XCTestCase {
    let statsJSON = Data(#"{"today":{"date":"2026-12-08","entries":1,"exercises":[{"name":"Bench Press","sets":2,"weight":"185","reps":"8"}]},"week":{"week_start":"2026-12-07","week_label":"Dec 7 to Dec 13","days_logged":2,"total_sets":9,"total_volume":10450.5,"streak_weeks":3},"coverage":{"muscle_groups":{"Chest":1},"workout_types":{"Push":1},"untouched":["Legs"],"muscle_coverage_complete":true,"unclassified_days":[],"note":null},"prs":[{"exercise":"Bench Press","max_weight":205,"date":"2026-11-30"}],"plan":{"today":{"type":"Push","exercises":["Bench Press","Overhead Press"],"done":false},"next":[{"type":"Pull","exercises":["Deadlift"]}]}}"#.utf8)
    let dayJSON = Data(#"{"date":"2026-12-08","day_label":"Tuesday","workouts":[{"id":"0b8f8f7e-1b2c-4d3e-8f9a-000000000001","exercise":"Bench Press","workout_type":["Push"],"muscle_group":["Chest"],"sets":[{"weight":185,"reps":8},{"weight":185,"reps":8}],"date":"2026-12-08","created_time":"2026-12-08T18:00:00.000Z"}]}"#.utf8)
    let historyJSON = Data(#"{"workouts":[{"id":"0b8f8f7e-1b2c-4d3e-8f9a-000000000001","exercise":"Bench Press","workout_type":["Push"],"muscle_group":["Chest"],"sets":[{"weight":185,"reps":8}],"date":"2026-12-08","created_time":"2026-12-08T18:00:00.000Z"},{"id":"0b8f8f7e-1b2c-4d3e-8f9a-000000000002","exercise":"Deadlift","workout_type":["Pull"],"muscle_group":["Back"],"sets":[{"weight":315,"reps":3}],"date":"2026-12-05","created_time":"2026-12-05T18:00:00.000Z"},{"id":"0b8f8f7e-1b2c-4d3e-8f9a-000000000003","exercise":"Pull-up","workout_type":["Pull"],"muscle_group":["Back"],"sets":[{"weight":0,"reps":10}],"date":"2026-12-05","created_time":"2026-12-05T18:10:00.000Z"}]}"#.utf8)
    let entryJSON = Data(#"{"id":"0b8f8f7e-1b2c-4d3e-8f9a-000000000009","exercise":"Overhead Press","workout_type":["Push"],"muscle_group":["Shoulders"],"sets":[{"weight":95,"reps":8}],"date":"2026-12-08","created_time":"2026-12-08T19:00:00.000Z"}"#.utf8)

    func client() -> APIClient {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [FixtureProtocol.self]
        return APIClient(baseURL: URL(string: "https://fixture.invalid")!, tokenProvider: { "not-a-credential" }, session: URLSession(configuration: config))
    }

    func body(_ request: URLRequest) throws -> [String: Any] {
        var data = request.httpBody ?? Data()
        if data.isEmpty, let stream = request.httpBodyStream {
            stream.open(); defer { stream.close() }
            var buffer = [UInt8](repeating: 0, count: 1024)
            while stream.hasBytesAvailable { let count = stream.read(&buffer, maxLength: buffer.count); if count <= 0 { break }; data.append(contentsOf: buffer.prefix(count)) }
        }
        return try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [String: Any])
    }

    func route(_ request: URLRequest) -> (Int, Data) {
        let path = request.url!.path
        switch path {
        case "/api/workout-stats": return (200, statsJSON)
        case "/api/workouts/history": return (200, historyJSON)
        case "/api/workouts/2026-12-08": return (200, dayJSON)
        case "/api/workout": return (200, entryJSON)
        case "/api/exercises": return (200, Data(#"{"exercises":[{"name":"Overhead Press","workout_type":["Push"],"muscle_group":["Shoulders"],"equipment":"Barbell","difficulty":null,"swaps":[]}]}"#.utf8))
        case "/api/workouts/last": return (200, Data(#"{"exercise":"Overhead Press","sets":[{"weight":95,"reps":8},{"weight":95,"reps":6}],"date":"2026-12-01","workout_type":["Push"]}"#.utf8))
        default:
            if path.hasPrefix("/api/workout/") { return (200, Data(#"{"deleted":"0b8f8f7e-1b2c-4d3e-8f9a-000000000001"}"#.utf8)) }
            return (404, Data(#"{"error":"Not found."}"#.utf8))
        }
    }

    func testLoadReadsStatsThenThatDayAndHistory() async {
        var paths = [String]()
        FixtureProtocol.handler = { request in
            XCTAssertEqual(request.httpMethod, "GET")
            XCTAssertEqual(request.value(forHTTPHeaderField: "Authorization"), "Bearer not-a-credential")
            paths.append(request.url!.path + (request.url!.query.map { "?" + $0 } ?? ""))
            return self.route(request)
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        await store.loadWorkouts()
        XCTAssertNil(store.workoutError)
        XCTAssertEqual(paths.first, "/api/workout-stats")
        XCTAssertEqual(Set(paths.dropFirst()), ["/api/workouts/2026-12-08", "/api/workouts/history?limit=200"])
        XCTAssertEqual(store.workoutStats?.plan.today.type, "Push")
        XCTAssertEqual(store.workoutStats?.plan.today.done, false)
        XCTAssertEqual(store.workoutStats?.week.totalVolume, 10450.5)
        XCTAssertEqual(store.workoutDay?.workouts.first?.sets, [WorkoutSet(weight: 185, reps: 8), WorkoutSet(weight: 185, reps: 8)])
        XCTAssertEqual(store.workoutHistory.count, 3)
        XCTAssertEqual(store.workoutDate, "2026-12-08")
    }

    func testLogSendsTheLiveRouteShapeThenReloads() async throws {
        var posted: [String: Any]?
        var reads = 0
        FixtureProtocol.handler = { request in
            if request.url!.path == "/api/workout" {
                XCTAssertEqual(request.httpMethod, "POST")
                posted = try self.body(request)
            }
            if request.url!.path == "/api/workout-stats" { reads += 1 }
            return self.route(request)
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        var draft = WorkoutDraft()
        draft.exercise = "  Overhead Press "; draft.workoutType = "Push"
        draft.rows = [.init(weight: "95", reps: "8"), .init(weight: "", reps: ""), .init(weight: "", reps: "12")]
        let body = try XCTUnwrap(draft.body(date: "2026-12-08"))
        let saved = await store.logWorkout(body)
        XCTAssertTrue(saved)
        let json = try XCTUnwrap(posted)
        XCTAssertEqual(Set(json.keys), ["exercise", "sets", "workout_type", "date"])
        XCTAssertEqual(json["exercise"] as? String, "Overhead Press")
        XCTAssertEqual(json["workout_type"] as? String, "Push")
        XCTAssertEqual(json["date"] as? String, "2026-12-08")
        let sets = try XCTUnwrap(json["sets"] as? [[String: Any]])
        XCTAssertEqual(sets.count, 2)
        XCTAssertEqual(sets[0]["weight"] as? Double, 95); XCTAssertEqual(sets[0]["reps"] as? Int, 8)
        XCTAssertEqual(sets[1]["weight"] as? Double, 0); XCTAssertEqual(sets[1]["reps"] as? Int, 12)
        XCTAssertEqual(reads, 1)
    }

    func testDeleteUsesTheEntryIdAndReloads() async {
        var deleted: String?
        FixtureProtocol.handler = { request in
            if request.httpMethod == "DELETE" { deleted = request.url!.path }
            return self.route(request)
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        let ok = await store.deleteWorkout("0b8f8f7e-1b2c-4d3e-8f9a-000000000001")
        XCTAssertTrue(ok)
        XCTAssertEqual(deleted, "/api/workout/0b8f8f7e-1b2c-4d3e-8f9a-000000000001")
        XCTAssertNotNil(store.workoutStats)
    }

    func testLastSetsEncodesTheExerciseAndCopiesIntoRows() async throws {
        var query: String?
        FixtureProtocol.handler = { request in
            if request.url!.path == "/api/workouts/last" { query = request.url!.query }
            return self.route(request)
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        let fetched = await store.lastSets(for: "Overhead Press")
        let last = try XCTUnwrap(fetched)
        XCTAssertEqual(query, "exercise=Overhead%20Press")
        var draft = WorkoutDraft()
        draft.copy(last)
        XCTAssertEqual(draft.rows.map(\.weight), ["95", "95"])
        XCTAssertEqual(draft.rows.map(\.reps), ["8", "6"])
        await store.loadExercises()
        XCTAssertEqual(store.exercises.first?.name, "Overhead Press")
    }

    func testServerRejectionShowsItsMessageAndKeepsNothing() async {
        FixtureProtocol.handler = { request in
            if request.url!.path == "/api/workout" { return (400, Data(#"{"error":"Choose a standard workout type or an assigned plan day"}"#.utf8)) }
            return self.route(request)
        }
        let store = AppStore(api: client(), vault: MemoryVault())
        let ok = await store.logWorkout(LogWorkoutBody(exercise: "Curl", sets: [WorkoutSet(weight: 30, reps: 10)], workoutType: "Arms", date: nil))
        XCTAssertFalse(ok)
        XCTAssertEqual(store.workoutError, "Choose a standard workout type or an assigned plan day")
        XCTAssertNil(store.workoutStats)
        XCTAssertFalse(store.isMutating)
    }

    func test401SignsOut() async {
        FixtureProtocol.handler = { _ in (401, Data(#"{"error":"Unauthorized"}"#.utf8)) }
        let vault = MemoryVault(); _ = vault.save("token")
        let store = AppStore(api: client(), vault: vault)
        store.isSignedIn = true
        await store.loadWorkouts()
        XCTAssertFalse(store.isSignedIn)
        XCTAssertNil(vault.read())
    }

    func testDraftValidationMatchesServerLimits() {
        var draft = WorkoutDraft()
        XCTAssertEqual(draft.problem, .noExercise)
        draft.exercise = "Squat"
        XCTAssertEqual(draft.problem, .noType)
        draft.workoutType = "Legs"
        XCTAssertEqual(draft.problem, .noSets)
        draft.rows = [.init(weight: "225", reps: "")]
        XCTAssertEqual(draft.problem, .missingReps(1))
        draft.rows = [.init(weight: "225", reps: "5.5")]
        XCTAssertEqual(draft.problem, .badReps(1))
        draft.rows = [.init(weight: "225", reps: "301")]
        XCTAssertEqual(draft.problem, .badReps(1))
        draft.rows = [.init(weight: "2001", reps: "5")]
        XCTAssertEqual(draft.problem, .badWeight(1))
        draft.rows = [.init(weight: "-5", reps: "5")]
        XCTAssertEqual(draft.problem, .badWeight(1))
        draft.rows = [.init(weight: "22,5", reps: "5")]
        XCTAssertNil(draft.problem)
        XCTAssertEqual(draft.body(date: nil)?.sets, [WorkoutSet(weight: 22.5, reps: 5)])
        for _ in 0..<6 { draft.addSet() }
        XCTAssertEqual(draft.rows.count, WorkoutDraft.maxSets)
        XCTAssertFalse(draft.canAddSet)
        XCTAssertEqual(draft.rows.last?.weight, "22,5")
    }

    func testTypeChoicesPutThePlanFirstWithoutDuplicates() {
        XCTAssertEqual(WorkoutDraft.types(planToday: "Upper A", planNext: ["Lower A", "push"]),
                       ["Upper A", "Lower A", "push", "Pull", "Legs", "Abs", "Cardio", "Full Body"])
        XCTAssertEqual(WorkoutDraft.types(planToday: "Unplanned", planNext: []), WorkoutDraft.standardTypes)
        var draft = WorkoutDraft()
        draft.choose(KnownExercise(name: "Deadlift", workoutType: ["pull"]), allowed: WorkoutDraft.standardTypes)
        XCTAssertEqual(draft.exercise, "Deadlift")
        XCTAssertEqual(draft.workoutType, "Pull")
    }

    func testHistoryGroupsByDayNewestFirstAndSkipsToday() throws {
        let entries = try JSONDecoder.snake.decode(WorkoutHistoryPayload.self, from: historyJSON).workouts
        let days = WorkoutHistoryGroups.days(entries, excluding: "2026-12-08")
        XCTAssertEqual(days.map(\.date), ["2026-12-05"])
        XCTAssertEqual(days.first?.entries.map(\.exercise), ["Deadlift", "Pull-up"])
        XCTAssertEqual(days.first?.types, ["Pull"])
    }

    func testFormatting() {
        XCTAssertEqual(WorkoutFormat.sets([WorkoutSet(weight: 185, reps: 8), WorkoutSet(weight: 0, reps: 10)]), "185 × 8 · 10 reps")
        XCTAssertEqual(WorkoutFormat.sets([]), "Rest")
        XCTAssertEqual(WorkoutFormat.weight(22.5), "22.5")
        XCTAssertEqual(WorkoutFormat.volume(10450.5), "10.5K")
        XCTAssertEqual(WorkoutFormat.volume(4255), "4255")
        XCTAssertEqual(WorkoutFormat.day("2026-12-08"), "Tue, Dec 8")
        XCTAssertEqual(WorkoutFormat.day("not a date"), "not a date")
    }
}

extension JSONDecoder {
    static var snake: JSONDecoder { let decoder = JSONDecoder(); decoder.keyDecodingStrategy = .convertFromSnakeCase; return decoder }
}
