import AppKit

@MainActor enum NoteStyle {
    typealias Attributes = [NSAttributedString.Key:Any]
    static func attributes(_ color:Int, _ scale:CGFloat, size:Int = 21,
                           bold:Bool = false, italic:Bool = false, underline:Bool = false) -> Attributes {
        var font = NSFont.systemFont(ofSize:CGFloat(size)*scale,weight:bold ? .bold : .regular)
        if italic { font = NSFontManager.shared.convert(font,toHaveTrait:.italicFontMask) }
        var result:Attributes = [.font:font,.foregroundColor:CanvasView.colors[color]]
        if underline { result[.underlineStyle] = NSUnderlineStyle.single.rawValue }
        return result
    }

    static func run(_ attrs:Attributes,_ range:NSRange,_ scale:CGFloat) -> NoteRun {
        let font = attrs[.font] as? NSFont ?? NSFont.systemFont(ofSize:21*scale)
        let traits = NSFontManager.shared.traits(of:font)
        let size = Int((font.pointSize/scale).rounded())
        return NoteRun(start:range.location,length:range.length,size:[27,34].contains(size) ? size : 21,
                       bold:traits.contains(.boldFontMask),italic:traits.contains(.italicFontMask),
                       underline:(attrs[.underlineStyle] as? Int ?? 0) != 0)
    }

    static func runs(_ value:NSAttributedString,_ scale:CGFloat) -> [NoteRun]? {
        var result = [NoteRun]()
        value.enumerateAttributes(in:NSRange(location:0,length:value.length)) { attrs,range,_ in
            let r = run(attrs,range,scale)
            if r.size != 21 || r.bold || r.italic || r.underline { result.append(r) }
        }
        return result.isEmpty ? nil : result
    }

    static func render(_ item:CanvasItem,_ scale:CGFloat = 1) -> NSMutableAttributedString {
        let value = NSMutableAttributedString(string:item.text,attributes:attributes(item.color,scale))
        for r in item.styles ?? [] where r.start >= 0 && r.length > 0 && r.start <= value.length &&
            r.length <= value.length-r.start && [21,27,34].contains(r.size) {
            value.setAttributes(attributes(item.color,scale,size:r.size,bold:r.bold,italic:r.italic,underline:r.underline),
                                range:NSRange(location:r.start,length:r.length))
        }
        return value
    }
}

@MainActor final class NoteEditor:NSTextView {
    override func acceptsFirstMouse(for event:NSEvent?) -> Bool { true }
    override func mouseDown(with event:NSEvent) {
        if event.clickCount >= 2 {
            window?.makeFirstResponder(self)
            selectAll(nil)
        } else {
            super.mouseDown(with:event)
        }
    }

    var colorIndex = 0
    var scale:CGFloat = 1
    private var plain:NoteStyle.Attributes { NoteStyle.attributes(colorIndex,scale) }
    private var source:NSString { string as NSString }
    private var caret:Int { selectedRange().location }
    private var line:NSRange { source.lineRange(for:NSRange(location:caret,length:0)) }

    func toggle(_ key:String) {
        let range = selectedRange()
        let path:WritableKeyPath<NoteRun,Bool> = key == "b" ? \.bold : key == "i" ? \.italic : \.underline
        var enabled:Bool?
        func changed(_ attrs:NoteStyle.Attributes) -> NoteStyle.Attributes? {
            var r = NoteStyle.run(attrs,range,scale)
            guard r.size == 21 else { return nil }
            if enabled == nil { enabled = !r[keyPath:path] }
            r[keyPath:path] = enabled!
            return NoteStyle.attributes(colorIndex,scale,bold:r.bold,italic:r.italic,underline:r.underline)
        }
        if range.length == 0 {
            if let attrs = changed(typingAttributes) { typingAttributes = attrs }
            return
        }
        let old = attributedString().attributedSubstring(from:range)
        let replacement = NSMutableAttributedString(attributedString:old)
        old.enumerateAttributes(in:NSRange(location:0,length:old.length)) { attrs,part,_ in
            if let style = changed(attrs) { replacement.setAttributes(style,range:part) }
        }
        if enabled != nil { replace(range,with:replacement,selection:range) }
    }

    // Keep an automatic conversion separate from the keystroke that triggered it.
    private func replace(_ range:NSRange,with value:NSAttributedString,selection:NSRange) {
        breakUndoCoalescing()
        if let history = undoManager, history.groupsByEvent, history.groupingLevel == 1 {
            history.endUndoGrouping()
            history.beginUndoGrouping()
        }
        guard shouldChangeText(in:range,replacementString:value.string) else { return }
        textStorage?.replaceCharacters(in:range,with:value)
        didChangeText()
        setSelectedRange(selection)
        breakUndoCoalescing()
    }

    override func insertText(_ input:Any,replacementRange range:NSRange) {
        let space = (input as? String ?? (input as? NSAttributedString)?.string) == " "
        super.insertText(input,replacementRange:range)
        guard space, !hasMarkedText(), caret-line.location <= 3 else { return }
        let prefix = NSRange(location:line.location,length:caret-line.location)
        let token = source.substring(with:prefix)
        switch token {
        case "# ","## ":
            let style = NoteStyle.attributes(colorIndex,scale,size:token == "# " ? 34 : 27,bold:true)
            let rest = NSRange(location:caret,length:NSMaxRange(line)-caret)
            guard Self.pattern.firstMatch(in:string,options:.anchored,range:rest) == nil else { return }
            let title = NSAttributedString(string:source.substring(with:rest),attributes:style)
            replace(line,with:title,selection:NSRange(location:prefix.location,length:0))
            typingAttributes = style
        case "- ","1 ":
            let marker = Self.marker(depth:0,number:token == "1 " ? 1 : nil)
            changeList(prefix,marker:marker)
        default: break
        }
    }

    // An en space distinguishes generated markers from ordinary pasted "1. " text.
    private static let pattern = try! NSRegularExpression(pattern:"^(\u{2003}*)(•|[0-9]+\\.)\u{2002}",options:.anchorsMatchLines)
    private static func marker(depth:Int,number:Int?) -> String {
        String(repeating:"\u{2003}",count:depth) + (number.map { "\($0)." } ?? "•") + "\u{2002}"
    }
    private func markerOnLine() -> NSTextCheckingResult? {
        Self.pattern.firstMatch(in:string,options:.anchored,range:line)
    }

    private func changeList(_ target:NSRange,marker:String) {
        // Limit edits and Undo snapshots to this list, even in a long note.
        var block = source.lineRange(for:target)
        func isItem(_ range:NSRange) -> Bool {
            Self.pattern.firstMatch(in:string,options:.anchored,range:range) != nil
        }
        while block.location > 0 {
            let previous = source.lineRange(for:NSRange(location:block.location-1,length:0))
            guard isItem(previous) else { break }
            block = NSUnionRange(block,previous)
        }
        while NSMaxRange(block) < source.length {
            let next = source.lineRange(for:NSRange(location:NSMaxRange(block),length:0))
            guard isItem(next) else { break }
            block = NSUnionRange(block,next)
        }
        let replacement = NSMutableAttributedString(attributedString:attributedString().attributedSubstring(from:block))
        let local = NSRange(location:target.location-block.location,length:target.length)
        replacement.replaceCharacters(in:local,with:NSAttributedString(string:marker,attributes:plain))
        let text = replacement.string as NSString
        // A list shortcut typed before an existing heading converts the whole line to body text.
        if !marker.isEmpty {
            let item = text.lineRange(for:NSRange(location:local.location+marker.utf16.count,length:0))
            replacement.enumerateAttributes(in:item) { attrs,part,_ in
                if NoteStyle.run(attrs,part,scale).size != 21 { replacement.setAttributes(plain,range:part) }
            }
        }
        var position = max(target.location+(marker as NSString).length,caret+(marker as NSString).length-target.length)
        var counters = [Int:Int]()
        var previousEnd = 0
        var delta = 0
        for match in Self.pattern.matches(in:text as String,range:NSRange(location:0,length:text.length)) {
            if match.range.location != previousEnd { counters.removeAll() }
            previousEnd = NSMaxRange(text.lineRange(for:match.range))
            let depth = match.range(at:1).length
            counters = counters.filter { $0.key <= depth }
            let digits = match.range(at:2)
            if text.substring(with:digits) == "•" { counters[depth] = nil; continue }
            counters[depth,default:0] += 1
            let value = "\(counters[depth]!)."
            if text.substring(with:digits) != value {
                let r = NSRange(location:digits.location+delta,length:digits.length)
                replacement.replaceCharacters(in:r,with:value)
                let shift = value.utf16.count-r.length
                if block.location+r.location < position { position += shift }
                delta += shift
            }
        }
        replace(block,with:replacement,selection:NSRange(location:position,length:0))
        typingAttributes = plain
    }

    func command(_ action:Selector) -> Bool {
        let enter = action == #selector(insertNewline(_:))
        let indent = action == #selector(insertTab(_:))
        let outdent = action == #selector(insertBacktab(_:))
        let back = action == #selector(deleteBackward(_:))
        if (back || action == #selector(deleteForward(_:))), selectedRange().length > 0,
           Self.pattern.firstMatch(in:string,options:.withoutAnchoringBounds,range:selectedRange()) != nil {
            changeList(selectedRange(),marker:"")
            return true
        }
        guard enter || indent || outdent || back else { return false }
        guard let match = markerOnLine() else {
            if enter, NoteStyle.run(typingAttributes,selectedRange(),scale).size != 21 {
                let start = selectedRange().location
                let rest = source.lineRange(for:selectedRange())
                let tail = NSMaxRange(selectedRange())
                let text = "\n" + source.substring(with:NSRange(location:tail,length:NSMaxRange(rest)-tail))
                replace(NSRange(location:start,length:NSMaxRange(rest)-start),
                        with:NSAttributedString(string:text,attributes:plain),selection:NSRange(location:start+1,length:0))
                typingAttributes = plain
                return true
            }
            return false
        }
        let end = NSMaxRange(match.range)
        guard caret >= end else { return false }
        let depth = match.range(at:1).length
        let number = source.substring(with:match.range(at:2)) == "•" ? nil : 1
        if back && (caret != end || selectedRange().length > 0) { return false }
        let content = source.substring(with:NSRange(location:end,length:NSMaxRange(line)-end))
        if enter && !content.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            changeList(selectedRange(),marker:"\n"+Self.marker(depth:depth,number:number))
        } else {
            let next = depth + (indent ? 1 : -1)
            changeList(match.range,marker:next < 0 ? "" : Self.marker(depth:next,number:number))
        }
        return true
    }
}
