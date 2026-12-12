import Foundation
#if !ASIDE_BACKGROUND
import AppKit
#endif

@main struct OverviewChecks {
    @MainActor static func main() {
        let historical = AttentionItem(id:"a",name:"Old reply",status:"Unread reply",activity:1)
        let input = AttentionItem(id:"b",name:"Question",status:"Needs input",activity:2)
        let reply = AttentionItem(id:"c",name:"New reply",status:"Unread reply",activity:4)
        let notifications = AttentionItem.notifications([historical,reply,input],since:3,acknowledged:[:])
        precondition(notifications.map(\.id) == ["b","c"])
        precondition(AttentionItem.notifications([historical,reply,input],since:3,acknowledged:["b":input.eventID,"c":reply.eventID]).isEmpty)
        let newer = AttentionItem(id:"c",name:"Another reply",status:"Unread reply",activity:5)
        precondition(AttentionItem.notifications([newer],since:3,acknowledged:["c":reply.eventID]).count == 1)
        let rail = AttentionItem.notifications([reply,input,historical,input],since:3,acknowledged:["b":input.eventID],keepOpenRequests:true)
        precondition(rail.map(\.id) == ["b","c"] && rail[1].requestLabel == "New reply")
        precondition(AttentionItem.notifications([reply],since:3,acknowledged:["c":reply.eventID],keepOpenRequests:true).isEmpty)
        var grokRow: [String:Any] = ["id":"sample","title":"Test thread","notificationsEnabled":false,"lastActivityAt":4000.0]
        for field in ["hasUnread","unreadCount","unreadThreadCount"] {
            var unreadRow = grokRow
            unreadRow[field] = field == "hasUnread" ? true as Any : 1 as Any
            let rows = GrokStatus.chats(from:[unreadRow])
            precondition(rows.count == 1 && rows[0].status == "Unread reply" && !rows[0].allowsBanner)
        }
        precondition(GrokStatus.chats(from:[grokRow]).isEmpty)
        grokRow["isHiddenFromSidebar"] = true
        grokRow["hasUnread"] = true
        precondition(GrokStatus.chats(from:[grokRow]).isEmpty)
        print("PASS muted Grok conversation remains in rail across unread indicators and clears after reading")
        let chat = UUID().uuidString
        for (id,url) in [(chat,"codex://threads/" + chat),("local_"+chat,"claude://code/continue?session=local_"+chat),
                         ("grok-"+chat,"grokbot://app/v1/agent?id="+chat),("cursor-"+chat,"cursor://anysphere.cursor-deeplink/agent?id="+chat)] {
            let item = AttentionItem(id:id,name:"Fixture",status:"Needs input",activity:1)
            precondition(item.agent.url?.absoluteString == url)
        }
        let rollout = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        func json(_ data:Any) -> String { String(decoding:try! JSONSerialization.data(withJSONObject:data),as:UTF8.self) }
        func question(_ events:[[String:Any]]) -> String? {
            try! events.map { json(["payload":$0]) }.joined(separator:"\n").write(to:rollout,atomically:true,encoding:.utf8)
            return AttentionItem.pendingQuestion(at:rollout,turn:"t")
        }
        let ask: [String:Any] = ["type":"function_call","name":"request_user_input_async","call_id":"c",
                                "arguments":json(["questions":[["title":"Approve the outline?"],["title":"Publish?"]]])]
        let received = ["type":"function_call_output","call_id":"c","output":"Queued"]
        func answer(_ index:Int) -> [String:Any] {
            let key = json(["request_user_input_async","c",index])
            return ["type":"message","role":"user","content":[["text":"<send_user_message_question_reply>" +
                    json([["questionItemId":key,"answer":"Yes"]]) + "</send_user_message_question_reply>"]]]
        }
        precondition(question([ask,received]) == "Approve the outline?")
        precondition(question([ask,received,answer(0)]) == "Publish?")
        precondition(question([ask,received,answer(0),answer(1)]) == nil)
        precondition(question([ask,received,["type":"task_complete"]]) == nil)
        var blocking = ask
        blocking["name"] = "request_user_input"
        precondition(question([blocking]) == "Approve the outline?")
        precondition(question([blocking,received]) == nil)
        try! FileManager.default.removeItem(at:rollout)
        print("PASS new replies, persistent input requests, historical and acknowledged reply filtering, all four conversation routes, blocking and async question resolution")
        let now = Date(timeIntervalSince1970:1_750_000_000)
        let windows = ClaudeUsage.decode([
            "five_hour":["utilization":90.0],
            "seven_day":["utilization":79.0,"resets_at":"2026-12-13T18:59:59.708315+00:00"],
            "limits":[["scope":["model":["display_name":"Fable"]],"group":"weekly","percent":99.0]]
        ],reported:now)
        precondition(UsageWindow.overview(windows,now:now)?.remaining == 10)
        precondition(windows[1].resets != nil && windows[2].scope == "Fable")
        precondition(UsageWindow.overview([windows[1],windows[2]],now:now)?.remaining == 21)
        let providerHome = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let settings = providerHome.appendingPathComponent(".gemini/settings.json")
        precondition(!BudgetProvider.gemini.detected(home:providerHome,installed:{ _ in false }))
        precondition(BudgetProvider.gemini.detected(home:providerHome,installed:{ $0 == "com.google.GeminiMacOS" }))
        try! FileManager.default.createDirectory(at:settings.deletingLastPathComponent(),withIntermediateDirectories:true)
        try! Data("{}".utf8).write(to:settings)
        precondition(BudgetProvider.gemini.detected(home:providerHome,installed:{ _ in false }))
        try! FileManager.default.removeItem(at:providerHome)
        print("PASS provider detection for absent Gemini, desktop installation, and CLI configuration")
        #if !ASIDE_BACKGROUND
        let state = State(pinDefaults:UserDefaults(suiteName:"local.siderail.fixture.overview")!)
        state.pins = [:]
        state.windows = (1...11).map { n in
            Entry(id:"w\(n)",name:"Sample \(n)",detail:"Fixture",symbol:"macwindow",
                  pin:Pin(bundle:"local.siderail.windowfixture",appName:"Fixture",title:"Sample \(n)",document:nil),
                  element:AXUIElementCreateApplication(Int32(n))) {}
        }
        state.displays = [Entry(id:"display-0",name:"Main",detail:"",symbol:"display") {}]
        precondition(state.rows.count == 11)
        precondition(state.numbered.compactMap(\.slot) == State.slotOrder)
        precondition(state.numbered[9].entry.id == "w10" && state.numbered[9].slot == 0)
        state.assign(state.windows[3],slot:1)
        precondition(state.numbered.first?.entry.id == "w4" && Set(state.rows.map(\.id)).count == 11)
        let saved = state.numbered.first!.pinKey!
        let original = state.windows
        state.assign(original[7],slot:2)
        // The same window survives a tab/title change, even if a different window has its old title.
        var renamed = original[3]
        renamed = Entry(id:renamed.id,name:"New tab",detail:renamed.detail,symbol:renamed.symbol,
                        pin:Pin(bundle:renamed.pin!.bundle,appName:"Fixture",title:"New tab"),
                        element:renamed.element) {}
        state.windows[3] = renamed
        state.refreshPinIdentities()
        precondition(state.numbered.first?.entry.name == "New tab" && state.pins[saved]?.title == "New tab")
        state.windows = [original[7],original[5]]
        state.refreshPinIdentities()
        precondition(state.numbered.map { $0.entry.id } == ["w6","w8"])
        precondition(state.pins[saved]?.title == "Sample 6")
        // Older pins on a fresh launch have only saved metadata. Resolve the specific sibling first.
        state.livePins = [:]
        state.pins[saved]?.title = "Previously closed tab"
        state.refreshPinIdentities()
        precondition(state.numbered.map { $0.entry.id } == ["w6","w8"])
        state.windows = [original[7]]
        state.refreshPinIdentities()
        precondition(state.numbered.first?.entry.id == "pin-" + String(saved))
        precondition(state.numbered[1].entry.id == "w8")
        state.windows += [original[3]]
        state.refreshPinIdentities()
        precondition(state.numbered.map { $0.entry.id } == ["w4","w8"])
        state.windows = original
        print("PASS pinned tab rename, same-app handoff, protected sibling pins, saved-pin recovery and waking an empty slot")
        state.pins = [:]
        state.livePins = [:]
        for i in [1,2,4,5,6] { state.pins[i] = original[i-1].pin }
        state.pins[3] = Pin(bundle:"closed.fixture", appName:"Closed",title:"Offline",document:nil)
        precondition(state.numbered[5].entry.id == "w6" && state.numbered[2].entry.id == "pin-3")
        precondition(state.numbered.compactMap(\.slot) == State.slotOrder)
        state.pins = [:]
        state.windows = []
        state.apps = [Entry(id:"app-1",name:"Fixture",detail:"",symbol:"app") {}]
        precondition(state.rows.isEmpty)
        state.query = "fixture"
        precondition(state.rows.count == 1 && state.rows[0].id == "app-1")
        state.query = "/window fixture"
        precondition(state.rows.isEmpty)
        print("PASS automatic ⌘1–0, pin identity and placement, closed pins, no app fallback, single-display omission, historical replies, new replies, pending input, dismiss and renotify.")
        #endif
    }
}
