import Foundation
import CFNetwork
import SQLite3
import SwiftUI

func check(_ ok: Bool, _ name: String, line: UInt = #line) {
    guard ok else { fatalError("Test failed at \(line) • \(name)") }
    print("OK",name)
}
func call(_ time: Date, _ n: Int, name: String = "Gemini 4 Hydrogen (High)") -> Call {
    Call(id:String(n),source:"SecretChild",agent:"SecretAgent",time:time,model:name,tokens:Tokens(input:n,read:20,write:0,output:12,thinking:10))
}
func sample(_ calls: [Call]) -> Snapshot {
    Snapshot(conversations:[Conversation(id:"secretID",title:"=secret title",modified:Date(),turns:[],calls:calls,notes:[])])
}
func unpack(_ bytes: [UInt8]) throws -> Fields { try Fields(Data(bytes),keeping:[1,2]) }
func vi(_ value: Int) -> [UInt8] {
    var v = value
    var a: [UInt8] = []
    while v > 127 { a.append(UInt8(v % 128) | 128); v >>= 7 }
    return a + [UInt8(v)]
}
func bytes(_ field: Int,_ value: [UInt8]) -> [UInt8] { vi(field*8+2) + vi(value.count) + value }
func hex(_ values: [UInt8]) -> String { values.map { String(format:"%02x",$0) }.joined() }

@main struct Tests {
    @MainActor static func main() async throws {
        var calendar = Calendar(identifier:.gregorian)
        calendar.timeZone = TimeZone(identifier:"Asia/Shanghai")!
        let midnight = calendar.startOfDay(for:Date()).addingTimeInterval(-86400)
        let time = midnight.addingTimeInterval(3 * 3600)
        let snapshot = sample([call(midnight.addingTimeInterval(-1),1),call(midnight,2),call(time,3),call(time.addingTimeInterval(1),4)])
        var prefs = Preferences()
        let normal = Report(snapshot,prefs:prefs,now:time,scope:.today,calendar:calendar)
        check(normal.today.count == 2 && normal.all.count == 3 && normal.rows.first?.amount.count == 2,"midnight inclusive + no future calls")
        check(normal.cycle == nil,"no invented reset time")
        check(normal.today.tokens.output == 24 && normal.today.tokens.thinking == 20,"reasoning not double counted")
        check(abs(normal.today.usd - (5*1.5 + 40*0.075 + 24*7.5)/1e6) < 1e-12,"cached and uncached prices")
        let missingPrice = Report(sample([call(midnight,22,name:"unpriced")]),prefs:prefs,now:time,scope:.all)
        check(!missingPrice.all.hasPrice && missingPrice.all.missing == 1,"unrecognized models excluded")
        check(Rate.key("Gemini Carbon (High)") == "Gemini 4 Carbon" && Rate.key("Gemini Argon (Medium)") == "Gemini 4 Argon","carbon and argon alias mapping")
        check(Rate.forCall(call(Date(timeIntervalSince1970: 1_798_000_000), 1, name: "Gemini Carbon (High)"), overrides: [:]) == Rate(4, 0.2, 20),"carbon rate after price change")
        check(Rate.forCall(call(Date(timeIntervalSince1970: 1_795_000_000), 1, name: "Gemini Argon (High)"), overrides: [:]) == Rate(2, 0.1, 10),"argon rate before price change")
        let csv = CSV.make(normal.rows,prefs:prefs)
        check(csv.contains("'=secret title") && csv.contains("0.0001905000"),"CSV escaping and precision")
        let json = """
        {"groups":[{"buckets":[{"id":"gemini-weekly","window":"weekly","reset_time":"2026-12-27T00:00:00.000Z","remaining_fraction":0.75},
        {"id":"gemini-5h","reset_time":"2026-12-21T04:00:00Z"},{"id":"3p-5h","reset_time":"2026-12-21T01:00:00Z"},{"id":"3p-weekly"}]}]}
        """
        let iso = ISO8601DateFormatter()
        let reference = iso.date(from:"2026-12-21T00:00:00Z")!
        prefs.limits = try QuotaClient.parse(Data(json.utf8),now:reference)
        check(prefs.limits.count == 3 && prefs.start(at:reference) == reference.addingTimeInterval(-86400),"weekly reset from official JSON fixture")
        prefs.kind = .five
        check(prefs.start(at:reference) == reference.addingTimeInterval(-3600),"five hour reset")
        prefs.group = .third
        check(prefs.start(at:reference) == reference.addingTimeInterval(-14400),"separate model groups")
        check(prefs.start(at:reference.addingTimeInterval(3600)) == nil,"expired official data ignored")
        prefs.manual = time
        let after = Report(snapshot,prefs:prefs,now:time,scope:.fiveHour,calendar:calendar)
        check(after.cycle?.count == 1 && after.rows.first?.amount.tokens.input == 3,"manual reset inclusive")
        prefs.setManualStart(midnight, for: .week)
        prefs.setManualStart(time, for: .five)
        let dualReport = Report(snapshot,prefs:prefs,now:time,scope:.weekly,calendar:calendar)
        check(dualReport.weekly?.count == 2 && dualReport.fiveHour?.count == 1 && dualReport.today.count == 2,"separate weekly and 5h windows")
        let legacyManualJSON = #"{"cny":true,"exchange":7,"kind":"5h","group":"gemini","manual":1000}"#
        let migratedPrefs = try JSONDecoder().decode(Preferences.self, from: Data(legacyManualJSON.utf8))
        check(migratedPrefs.manualFiveHour == Date(timeIntervalSinceReferenceDate: 1000) && migratedPrefs.manualWeekly == nil,"legacy manual migrates by kind")
        check(AccountReader.parseAuthStatus(Data(#"{"email":"alice@example.com","name":"Alice","apiKey":"secret-key"}"#.utf8)) == "alice@example.com","parse auth status prefers email and ignores key")
        check(AccountReader.parseAuthStatus(Data(#"{"email":"  ","name":"Bob"}"#.utf8)) == "Bob","parse auth status falls back to name")
        check(AccountReader.parseAuthStatus(Data("not json".utf8)) == nil,"parse auth status rejects invalid json")
        check(AccountReader.parseAppStorage(Data(#"{"agy.onboarding.lastLoginUsername":"live@example.com"}"#.utf8)) == "live@example.com","parse live app_storage username")
        check(AccountReader.parseAppStorage(Data(#"{"agy.onboarding.lastLoginUsername":"  "}"#.utf8)) == nil && AccountReader.parseAppStorage(Data("{}".utf8)) == nil,"parse app_storage rejects empty or missing")
        let mockHome = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-hook-test-" + UUID().uuidString)
        let mockConfig = mockHome.appendingPathComponent(".gemini/config")
        let mockStorageDir = mockHome.appendingPathComponent("Library/Application Support/Antigravity")
        try FileManager.default.createDirectory(at: mockConfig, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: mockStorageDir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: mockHome) }
        let existingHooks = Data(#"{"other-hook":{"enabled":true,"PreToolUse":[]}}"#.utf8)
        try existingHooks.write(to: AccountHook.hooksJSONURL(home: mockHome))
        try AccountHook.install(home: mockHome)
        check(AccountHook.isInstalled(home: mockHome),"hook installed and detected")
        let mergedHooks = try JSONSerialization.jsonObject(with: Data(contentsOf: AccountHook.hooksJSONURL(home: mockHome))) as! [String: Any]
        check(mergedHooks["other-hook"] != nil && mergedHooks[AccountHook.hookName] != nil,"hook install preserves existing hooks")
        try Data(#"{"agy.onboarding.lastLoginUsername":"hooked@example.com"}"#.utf8).write(to: mockStorageDir.appendingPathComponent("app_storage.json"))
        let hookProc = Process(), inPipe = Pipe(), outPipe = Pipe()
        hookProc.executableURL = URL(fileURLWithPath: "/bin/sh")
        hookProc.arguments = [AccountHook.scriptURL(home: mockHome).path]
        hookProc.environment = ["HOME": mockHome.path, "PATH": "/usr/bin:/bin"]
        hookProc.standardInput = inPipe
        hookProc.standardOutput = outPipe
        hookProc.standardError = FileHandle.nullDevice
        try hookProc.run()
        inPipe.fileHandleForWriting.write(Data(#"{"conversationId":"conv-xyz","initialNumSteps":12,"invocationNum":0}"#.utf8))
        try inPipe.fileHandleForWriting.close()
        let hookOut = outPipe.fileHandleForReading.readDataToEndOfFile()
        hookProc.waitUntilExit()
        check(hookProc.terminationStatus == 0 && String(decoding: hookOut, as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines) == "{}","hook script exits 0 with empty JSON")
        let loggedEvents = AccountEventIndex.load(from: AccountHook.eventsURL(home: mockHome))
        check(loggedEvents.accounts == ["hooked@example.com"],"hook script writes event JSONL")
        let matchedHookCall = Call(id:"conv-xyz/14",source:"conv-xyz",agent:"主对话",time:Date().addingTimeInterval(10),model:"Gemini 4 Hydrogen",tokens:Tokens(input:1))
        check(loggedEvents.account(for: matchedHookCall, conversationID: "conv-xyz") == "hooked@example.com","logged hook event matches call")
        try AccountHook.uninstall(home: mockHome)
        check(!AccountHook.isInstalled(home: mockHome),"hook uninstall removes script and entry")
        let afterUninstall = try JSONSerialization.jsonObject(with: Data(contentsOf: AccountHook.hooksJSONURL(home: mockHome))) as! [String: Any]
        check(afterUninstall["other-hook"] != nil && afterUninstall[AccountHook.hookName] == nil,"hook uninstall preserves existing hooks")
        let baseTS = Int64(time.timeIntervalSince1970)
        let evIndex = AccountEventIndex(events: [
            AccountEvent(ts: baseTS, conversationId: "parent", stepFrom: 0, account: "a@example.com"),
            AccountEvent(ts: baseTS + 120, conversationId: "parent", stepFrom: 10, account: "b@example.com")
        ])
        let earlyCall = Call(id:"parent/2",source:"parent",agent:"主对话",time:Date(timeIntervalSince1970: Double(baseTS - 60)),model:"m",tokens:Tokens(input:1))
        let midA = Call(id:"parent/5",source:"parent",agent:"主对话",time:Date(timeIntervalSince1970: Double(baseTS + 10)),model:"m",tokens:Tokens(input:1))
        let midB = Call(id:"parent/12",source:"parent",agent:"主对话",time:Date(timeIntervalSince1970: Double(baseTS + 130)),model:"m",tokens:Tokens(input:1))
        let subSafe = Call(id:"sub1/0",source:"sub1",agent:"子任务",time:Date(timeIntervalSince1970: Double(baseTS + 30)),model:"m",tokens:Tokens(input:1))
        let subAmbiguous = Call(id:"sub2/0",source:"sub2",agent:"子任务",time:Date(timeIntervalSince1970: Double(baseTS + 150)),model:"m",tokens:Tokens(input:1))
        let subNoParentEvent = Call(id:"sub3/0",source:"sub3",agent:"子任务",time:Date(timeIntervalSince1970: Double(baseTS - 10)),model:"m",tokens:Tokens(input:1))
        check(evIndex.account(for: earlyCall, conversationID: "parent") == nil,"calls before first hook event stay unassigned")
        check(evIndex.account(for: midA, conversationID: "parent") == "a@example.com" && evIndex.account(for: midB, conversationID: "parent") == "b@example.com","mid-conversation account switch attributed accurately")
        check(evIndex.account(for: subSafe, conversationID: "parent") == "a@example.com","subagent fallback safe when no switch occurred")
        let evIndexSwitch = AccountEventIndex(events: [
            AccountEvent(ts: baseTS, conversationId: "parent", stepFrom: 0, account: "a@example.com"),
            AccountEvent(ts: baseTS + 20, conversationId: "other-conv", stepFrom: 0, account: "b@example.com")
        ])
        let subCrossed = Call(id:"sub4/0",source:"sub4",agent:"子任务",time:Date(timeIntervalSince1970: Double(baseTS + 40)),model:"m",tokens:Tokens(input:1))
        check(evIndexSwitch.account(for: subCrossed, conversationID: "parent") == nil,"subagent fallback refuses when another account switched in between")
        check(evIndex.account(for: subAmbiguous, conversationID: "parent") == "b@example.com" && evIndex.account(for: subNoParentEvent, conversationID: "parent") == nil,"subagent fallback checks timing window")
        let convA = Conversation(id:"convA",title:"Chat A",modified:time,turns:[],calls:[call(midnight,10),call(time,20)],notes:[])
        let convB = Conversation(id:"convB",title:"Chat B",modified:time,turns:[],calls:[call(time,30)],notes:[])
        let multiSnap = Snapshot(conversations:[convA,convB])
        var accPrefs = prefs
        accPrefs.callAccounts = ["10":"a@example.com","20":"b@example.com"]
        let filterA = Report(multiSnap,prefs:accPrefs,now:time,scope:.all,accountFilter:.account("a@example.com"),calendar:calendar)
        let filterB = Report(multiSnap,prefs:accPrefs,now:time,scope:.all,accountFilter:.account("b@example.com"),calendar:calendar)
        let filterNone = Report(multiSnap,prefs:accPrefs,now:time,scope:.all,accountFilter:.unassigned,calendar:calendar)
        check(filterA.all.count == 1 && filterA.rows.count == 1 && filterB.all.count == 1 && filterNone.all.count == 1 && filterNone.rows.first?.id == "convB","account filter splits calls accurately")
        accPrefs.manualAccounts = ["convA":"override@example.com"]
        let filterOverride = Report(multiSnap,prefs:accPrefs,now:time,scope:.all,accountFilter:.account("override@example.com"),calendar:calendar)
        check(filterOverride.all.count == 2 && filterOverride.rows.count == 1,"manual account overrides auto attribution")
        let suiteName = "local.test." + UUID().uuidString
        let testDefaults = UserDefaults(suiteName:suiteName)!
        prefs.proxyMode = .manual
        prefs.proxyPort = 7890
        prefs.autoCheckUpdates = false
        prefs.save(testDefaults)
        let loaded = Preferences.load(testDefaults)
        check(loaded.manual == time && loaded.limits == prefs.limits && loaded.proxyMode == .manual && loaded.proxyPort == 7890 && !loaded.autoCheckUpdates,"saved settings round trip")
        let legacyJSON = #"{"cny":false,"exchange":7.2,"kind":"5h","group":"3p","rates":{},"limits":{},"automatic":false}"#
        let legacyPrefs = try JSONDecoder().decode(Preferences.self, from: Data(legacyJSON.utf8))
        check(!legacyPrefs.cny && legacyPrefs.exchange == 7.2 && legacyPrefs.proxyMode == .system && legacyPrefs.proxyPort == nil && legacyPrefs.autoCheckUpdates,"legacy settings decode with default proxy and auto-update")
        testDefaults.removePersistentDomain(forName:suiteName)
        check(AppVersion("v1.2") > AppVersion("1.1") && AppVersion("1.10") > AppVersion("1.2") && AppVersion("1.1.1") > AppVersion("1.1") && AppVersion("v1.2.0") == AppVersion("1.2"),"version comparison")
        check((try Updater.proxyDictionary(mode:.system,port:7890)) == nil,"system proxy leaves dictionary nil")
        let manualProxy = try Updater.proxyDictionary(mode:.manual,port:7897)
        check(manualProxy?[kCFNetworkProxiesHTTPProxy as String] as? String == "127.0.0.1" && manualProxy?[kCFNetworkProxiesHTTPPort as String] as? Int == 7897,"manual proxy uses localhost port")
        var caughtBadPort = false
        do { _ = try Updater.proxyDictionary(mode:.manual,port:0) } catch UpdateError.invalidPort { caughtBadPort = true }
        check(caughtBadPort,"invalid proxy port rejected")
        let releaseJSON = """
        {"tag_name":"v1.3","html_url":"https://github.com/233336666gh/antigravity-ledger/releases/tag/v1.3","body":"Bug fixes","assets":[{"name":"Antigravity-Ledger-Mac.zip","browser_download_url":"https://example.com/full.zip","size":1024},{"name":"Antigravity-Ledger-Update-Mac.zip","browser_download_url":"https://example.com/slim.zip","size":256}]}
        """
        let slimInfo = try Updater.parseRelease(Data(releaseJSON.utf8), preferSlim: true)
        let fullInfo = try Updater.parseRelease(Data(releaseJSON.utf8), preferSlim: false)
        check(slimInfo.version == "1.3" && slimInfo.isReleaseAsset && slimInfo.assetName == "Antigravity-Ledger-Update-Mac.zip" && Updater.isNewer(remote:slimInfo,current:"1.2",currentBuild:"4"),"parse release prefers slim asset when agy bundled")
        check(fullInfo.assetName == "Antigravity-Ledger-Mac.zip","parse release prefers full asset when agy missing")
        check(Updater.parseTagFromRedirectURL(URL(string:"https://github.com/233336666gh/antigravity-ledger/releases/tag/v1.4")!) == "v1.4","parse tag from release redirect URL")
        check(Updater.parseTagFromRedirectURL(URL(string:"https://github.com/233336666gh/antigravity-ledger/releases")!) == nil,"reject non-tag redirect URL")
        let updRoot = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-upd-test-" + UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: updRoot) }
        func makeMockApp(at url: URL, version: String, bundleID: String, withAgy: Bool, shareURL: String?) throws {
            let fm = FileManager.default
            try fm.createDirectory(at: url.appendingPathComponent("Contents/MacOS"), withIntermediateDirectories: true)
            let exe = url.appendingPathComponent("Contents/MacOS/Ledger")
            try "#!/bin/sh\necho \(version)\n".write(to: exe, atomically: true, encoding: .utf8)
            try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: exe.path)
            var plist: [String: Any] = [
                "CFBundleIdentifier": bundleID,
                "CFBundleExecutable": "Ledger",
                "CFBundlePackageType": "APPL",
                "CFBundleShortVersionString": version,
                "CFBundleVersion": version
            ]
            if let shareURL { plist["LedgerDefaultShareURL"] = shareURL }
            let pData = try PropertyListSerialization.data(fromPropertyList: plist, format: .xml, options: 0)
            try pData.write(to: url.appendingPathComponent("Contents/Info.plist"))
            if withAgy {
                try fm.createDirectory(at: url.appendingPathComponent("Contents/Helpers"), withIntermediateDirectories: true)
                let agy = url.appendingPathComponent("Contents/Helpers/agy")
                try "#!/bin/sh\nexit 0\n".write(to: agy, atomically: true, encoding: .utf8)
                try fm.setAttributes([.posixPermissions: 0o755], ofItemAtPath: agy.path)
                let signAgy = Process()
                signAgy.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
                signAgy.arguments = ["--force", "--sign", "-", agy.path]
                try signAgy.run(); signAgy.waitUntilExit()
                precondition(signAgy.terminationStatus == 0)
            }
            let sign = Process()
            sign.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
            sign.arguments = ["--force", "--sign", "-", url.path]
            try sign.run(); sign.waitUntilExit()
            precondition(sign.terminationStatus == 0)
        }
        let currentMockApp = updRoot.appendingPathComponent("Target.app")
        try makeMockApp(at: currentMockApp, version: "1.3", bundleID: "local.test.ledger", withAgy: true, shareURL: "https://example.com/invite")
        let newSlimApp = updRoot.appendingPathComponent("pack/Antigravity 账本.app")
        try makeMockApp(at: newSlimApp, version: "1.4", bundleID: "local.test.ledger", withAgy: false, shareURL: nil)
        let slimZip = updRoot.appendingPathComponent("slim-update.zip")
        let zipProc = Process()
        zipProc.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        zipProc.arguments = ["-c", "-k", "--norsrc", "--noextattr", "--keepParent", newSlimApp.path, slimZip.path]
        try zipProc.run(); zipProc.waitUntilExit()
        precondition(zipProc.terminationStatus == 0)
        let stageResult = await Updater.stageUpdateArchive(slimZip, currentAppURL: currentMockApp, expectedBundleID: "local.test.ledger")
        guard case .success(let stagedPair) = stageResult else { fatalError("Expected stage success, got \(stageResult)") }
        defer { try? FileManager.default.removeItem(at: stagedPair.stagingDir) }
        check(FileManager.default.isExecutableFile(atPath: stagedPair.stagedApp.appendingPathComponent("Contents/Helpers/agy").path),"staging carries over bundled agy")
        let stagedPlistData = try Data(contentsOf: stagedPair.stagedApp.appendingPathComponent("Contents/Info.plist"))
        let stagedPlist = try PropertyListSerialization.propertyList(from: stagedPlistData, options: [], format: nil) as! [String: Any]
        check(stagedPlist["LedgerDefaultShareURL"] as? String == "https://example.com/invite" && stagedPlist["CFBundleShortVersionString"] as? String == "1.4","staging preserves private share invite URL")
        let badIDResult = await Updater.stageUpdateArchive(slimZip, currentAppURL: currentMockApp, expectedBundleID: "com.evil.other")
        if case .failure(.invalidPackage) = badIDResult { check(true,"staging rejects mismatched bundle identifier") }
        else { fatalError("Expected invalidPackage for mismatched bundle id") }
        try Updater.applyAndRelaunch(stagedApp: stagedPair.stagedApp, stagingDir: stagedPair.stagingDir, targetApp: currentMockApp, currentPID: 999999, skipRelaunch: true)
        var swapped = false
        for _ in 0..<50 {
            if let data = try? Data(contentsOf: currentMockApp.appendingPathComponent("Contents/Info.plist")),
               let obj = try? PropertyListSerialization.propertyList(from: data, options: [], format: nil) as? [String: Any],
               obj["CFBundleShortVersionString"] as? String == "1.4",
               !FileManager.default.fileExists(atPath: stagedPair.stagingDir.path) {
                swapped = true
                break
            }
            try await Task.sleep(for: .milliseconds(100))
        }
        check(swapped,"applyAndRelaunch atomically swaps app and cleans staging dir")
        check(!Updater.relaunchScript.contains("open -n") && Updater.relaunchScript.contains("kill -TERM") && Updater.relaunchScript.contains("sleep 0.3"),"relaunch script ensures old process exits and avoids open -n")
        let generatedCode = CloudRoom.generateCode()
        check(generatedCode.hasPrefix("ag-") && CloudRoom.normalizeCode(generatedCode) == generatedCode && generatedCode.count >= 16,"cloud room code generator produces valid code")
        check(CloudRoom.normalizeCode("  ag-1234-5678-abcd  ") == "ag-1234-5678-abcd" && CloudRoom.normalizeCode("short") == nil && CloudRoom.normalizeCode("../bad-room-code") == nil && CloudRoom.normalizeCode("has spaces inside") == nil,"cloud room code validation")
        let cloudSuiteName = "local.cloud.test." + UUID().uuidString
        let cloudDefaults = UserDefaults(suiteName: cloudSuiteName)!
        let testRoom = CloudRoom(code: generatedCode)
        testRoom.save(cloudDefaults)
        check(CloudRoom.load(cloudDefaults) == testRoom,"cloud room round trip")
        CloudRoom.clear(cloudDefaults)
        check(CloudRoom.load(cloudDefaults) == nil,"cloud room clear")
        cloudDefaults.removePersistentDomain(forName: cloudSuiteName)
        let plistXML = """
        <?xml version="1.0" encoding="UTF-8"?><plist version="1.0"><dict><key>CFBundleShortVersionString</key><string>1.2</string><key>CFBundleVersion</key><string>5</string></dict></plist>
        """
        let plistInfo = try Updater.parseInfoPlist(Data(plistXML.utf8))
        check(plistInfo.version == "1.2" && plistInfo.build == "5" && Updater.isNewer(remote:plistInfo,current:"1.2",currentBuild:"4") && !Updater.isNewer(remote:plistInfo,current:"1.2",currentBuild:"5"),"parse Info.plist fallback and compare build")
        check((try? unpack([10,127,1])) == nil && (try? unpack(Array(repeating:255,count:100))) == nil,"truncated and invalid metadata rejected")
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("ledger-test-" + UUID().uuidString)
        try FileManager.default.createDirectory(at:tmp,withIntermediateDirectories:false)
        defer { try? FileManager.default.removeItem(at:tmp) }
        let slow = tmp.appendingPathComponent("slow-check")
        try "#!/bin/sh\ntrap '' TERM\nexec /bin/sleep 60\n".write(to:slow,atomically:true,encoding:.utf8)
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:slow.path)
        let before = Date()
        let timeoutResult = await QuotaClient.execute(slow,timeout:.milliseconds(200))
        if case .failure(.timeout) = timeoutResult { check(Date().timeIntervalSince(before) < 6,"stalled CLI times out after grace period") }
        else { fatalError("Expected CLI timeout") }
        try FileManager.default.removeItem(at:slow)
        let a = ShareFolder(url:tmp), b = ShareFolder(url:tmp), outsider = ShareFolder(url:tmp)
        let alice = Exchange(), bob = Exchange()
        let ta = SharedTotals(report:normal,checked:Date())
        let tb = SharedTotals(report:after,checked:Date())
        let jsonA = try ta.encoded()
        let object = try JSONSerialization.jsonObject(with:jsonA) as! [String:Any]
        check(Set(object.keys) == ["todayUSD","sinceResetUSD","fiveHourUSD","totalUSD","updatedAt"] && object["sinceResetUSD"] is NSNull && object["fiveHourUSD"] is NSNull && !String(decoding:jsonA,as:UTF8.self).contains("secret"),"exactly five fields + no title, ID, model, or path")
        let legacyShareJSON = #"{"todayUSD":0.5,"sinceResetUSD":1.2,"totalUSD":3.4,"updatedAt":"2026-12-23T12:00:00Z"}"#
        let legacyShare = try SharedTotals.decode(Data(legacyShareJSON.utf8))
        check(legacyShare.todayUSD == 0.5 && legacyShare.sinceResetUSD == 1.2 && legacyShare.fiveHourUSD == nil,"legacy 4-field shared JSON decodes")
        let resultA = await alice.run(a,snapshot:ta,first:true)
        check(resultA.active && resultA.partner == nil,"first person waiting")
        let resultB = await bob.run(b,snapshot:tb,first:true)
        check(resultB.active && resultB.partner?.sameValues(ta) == true,"B sees A")
        let secondA = await alice.run(a,snapshot:ta)
        check(secondA.partner?.sameValues(tb) == true,"A sees B")
        let third = await Exchange().run(outsider,snapshot:tb,first:true)
        check(third.issue == .crowded && !FileManager.default.fileExists(atPath:outsider.file.path),"no write in crowded folder")
        let change = SharedTotals(report:missingPrice,checked:Date())
        _ = await bob.run(b,snapshot:change)
        let changed = await alice.run(a,snapshot:ta)
        check(changed.partner?.totalUSD == nil && changed.partner != nil,"unpriced sum shared as null")
        let removed = await alice.stop(a)
        let afterStop = await alice.run(a,snapshot:ta)
        check(removed == nil && !afterStop.active && !FileManager.default.fileExists(atPath:a.file.path) && FileManager.default.fileExists(atPath:b.file.path),"stop only removes local summary and no re-upload")
        _ = await bob.stop(b)
        let symlink = tmp.appendingPathComponent("AG-Ledger-" + UUID().uuidString + ".json")
        try FileManager.default.createSymbolicLink(at:symlink,withDestinationURL:tmp)
        let invalid = await Exchange().run(outsider,snapshot:ta,first:true)
        check(invalid.issue == .invalid && !invalid.active,"symlink refused")
        try FileManager.default.removeItem(at:symlink)
        let fakeFolder = tmp.appendingPathComponent("conversations")
        try FileManager.default.createDirectory(at:fakeFolder,withIntermediateDirectories:false)
        let nonempty = await Exchange().run(outsider,snapshot:ta,first:true)
        check(nonempty.issue == .notDedicated,"refuse non-dedicated folder")
        let ledgerURL = URL(fileURLWithPath: "/tmp/AG-Ledger-\(UUID().uuidString).json")
        let otherURL = URL(fileURLWithPath: "/tmp/notes.txt")
        let isLedgerStub: (URL) -> Bool = { $0.lastPathComponent.hasPrefix("AG-Ledger-") && $0.pathExtension == "json" }
        check(Exchange.classifyUnshared(isUbiquitous: false, isShared: false, entries: [], isLedger: isLedgerStub) == .none,"non-iCloud folder not flagged as unshared conflict")
        check(Exchange.classifyUnshared(isUbiquitous: true, isShared: true, entries: [ledgerURL], isLedger: isLedgerStub) == .none,"real shared iCloud folder not flagged")
        check(Exchange.classifyUnshared(isUbiquitous: true, isShared: false, entries: [], isLedger: isLedgerStub) == .safeToClean,"empty unshared iCloud folder safe to clean")
        check(Exchange.classifyUnshared(isUbiquitous: true, isShared: false, entries: [ledgerURL], isLedger: isLedgerStub) == .safeToClean,"ledger-only unshared iCloud folder safe to clean")
        check(Exchange.classifyUnshared(isUbiquitous: true, isShared: false, entries: [ledgerURL, otherURL], isLedger: isLedgerStub) == .hasOtherFiles,"unshared iCloud folder with other files preserved")
        let peerUUID = UUID().uuidString
        let placeholderURL = URL(fileURLWithPath: "/tmp/.AG-Ledger-\(peerUUID).json.icloud")
        let badPlaceholderURL = URL(fileURLWithPath: "/tmp/.AG-Ledger-notauuid.json.icloud")
        let dsStoreURL = URL(fileURLWithPath: "/tmp/.DS_Store")
        check(Exchange.isLedgerPlaceholder(placeholderURL) && Exchange.ledgerPeerKey(placeholderURL) == "AG-Ledger-\(peerUUID).json","iCloud placeholder detected and normalized")
        check(!Exchange.isLedgerPlaceholder(badPlaceholderURL) && !Exchange.isLedgerPlaceholder(dsStoreURL) && Exchange.ledgerPeerKey(dsStoreURL) == nil,"non-ledger dotfiles ignored")
        let phDir = tmp.appendingPathComponent("placeholder-dir")
        try FileManager.default.createDirectory(at: phDir, withIntermediateDirectories: false)
        try Data("placeholder".utf8).write(to: phDir.appendingPathComponent(".AG-Ledger-\(peerUUID).json.icloud"))
        let phFolder = ShareFolder(url: phDir)
        let phResult = await Exchange().run(phFolder, snapshot: ta, first: true)
        check(phResult.issue == .download && phResult.active && FileManager.default.fileExists(atPath: phFolder.file.path),"hidden .icloud peer triggers download while writing local summary")
        check(ShareFolder.defaultURL.path.hasSuffix("Library/Mobile Documents/com~apple~CloudDocs/antigravity 统计"),"default iCloud share folder path")
        check(ShareFolder.parseInviteURL("  https://www.icloud.com/iclouddrive/example  ")?.scheme == "https","valid invite URL parsed")
        check(ShareFolder.parseInviteURL(nil) == nil && ShareFolder.parseInviteURL("") == nil && ShareFolder.parseInviteURL("   ") == nil && ShareFolder.parseInviteURL("file:///tmp") == nil && ShareFolder.parseInviteURL("javascript:alert(1)") == nil,"invalid invite URLs rejected")
        check(ShareIssue.from(NSError(domain:NSCocoaErrorDomain,code:NSFileReadNoPermissionError)) == .permission,"Cocoa no-permission mapped")
        check(ShareIssue.from(NSError(domain:NSPOSIXErrorDomain,code:Int(EACCES))) == .permission,"POSIX EACCES mapped")
        check(ShareIssue.from(NSError(domain:NSCocoaErrorDomain,code:NSFileReadNoSuchFileError)) == .notFound,"Cocoa no-such-file mapped")
        check(ShareIssue.from(NSError(domain:NSPOSIXErrorDomain,code:Int(ENOENT))) == .notFound,"POSIX ENOENT mapped")
        let probeEmpty = tmp.appendingPathComponent("probe-empty")
        try FileManager.default.createDirectory(at:probeEmpty,withIntermediateDirectories:false)
        let probeOk = await Exchange().probe(probeEmpty,parent:tmp)
        if case .success = probeOk { check(true,"probe readable empty dir succeeds") }
        else { fatalError("Expected probe success") }
        let probeMissing = await Exchange().probe(tmp.appendingPathComponent("missing-child"),parent:tmp)
        if case .failure(.notFound) = probeMissing { check(true,"probe missing child inside readable parent returns notFound") }
        else { fatalError("Expected probe notFound") }
        let probeDenied = tmp.appendingPathComponent("probe-denied")
        try FileManager.default.createDirectory(at:probeDenied,withIntermediateDirectories:false)
        try FileManager.default.setAttributes([.posixPermissions:0o000],ofItemAtPath:probeDenied.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:probeDenied.path) }
        let deniedResult = await Exchange().probe(probeDenied,parent:tmp)
        if case .failure(.permission) = deniedResult { check(true,"probe unreadable dir returns permission") }
        else { fatalError("Expected probe permission for unreadable dir") }
        let deniedChildResult = await Exchange().probe(probeDenied.appendingPathComponent("child"),parent:probeDenied)
        if case .failure(.permission) = deniedChildResult { check(true,"probe missing child inside unreadable parent returns permission") }
        else { fatalError("Expected probe permission for unreadable parent") }
        try FileManager.default.setAttributes([.posixPermissions:0o700],ofItemAtPath:probeDenied.path)
        let path = fakeFolder.appendingPathComponent("test.db")
        var db: OpaquePointer?
        check(sqlite3_open(path.path,&db) == SQLITE_OK,"synthetic database")
        defer { sqlite3_close(db) }
        func sql(_ s: String) { precondition(sqlite3_exec(db,s,nil,nil,nil) == SQLITE_OK) }
        sql("PRAGMA journal_mode=WAL; CREATE TABLE steps(idx integer,step_type integer,metadata blob); CREATE TABLE gen_metadata(idx integer,data blob)")
        let timestamp = bytes(1,[8]+vi(Int(time.timeIntervalSince1970)))
        let usage = bytes(9,[8,1,16,21,24,22,40,23])
        let label = bytes(1,[24,1]+bytes(21,Array("Gemini 4 Hydrogen".utf8)))
        sql("INSERT INTO gen_metadata VALUES(0,X'\(hex(label))'); INSERT INTO steps VALUES(0,14,X'\(hex(timestamp+[24,4]))'); INSERT INTO steps VALUES(1,15,X'\(hex(timestamp+usage))')")
        let reader = LocalReader(root:tmp)
        let one = await reader.load()
        check(one.calls.count == 1 && one.calls[0].model == "Gemini 4 Hydrogen" && one.calls[0].tokens.total == 66,"read committed WAL and resolve model")
        sql("BEGIN; INSERT INTO steps VALUES(2,15,X'\(hex(timestamp+usage))')")
        check(await reader.load().calls.count == 1,"uncommitted records not counted")
        sql("COMMIT")
        check(await reader.load().calls.count == 2,"new committed call detected")
        sql("PRAGMA wal_checkpoint(TRUNCATE)")
        let afterCheckpoint = await reader.load()
        check(afterCheckpoint.calls.count == 2 && !afterCheckpoint.warnings.contains(where: { $0.contains("test") }),"checkpointed WAL with empty -wal and active -shm reads cleanly")
        sql("INSERT INTO steps VALUES(3,15,X'\(hex(timestamp+usage))')")
        let afterPostCheckpointInsert = await reader.load()
        check(afterPostCheckpointInsert.calls.count == 3 && !afterPostCheckpointInsert.warnings.contains(where: { $0.contains("test") }),"new committed call after WAL truncate detected")
        let activeLimit = Limit(end: time.addingTimeInterval(3600), fraction: 0.6)
        func priced(_ usd: Double) -> Amount {
            var a = Amount(); a.input = usd; a.count = usd > 0 ? 1 : 0; return a
        }
        let q1 = QuotaUsage(limit: activeLimit, interval: .week, now: time, manualStart: nil, myAmount: priced(30), partnerUSD: 10)
        check(q1 != nil && abs((q1?.usedFraction ?? -1) - 0.4) < 1e-9 && abs((q1?.myShareRatio ?? -1) - 0.75) < 1e-9 && abs((q1?.myEstimatedFraction ?? -1) - 0.3) < 1e-9 && q1?.summary == "已用 40%（自己约 30%）","quota usage 30/10 split")
        let q2 = QuotaUsage(limit: Limit(end: time.addingTimeInterval(3600), fraction: 0.575), interval: .five, now: time, manualStart: nil, myAmount: priced(2), partnerUSD: 1)
        check(q2?.summary == "已用 42.5%（自己约 28.3%）","quota usage fractional rounding")
        let q3 = QuotaUsage(limit: activeLimit, interval: .week, now: time, manualStart: nil, myAmount: priced(30), partnerUSD: nil)
        check(q3 != nil && q3?.myEstimatedFraction == nil && q3?.summary == "已用 40%","quota usage without partner")
        let q4 = QuotaUsage(limit: Limit(end: time.addingTimeInterval(3600), fraction: 0.8), interval: .week, now: time, manualStart: nil, myAmount: priced(0), partnerUSD: 20)
        check(q4?.myEstimatedFraction == 0.0 && q4?.summary == "已用 20%（自己约 0%）","quota usage zero local spend with partner spend")
        let q5 = QuotaUsage(limit: Limit(end: time.addingTimeInterval(3600), fraction: 0.5), interval: .week, now: time, manualStart: nil, myAmount: priced(0), partnerUSD: 0)
        check(q5 != nil && q5?.myEstimatedFraction == nil && q5?.summary == "已用 50%","quota usage zero combined spend with nonzero used")
        let q6 = QuotaUsage(limit: Limit(end: time.addingTimeInterval(3600), fraction: 1.0), interval: .week, now: time, manualStart: nil, myAmount: priced(0), partnerUSD: 0)
        check(q6?.myEstimatedFraction == 0.0 && q6?.summary == "已用 0%（自己约 0%）","quota usage zero combined spend with zero used")
        check(QuotaUsage(limit: activeLimit, interval: .week, now: time, manualStart: time.addingTimeInterval(-60), myAmount: priced(10), partnerUSD: 10) == nil,"quota usage nil when manual start set")
        check(QuotaUsage(limit: Limit(end: time.addingTimeInterval(-60), fraction: 0.6), interval: .week, now: time, manualStart: nil, myAmount: priced(10), partnerUSD: 10) == nil,"quota usage nil when limit expired")
        check(QuotaUsage(limit: Limit(end: time.addingTimeInterval(3600), fraction: nil), interval: .week, now: time, manualStart: nil, myAmount: priced(10), partnerUSD: 10) == nil,"quota usage nil when fraction missing")
        var unpriced = Amount(); unpriced.count = 2; unpriced.missing = 2
        let q9 = QuotaUsage(limit: activeLimit, interval: .week, now: time, manualStart: nil, myAmount: unpriced, partnerUSD: 10)
        check(q9 != nil && abs((q9?.usedFraction ?? -1) - 0.4) < 1e-9 && q9?.myEstimatedFraction == nil,"quota usage keeps used fraction when local calls unpriced")
        let q1Detail = q1?.detail(prefs: Preferences()) ?? ""
        check(q1Detail.contains("已用") && q1Detail.contains("自己约用"),"quota usage detail includes used and personal estimate")
        // Cache hit rate, savings, modelFilter, and AnalyticsReport
        check(Tokens(input: 10, read: 90, write: 0, output: 5).cacheHitRate == 0.9,"tokens cacheHitRate computes read / promptTokens")
        check(Tokens(input: 0, read: 0, write: 0, output: 12).cacheHitRate == nil,"tokens cacheHitRate nil when no prompt tokens")
        let cachedCall = Call(id: "c1", source: "s1", agent: "a", time: time, model: "Gemini Helium (High)", tokens: Tokens(input: 100_000, read: 900_000, write: 0, output: 10_000))
        let neonCall = Call(id: "c2", source: "s2", agent: "a", time: time.addingTimeInterval(-3600), model: "Gemini Neon (High)", tokens: Tokens(input: 200_000, read: 200_000, write: 0, output: 20_000))
        let carbonCall = Call(id: "c3", source: "s3", agent: "a", time: time.addingTimeInterval(-86400), model: "Gemini Carbon (High)", tokens: Tokens(input: 300_000, read: 100_000, write: 0, output: 10_000))
        let cachedAmt = Amount([cachedCall], rates: [:])
        check(abs(cachedAmt.saved - 0.9 * (1.5 - 0.075)) < 1e-9,"amount saved calculates cache savings accurately")
        let analyticsSnap = Snapshot(conversations: [
            Conversation(id: "convA", title: "A", modified: time, turns: [], calls: [cachedCall], notes: []),
            Conversation(id: "convB", title: "B", modified: time, turns: [], calls: [neonCall], notes: []),
            Conversation(id: "convC", title: "C", modified: time, turns: [], calls: [carbonCall], notes: [])
        ])
        let filteredByModel = Report(analyticsSnap, prefs: Preferences(), now: time, scope: .all, modelFilter: "Gemini 4 Neon", calendar: calendar)
        check(filteredByModel.all.count == 1 && filteredByModel.rows.count == 1 && filteredByModel.rows[0].id == "convB","report modelFilter isolates chosen canonical model")
        let aAll = AnalyticsReport(analyticsSnap, prefs: Preferences(), now: time, scope: .all, modelFilter: "Gemini 4 Neon", calendar: calendar)
        let shareSum = aAll.models.reduce(0.0) { $0 + $1.shareOfUSD }
        check(aAll.models.count == 3 && abs(shareSum - 1.0) < 1e-9,"analytics keeps all models for comparison and shares sum to 1")
        check(aAll.filteredTotal.count == 1 && !aAll.isHourly && aAll.buckets.count == 14,"analytics all scope uses 14 daily buckets and filters total")
        let aUnfiltered = AnalyticsReport(analyticsSnap, prefs: Preferences(), now: time, scope: .all, calendar: calendar)
        let expectedMean = (0.9 + 0.5 + 0.25) / 3.0
        check(abs((aUnfiltered.cache.meanConversationRate ?? 0) - expectedMean) < 1e-9,"analytics meanConversationRate")
        check(abs((aUnfiltered.cache.medianConversationRate ?? 0) - 0.5) < 1e-9,"analytics medianConversationRate")
        check(aUnfiltered.cache.buckets.reduce(0) { $0 + $1.count } == aUnfiltered.cache.activeConversationCount && aUnfiltered.cache.activeConversationCount == 3,"analytics cache distribution buckets sum to active count")
        let aToday = AnalyticsReport(analyticsSnap, prefs: Preferences(), now: time, scope: .today, calendar: calendar)
        check(aToday.isHourly && aToday.buckets.count >= 1,"analytics today scope uses hourly buckets")
        if CommandLine.arguments.contains("--real") {
            let source = LocalReader()
            let actual = await source.load(force:true)
            let report = Report(actual,prefs:Preferences(),now:Date(),scope:.all)
            print("Real data",report.all.count,report.all.usd,report.all.tokens.total,actual.warnings)
            check(report.all.count == 91 && abs(report.all.usd-2.51939595)<0.000000001 && report.all.tokens.total == 7_508_312,"cross-check local totals")
            check(report.rows.contains { $0.chat.children == 5 && $0.amount.count == 90 && $0.chat.turns.count == 2 },"group five child tasks")
            check(report.rows.filter { $0.chat.calls.isEmpty }.count == 3,"legacy files not billed")
            let refreshed = await source.load()
            check(refreshed.calls.count == 91,"repeated scan no duplication")
        }
    }
}
