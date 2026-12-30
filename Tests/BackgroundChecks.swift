import Foundation
import CryptoKit
import CoreGraphics

@main struct BackgroundChecks {
    @MainActor static func main() async throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent("swallow-check-" + UUID().uuidString)
        try fm.createDirectory(at:home,withIntermediateDirectories:true,attributes:[.posixPermissions:0o700])
        defer { try? fm.removeItem(at:home) }
        railMotion()
        try imageCrops()
        try grokUsage(home)
        try budgets(home)
        try reports(home)
        try await canvas(home)
    }

    private static func grokUsage(_ home:URL) throws {
        let dir = home.appendingPathComponent("Library/Application Support/Grok Bot/sand-client-persistence")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        // Fixed filenames generated independently from a synthetic account.
        let slot = "account-12345678-1111-2222-3333-444444444444"
        let key = "sand.client.slice.account." + slot + ".weekly-usage.cache"
        let meta = dir.appendingPathComponent("onqw4zbomnwgszlooqxhg3djmnss4y3mnfsw45bnnvsxiyjomfrwg33vnz2c243mn52a.blob")
        let old = dir.appendingPathComponent("onqw4zbomnwgszlooqxhg3djmnss4yldmnxxk3tufzqwgy3povxhiljrgiztinjwg44c2mjrgeys2mrsgizc2mztgmzs2nbugq2dinbugq2dinbufz3wkzllnr4s25ltmftwkltdmfrwqzi.blob")
        let new = dir.appendingPathComponent("nahrykwa3w6rcdiu5nxp5r5b5q3gfnribbvkbtomnsbipmlfkmhq.kblob")
        try JSONEncoder().encode(["value":slot]).write(to:meta)
        let data = #"{"schemaVersion":3,"value":{"reading":{"readAtMs":1700000000000,"usage":{"percentUsed":7.94,"hasNonZeroIncludedLimit":true,"nextResetMs":1700200000000}}}}"#
        func read() -> UsageWindow? { GrokStatus.read(home:home,usageOnly:true).usage.first }
        try Data(data.replacingOccurrences(of:"7.94",with:"30").utf8).write(to:old)
        precondition(read()?.remaining == 70)
        for header in ["\"wrong-account\"\n","garbage",""] {
            try Data((header + data).utf8).write(to:new)
            precondition(read() == nil)
        }
        try Data(("\"" + key + "\"\n" + data).utf8).write(to:new)
        precondition(read()?.remaining == 92 && read()?.resets == Date(timeIntervalSince1970:1700200000))
        try FileManager.default.removeItem(at:old)
        precondition(read()?.remaining == 92)
        // The 135-character filename itself still uses the original format.
        try JSONEncoder().encode(["value":"12345678-1111-2222-3333-444444444444"]).write(to:meta)
        precondition(read() == nil)
        try Data(data.utf8).write(to:dir.appendingPathComponent("onqw4zbomnwgszlooqxhg3djmnss4yldmnxxk3tufyytemzugu3doobngeytcmjngizdemrngmztgmzngq2dinbugq2dinbugq2c453fmvvwy6jnovzwcz3ffzrwcy3imu.blob"))
        precondition(read()?.remaining == 92)
        print("PASS Grok legacy and framed usage, precedence, account validation and reset")
    }

    private static func railMotion() {
        for (tile,card) in [
            (CGRect(x:5,y:600,width:36,height:36),CGRect(x:5,y:216,width:244,height:420)),
            (CGRect(x:1399,y:600,width:36,height:36),CGRect(x:1191,y:216,width:244,height:420)),
            (CGRect(x:702,y:5,width:36,height:36),CGRect(x:598,y:5,width:244,height:420)),
            (CGRect(x:-41,y:20,width:36,height:36),CGRect(x:-249,y:5,width:244,height:420))
        ] {
            for opening in [true,false] {
                let from = opening ? tile : card
                let to = opening ? card : tile
                let motion = RailMotion(start:.init(from),target:to,opening:opening)
                precondition(motion.sample(0).frame == from)
                precondition(motion.sample(motion.duration).frame == to)
                precondition(motion.sample(1).frame == to)
                for hz in [60,120] {
                    for i in 1...Int(motion.duration*Double(hz)) {
                        let pose = motion.sample(Double(i)/Double(hz))
                        let frame = pose.frame
                        precondition(frame.insetBy(dx:-1,dy:-1).contains(tile))
                        precondition(card.insetBy(dx:-1,dy:-1).contains(frame))
                        let reverse = RailMotion(start:pose,target:from,opening:!opening)
                        precondition(reverse.sample(0).frame == frame)
                        let next = reverse.sample(0.000001)
                        precondition(abs(next.left.velocity-pose.left.velocity) < 1)
                        precondition(abs(next.top.velocity-pose.top.velocity) < 1)
                        precondition(reverse.sample(reverse.duration).frame == from)
                    }
                }
            }
        }
        print("Verified rail geometry and reversals at 60 and 120 Hz.")
    }

    private static func imageCrops() throws {
        let context = CGContext(data:nil,width:80,height:60,bitsPerComponent:8,bytesPerRow:0,
                                space:CGColorSpaceCreateDeviceRGB(),bitmapInfo:CGImageAlphaInfo.premultipliedLast.rawValue)!
        let image = context.makeImage()!
        let frame = CGRect(x:-100,y:50,width:40,height:30)
        let clipped = ImageCrop.crop(image,selection:CGRect(x:-110,y:50,width:15,height:20),window:frame)
        precondition(clipped?.width == 10 && clipped?.height == 40)
        precondition(ImageCrop.crop(image,selection:.zero,window:frame) == nil)
        precondition(ImageCrop.crop(image,selection:frame,window:.zero) == nil)
        let normalized = ImageCrop.crop(image,selection:CGRect(x:0.25,y:0,width:0.5,height:1),window:CGRect(x:0,y:0,width:1,height:1))
        precondition(normalized?.width == 40 && normalized?.height == 60)
        print("PASS clipped retina and normalized crops")
    }

    private static func budgets(_ home:URL) throws {
        let base = home.appendingPathComponent("Library/Application Support/Claude")
        let cache = base.appendingPathComponent("Cache/Cache_Data")
        try FileManager.default.createDirectory(at:cache,withIntermediateDirectories:true)
        let org = UUID().uuidString
        let now = ClaudeUsage.date("2026-12-12T18:05:53Z")!
        let weekly = UsageWindow(period:"weekly",remaining:10,reported:now,resets:now.addingTimeInterval(172800))
        let session = UsageWindow(period:"5h",remaining:5,reported:now,resets:now.addingTimeInterval(7200))
        func countdown(_ elapsed:TimeInterval) -> String? {
            let date = now.addingTimeInterval(elapsed)
            return UsageWindow.overview([weekly,session],now:date)?.compactReset(now:date)
        }
        precondition(weekly.compactReset(now:now) == "2d" && countdown(0) == "2h")
        precondition(countdown(3600) == "1h" && countdown(3601) == "<1h")
        precondition(countdown(7200) == "1d" && countdown(86400) == "1d")
        precondition(countdown(86401) == "23h" && countdown(172800) == nil)
        precondition(UsageWindow(period:"weekly",remaining:50,reported:now).compactReset(now:now) == nil)
        print("PASS rail countdown follows the binding limit across day, hour, expiry and unknown reset boundaries")
        func write(_ value:Any,_ file:String) throws {
            try JSONSerialization.data(withJSONObject:value).write(to:base.appendingPathComponent(file),options:.atomic)
        }
        try write(["lastActiveOrgUuid":org],"config.json")
        let old:[String:Any] = ["org":org,"t":now.addingTimeInterval(-46000).timeIntervalSince1970*1000,"u":["sd":83]]
        try write(["samples":[old]],"plan-usage-history.json")
        func store(_ owner:String, _ used:Int, suffix:String = "?via=plan&pace=1",date:String = "Sat, 12 Dec 2026 18:05:52 GMT") throws {
            let key = Data("1/0/https://claude.ai/api/organizations/\(owner)/usage\(suffix)".utf8)
            let hash = Insecure.SHA1.hash(data:key).prefix(8).reversed().map { String(format:"%02x",$0) }.joined()
            var bytes = Data(count:24)
            withUnsafeBytes(of:UInt32(key.count).littleEndian) { bytes.replaceSubrange(12..<16,with:$0) }
            bytes.append(key)
            bytes.append(try JSONSerialization.data(withJSONObject:[
                "five_hour":NSNull(),
                "seven_day":["utilization":used,"resets_at":"2026-12-13T19:00:00.480882+00:00"],
                "limits":[["scope":["model":["display_name":"Fable"]],"group":"weekly","percent":40]]
            ] as [String:Any]))
            bytes.append(contentsOf:[0xd8,0x41,0x0d,0x97,0x45,0x6f,0xfa,0xf4])
            bytes.append(Data("date:\(date)\0".utf8))
            try bytes.write(to:cache.appendingPathComponent(hash+"_0"),options:.atomic)
        }
        func sample() -> UsageWindow? { UsageWindow.overview(ClaudeUsage.read(base:base),now:now) }
        try store(UUID().uuidString,98)
        precondition(sample()?.remaining == 17 && sample()?.historical == true)
        try store(org,90)
        try store(org,82,suffix:"?via=plan",date:"Sat, 12 Dec 2026 05:00:00 GMT")
        let windows = ClaudeUsage.read(base:base)
        precondition(sample()?.remaining == 10 && sample()?.historical == false)
        precondition(windows.last?.scope == "Fable" && windows.last?.remaining == 60)
        precondition(UsageWindow.overview(windows,now:now.addingTimeInterval(100000)) == nil)
        try store(org,91)
        precondition(sample()?.remaining == 9)
        let recent:[String:Any] = ["org":org,"t":now.timeIntervalSince1970*1000,"u":["fh":94]]
        try write(["samples":[recent,old]],"plan-usage-history.json")
        precondition(sample()?.remaining == 6 && sample()?.period == "5h")
        precondition(ClaudeUsage.read(base:base).count == 3)
        print("PASS active Claude org, plan cache, replacement, partial history, Fable separation and expiry")

        let window = ["usedPercent":6,"resetsAt":4102444800,"windowDurationMins":10080]
        let response = try JSONSerialization.data(withJSONObject:[
            "rateLimitsByLimitId":["codex":["primary":window]],
            "rateLimits":["primary":["usedPercent":99,"resetsAt":4102444800]]
        ] as [String:Any])
        let result = UsageWindow.accountLimits(try JSONSerialization.jsonObject(with:response) as! [String:Any],now:now)
        precondition(result.first?.remaining == 94 && result.first?.period == "weekly")
        var refresh = CodexRefresh()
        precondition(!refresh.begin(local:result,now:now.addingTimeInterval(60)))
        precondition(refresh.begin(local:[],now:now))
        precondition(!refresh.begin(local:[],now:now.addingTimeInterval(90)))
        refresh.finish(result,now:now)
        precondition(refresh.readings(local:[],now:now) == result)
        precondition(!refresh.begin(local:[],now:now.addingTimeInterval(59)))
        precondition(refresh.begin(local:[],now:now.addingTimeInterval(61)))
        refresh.finish([],now:now.addingTimeInterval(62))
        precondition(!refresh.begin(local:[],now:now.addingTimeInterval(121)))
        precondition(refresh.begin(local:[],now:now.addingTimeInterval(122)))
        refresh.finish([],now:now.addingTimeInterval(123))
        precondition(!refresh.begin(local:[],now:now.addingTimeInterval(240)))
        precondition(refresh.begin(local:[],now:now.addingTimeInterval(244)))
        print("PASS Codex account selection, minute throttle, single flight and failure backoff")
    }

    private static func reports(_ home:URL) throws {
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier:"en_US_POSIX")
        fmt.dateFormat = "yyyy/MM/dd"
        let dir = home.appendingPathComponent(".codex/sessions/"+fmt.string(from:Date()))
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let log = dir.appendingPathComponent("a.jsonl")
        func sample(_ used:Int, stamp:Int,reset:Int = 4102444800) -> String {
            """
            {"timestamp":"2026-01-02T03:04:0\(stamp)Z","payload":{"type":"token_count","rate_limits": {"primary":{"used_percent":\(used),"resets_at":\(reset),"window_minutes":300}}}}
            """
        }
        func remaining() -> Int? { AgentData.codexUsage(root:home.appendingPathComponent(".codex")).first?.remaining }
        precondition(remaining() == nil)
        try Data().write(to:log)
        precondition(remaining() == nil)
        let noise = Data(repeating:0x80,count:550_000)
        try (noise+Data(("\n"+sample(12,stamp:1)+"\n").utf8)).write(to:log)
        precondition(remaining() == 88 && remaining() == 88)
        let file = try FileHandle(forWritingTo:log)
        try file.seekToEnd()
        try file.write(contentsOf:Data((sample(36,stamp:2)+"\n{\"rate_limits\":").utf8))
        try file.close()
        precondition(remaining() == 64)
        try Data(sample(48,stamp:3).utf8).write(to:log,options:.atomic)
        precondition(remaining() == 52)
        try Data(sample(49,stamp:3).utf8).write(to:log,options:.atomic)
        precondition(remaining() == 51)
        try Data(sample(52,stamp:4).utf8).write(to:dir.appendingPathComponent("b.jsonl"))
        precondition(remaining() == 48)
        try Data(sample(10,stamp:5,reset:1).utf8).write(to:log)
        precondition(remaining() == 48)
        try FileManager.default.removeItem(at:dir.appendingPathComponent("b.jsonl"))
        precondition(remaining() == nil)
        try Data("invalid".utf8).write(to:log)
        precondition(remaining() == nil)
        try Data(sample(0,stamp:6).utf8).write(to:log)
        precondition(remaining() == 100)
        let yesterday = home.appendingPathComponent(".codex/sessions/"+fmt.string(from:Date().addingTimeInterval(-86400)))
        try FileManager.default.createDirectory(at:yesterday,withIntermediateDirectories:true)
        let ongoing = yesterday.appendingPathComponent("active.jsonl")
        try Data(sample(24,stamp:7).utf8).write(to:ongoing)
        precondition(remaining() == 76)
        try FileManager.default.removeItem(at:ongoing)
        try FileManager.default.removeItem(at:log)
        precondition(remaining() == nil)

        let sessions = home.appendingPathComponent("Library/Application Support/Claude/claude-code-sessions/a/b")
        try FileManager.default.createDirectory(at:sessions,withIntermediateDirectories:true)
        let id = "local_" + UUID().uuidString
        let row = sessions.appendingPathComponent(id+".json")
        func update(_ flags:[String:Any]) throws {
            var dict = flags
            dict["title"] = "Example"
            dict["sessionId"] = id
            try JSONSerialization.data(withJSONObject:dict).write(to:row)
        }
        try update(["interruptedAwaitingPerson":true,"interruptedAtPermissionsCard":true])
        precondition(ClaudeStatus.read(home:home).chats.first?.request == "Review permissions")
        try update(["lastTurnEdgeAt":100,"lastFocusedAt":20,"completedTurns":1,"lastAssistantUuid":"example"])
        precondition(ClaudeStatus.read(home:home).chats.first?.status == "Replied since last focus")
        try update(["isArchived":true])
        precondition(ClaudeStatus.read(home:home).chats.isEmpty)
        print("PASS log tail, cache invalidation, expiration, malformed data, archiving and attention changes")
    }

    @MainActor private static func canvas(_ home:URL) async throws {
        let url = home.appendingPathComponent("canvas.plist")
        let store = CanvasStore(url:url)
        let session = try CanvasSession(store:store)
        let item = CanvasItem(kind:.note,frame:.zero,text:"First")
        session.changeItems { $0.append(item) }
        session.addSheet()
        session.changeItems { $0.append(CanvasItem(kind:.picture,frame:.zero,bitmap:Data(repeating:1,count:512_000))) }
        session.undo()
        precondition(session.sheet.items.isEmpty && session.canRedo)
        session.undo(redo:true)
        precondition(session.sheet.items.first?.bitmap?.count == 512_000)
        session.switchSheet(0)
        try session.flush()
        let loaded = try store.read()
        let permissions = try FileManager.default.attributesOfItem(atPath:url.path)[.posixPermissions] as? NSNumber
        precondition(permissions?.intValue == 0o600)
        try FileManager.default.setAttributes([.posixPermissions:0o644],ofItemAtPath:url.path)
        _ = try store.read()
        let migratedPermissions = try FileManager.default.attributesOfItem(atPath:url.path)[.posixPermissions] as? NSNumber
        precondition(migratedPermissions?.intValue == 0o600)
        let publicDirectory = home.appendingPathComponent("shared")
        try FileManager.default.createDirectory(at:publicDirectory,withIntermediateDirectories:false,attributes:[.posixPermissions:0o755])
        let outside = publicDirectory.appendingPathComponent("Outside.plist")
        let symlink = home.appendingPathComponent("linked.plist")
        try Data("outside marker".utf8).write(to:outside)
        try FileManager.default.createSymbolicLink(at:symlink,withDestinationURL:outside)
        do {
            try CanvasStore(url:symlink).flush(loaded,revision:UUID())
            preconditionFailure("An indirect Canvas archive was replaced")
        } catch {}
        do {
            _ = try CanvasStore(url:outside).read()
            preconditionFailure("A shared Canvas directory was accepted")
        } catch {}
        let untouchedFile = try Data(contentsOf:outside)
        let untouchedPermissions = try FileManager.default.attributesOfItem(atPath:publicDirectory.path)[.posixPermissions] as? NSNumber
        precondition(untouchedFile == Data("outside marker".utf8) && untouchedPermissions?.intValue == 0o755)
        precondition(loaded.page == 1 && loaded.sheets[0].items.first?.text == "First")
        let initial = try url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
        session.resumeLastEdit()
        for _ in 0..<100 {
            session.switchSheet(0)
            session.switchSheet(1)
            session.zoom(1,around:.zero)
            session.pan(0,0)
        }
        try session.flush()
        let unchanged = try url.resourceValues(forKeys:[.contentModificationDateKey]).contentModificationDate
        precondition(unchanged == initial)
        session.switchSheet(0)
        for i in 0..<500 { session.changeItems(record:false) { $0[0].text = String(i) } }
        session.switchSheet(1)
        for _ in 0..<60 {
            try await Task.sleep(nanoseconds:50_000_000)
            if try store.read().page == 0 { break }
        }
        let saved = try store.read()
        precondition(saved.page == 0 && saved.sheet.items.first?.text == "499")
        session.switchSheet(0)
        for i in 0..<65 { session.changeItems { $0[0].text = String(i) } }
        for _ in 0..<60 { session.undo() }
        precondition(!session.canUndo && session.sheet.items.first?.text == "4")
        session.changeItems { $0[0].text = "Retried" }
        precondition(!session.canRedo)
        var closed = false
        session.saveForClose { closed = true }
        session.changeItems { $0[0].text = "Newer edit" }
        try await Task.sleep(nanoseconds:100_000_000)
        precondition(!closed)
        await withCheckedContinuation { done in session.saveForClose { done.resume() } }
        let latest = try store.read()
        precondition(latest.sheet.items.first?.text == "Newer edit")
        session.changeItems { $0[0].text = "Retried" }
        // Force a failed write without permission changes. The next flush must retry.
        try FileManager.default.removeItem(at:url)
        try FileManager.default.createDirectory(at:url,withIntermediateDirectories:false)
        session.message = ""
        session.saveForClose { closed = true }
        for _ in 0..<100 where session.message.isEmpty { try await Task.sleep(nanoseconds:10_000_000) }
        precondition(!closed && !session.message.isEmpty)
        do { try session.flush(); preconditionFailure("Saving over a directory succeeded") } catch {}
        try FileManager.default.removeItem(at:url)
        try session.flush()
        let retried = try store.read()
        precondition(retried.sheet.items.first?.text == "Retried")
        var corrupt = retried
        corrupt.sheets[0].items[0].color = 200
        let bad = try PropertyListEncoder().encode(corrupt)
        try bad.write(to:url)
        do { _ = try CanvasSession(store:store); preconditionFailure("Loaded invalid color") } catch {}
        let after = try Data(contentsOf:url)
        precondition(after == bad)
        let a = CanvasItem(kind:.ink,frame:CGRect(x:0,y:0,width:101,height:101),
                           points:[.zero,CGPoint(x:100,y:100)])
        precondition(a.intersects(CGRect(x:40,y:40,width:10,height:10)))
        precondition(!a.intersects(CGRect(x:40,y:90,width:10,height:10)))
        precondition(a.hit(CGPoint(x:80,y:81),padding:1))
        precondition(!a.hit(CGPoint(x:80,y:40),padding:1))
        print("PASS Canvas autosave, no browsing writes, last edited sheet, image round trip, undo depth, retry and corrupt archive")
    }
}
