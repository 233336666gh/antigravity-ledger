import Foundation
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
        let after = Report(snapshot,prefs:prefs,now:time,scope:.cycle,calendar:calendar)
        check(after.cycle?.count == 1 && after.rows.first?.amount.tokens.input == 3,"manual reset inclusive")
        let suiteName = "local.test." + UUID().uuidString
        let testDefaults = UserDefaults(suiteName:suiteName)!
        prefs.save(testDefaults)
        check(Preferences.load(testDefaults).manual == time && Preferences.load(testDefaults).limits == prefs.limits,"saved settings round trip")
        testDefaults.removePersistentDomain(forName:suiteName)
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
        check(Set(object.keys) == ["todayUSD","sinceResetUSD","totalUSD","updatedAt"] && object["sinceResetUSD"] is NSNull && !String(decoding:jsonA,as:UTF8.self).contains("secret"),"exactly four fields + no title, ID, model, or path")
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
