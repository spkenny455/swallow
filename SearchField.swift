import AppKit
import SwiftUI

struct WorkspaceSearchField: NSViewRepresentable {
    @Binding var text: String
    let placeholder: String
    func makeCoordinator() -> Coordinator { Coordinator(self) }
    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: WorkspaceSearchField
        init(_ parent: WorkspaceSearchField) { self.parent = parent }
        func controlTextDidChange(_ obj: Notification) {
            if let field = obj.object as? NSTextField { parent.text = field.stringValue }
        }
    }
    final class Field: NSTextField {
        override func performKeyEquivalent(with event: NSEvent) -> Bool {
            if event.modifierFlags.intersection([.command,.option,.control,.shift]) == [.command], let editor = currentEditor() {
                switch event.charactersIgnoringModifiers {
                case "a": editor.selectAll(nil)
                case "c": editor.copy(nil)
                case "x": editor.cut(nil)
                case "v": editor.paste(nil)
                default: return super.performKeyEquivalent(with:event)
                }
                return true
            }
            return super.performKeyEquivalent(with:event)
        }
        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            DispatchQueue.main.async { [weak self] in
                guard let self,let window = self.window else { return }
                window.makeFirstResponder(self)
            }
        }
    }
    func makeNSView(context: Context) -> Field {
        let field = Field()
        field.identifier = NSUserInterfaceItemIdentifier("workspaceSearch")
        field.delegate = context.coordinator
        field.isBordered = false
        field.drawsBackground = false
        field.focusRingType = .none
        field.font = .systemFont(ofSize:17)
        field.lineBreakMode = .byTruncatingTail
        field.maximumNumberOfLines = 1
        return field
    }
    func updateNSView(_ field: Field, context: Context) {
        context.coordinator.parent = self
        field.placeholderString = placeholder
        if field.stringValue != text { field.stringValue = text }
    }
}
