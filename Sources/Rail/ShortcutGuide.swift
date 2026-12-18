import AppKit
import SwiftUI

/// Only actions recognized by Swallow reach the guide. Never collect typed text.
enum GuideAction: Hashable {
    case rail, back, slot, direct, up, down, confirm, alongside, split, directSplit
    case bold, italic, underline, canvas, erase, undo, redo, sheet, tear, shortcuts
}

@MainActor final class GuideLights: ObservableObject {
    @Published private(set) var action: GuideAction?
    @Published private(set) var numbers: [Int] = []
    private var reset: DispatchWorkItem?

    func flash(_ action: GuideAction, numbers:[Int] = []) {
        reset?.cancel()
        self.numbers = numbers
        self.action = action
        let work = DispatchWorkItem { [weak self] in
            self?.action = nil
            self?.numbers = []
        }
        reset = work
        DispatchQueue.main.asyncAfter(deadline:.now()+0.55,execute:work)
    }
}

struct ShortcutGuide: View {
    @ObservedObject var lights: GuideLights
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private func section(_ title:String,_ symbol:String) -> some View {
        Label(title,systemImage:symbol)
            .font(.system(size:12,weight:.semibold))
            .foregroundStyle(.secondary)
            .padding(.bottom,3)
    }

    private func hint(_ title:String,_ keys:String) -> some View {
        HStack(spacing:3) {
            Text(title).font(.system(size:12,weight:.medium))
            Spacer(minLength:2)
            Text(keys).font(.system(size:11,weight:.medium,design:.rounded))
                .padding(.horizontal,6).frame(height:19)
                .background(.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:5))
        }.frame(maxWidth:.infinity).accessibilityElement(children:.combine)
    }

    private func row(_ action:GuideAction,_ title:String,_ keys:String...) -> some View {
        let active = lights.action == action || (action == .up && lights.action == .down)
        return HStack(spacing:4) {
            Text(title).font(.system(size:13,weight:.medium))
                .foregroundStyle(active ? Color.accentColor : Color.primary)
            Spacer(minLength:6)
            ForEach(keys.indices,id:\.self) { i in
                let token = keys[i]
                if token == "then" || token == "or" {
                    Text(token).font(.system(size:11)).foregroundStyle(.secondary)
                } else {
                    let lit = active && !(token == "↑" && lights.action == .down || token == "↓" && lights.action == .up)
                    let digit = token == "2" ? 1 : 0
                    let number = token == "1–0" || token == "1" || token == "2"
                    let value = active && number && lights.numbers.indices.contains(digit) ? String(lights.numbers[digit]) : token
                    Text(value)
                        .font(.system(size:12,weight:.medium,design:.rounded)).monospacedDigit()
                        .padding(.horizontal,5).frame(minWidth:token == "1–0" ? 33 : 23,minHeight:21)
                        .foregroundStyle(lit ? Color.white : Color.primary)
                        .background(lit ? Color.accentColor : Color.primary.opacity(0.055),in:RoundedRectangle(cornerRadius:6))
                        .overlay(RoundedRectangle(cornerRadius:6).strokeBorder(Color.primary.opacity(0.08),lineWidth:0.6))
                }
            }
        }
        .frame(height:24)
        .accessibilityElement(children:.combine)
    }

    var body: some View {
        VStack(alignment:.leading,spacing:2) {
            HStack {
                Text("Keyboard shortcuts").font(.system(size:16,weight:.semibold))
                Spacer()
                Button(action:close) {
                    Image(systemName:"xmark").font(.system(size:11,weight:.semibold))
                        .foregroundStyle(.secondary).frame(width:24,height:24)
                        .background(.primary.opacity(0.06),in:Circle())
                }.buttonStyle(.plain).accessibilityLabel("Close shortcuts").help("Close  Esc")
            }.padding(.bottom,9)
            section("Windows","macwindow")
            row(.rail,"Show windows","⌘")
            row(.back,"Previous window","Left ⌘","then","Left ⌘")
            row(.slot,"Switch window","Left ⌘","then","1–0")
            row(.direct,"Direct switch","Right ⌘","1–0")
            row(.up,"Move selection","↑","or","↓")
            row(.confirm,"Open selection","Return")
            row(.alongside,"Bring alongside","Left ⌘","then","⇧","1")
            row(.split,"Quick Split","Left ⌘","then","⇧","1","then","2")
            row(.directSplit,"Direct split","Right ⌘","1","then","2")
            Text("Hold ⇧ for one or two numbers. Release after one to bring that window alongside.")
                .font(.system(size:11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                .padding(.top,3)
            Divider().padding(.vertical,6)
            section("Canvas","pencil.tip")
            row(.canvas,"Toggle Canvas","Left ⌘","then","C")
            row(.erase,"Toggle eraser","E")
            row(.undo,"Undo","⌘","Z")
            row(.redo,"Redo","⇧","⌘","Z")
            row(.sheet,"New sheet","⌘","N")
            row(.bold,"Bold","⌘","B")
            row(.italic,"Italic","⌘","I")
            row(.underline,"Underline","⌘","U")
            HStack(spacing:18) {
                hint("Bullets","- Space")
                hint("Numbers","1 Space")
            }
            HStack(spacing:18) {
                hint("Title","# Space")
                hint("Subtitle","## Space")
            }
            HStack(spacing:18) {
                hint("Indent","Tab")
                hint("Outdent","⇧ Tab")
            }
            Divider().padding(.vertical,6)
            section("Tear Off","rectangle.on.rectangle")
            row(.tear,"Pick a pane","⌥","Space")
            Text("Click a pane or drag to crop.")
                .font(.system(size:11)).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            Divider().padding(.vertical,6)
            row(.shortcuts,"This guide","Left ⌘","then","?")
        }
        .padding(18).frame(width:348)
        .animation(reduceMotion ? nil : .easeOut(duration:0.10),value:lights.action)
    }
}

@MainActor final class ShortcutPanel: NSPanel {
    let lights = GuideLights()
    override var canBecomeKey: Bool { false }
    override var canBecomeMain: Bool { false }

    init(availableHeight:CGFloat,close:@escaping () -> Void) {
        super.init(contentRect:.zero,styleMask:[.borderless,.nonactivatingPanel],backing:.buffered,defer:false)
        title = "Swallow keyboard shortcuts"
        isReleasedWhenClosed = false
        isOpaque = false
        backgroundColor = .clear
        level = .init(rawValue:NSWindow.Level.floating.rawValue+1)
        hidesOnDeactivate = false
        appearance = NSAppearance(named:.aqua)
        collectionBehavior = [.canJoinAllSpaces,.fullScreenAuxiliary,.ignoresCycle]
        let guide = ShortcutGuide(lights:lights,close:close)
        let size = NSHostingView(rootView:guide).fittingSize
        let height = min(ceil(size.height),availableHeight)
        let content = Group {
            if size.height > height { ScrollView { guide } }
            else { guide }
        }.frame(width:size.width,height:height).glass(22)
        setContentSize(NSSize(width:size.width,height:height))
        contentView = NSHostingView(rootView:content)
    }

    static func origin(rail:NSRect,edge:RailEdge,size:NSSize,area:NSRect) -> NSPoint {
        let left = rail.minX-size.width-8, right = rail.maxX+8
        let x:CGFloat
        if edge == .bottom { x = right+size.width <= area.maxX ? right : left }
        else { x = edge == .left ? right : left }
        let y = edge == .bottom ? rail.minY : rail.maxY-size.height
        return NSPoint(x:max(area.minX,min(x,area.maxX-size.width)),y:max(area.minY,min(y,area.maxY-size.height)))
    }
}
