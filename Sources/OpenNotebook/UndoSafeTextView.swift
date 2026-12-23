import AppKit

/// Native text undo belongs to the editor, never the longer-lived window.
/// Page snapshots have their own history in PageEditorView.
@MainActor
class UndoSafeTextView: NSTextView {
    let textUndoManager = UndoManager()
    private(set) var isUndoDetached = false

    override var undoManager: UndoManager? {
        isUndoDetached ? nil : textUndoManager
    }

    func resetTextUndo() {
        breakUndoCoalescing()
        while textUndoManager.groupingLevel > 0 {
            textUndoManager.endUndoGrouping()
        }
        textUndoManager.removeAllActions()
    }

    func detachTextUndo() {
        guard !isUndoDetached else { return }
        if hasMarkedText() {
            unmarkText()
        }
        inputContext?.discardMarkedText()
        if window?.firstResponder === self {
            window?.makeFirstResponder(nil)
        }
        resetTextUndo()
        isUndoDetached = true
        allowsUndo = false
        textUndoManager.removeAllActions(withTarget: self)
        if let storage = textStorage {
            textUndoManager.removeAllActions(withTarget: storage)
        }
        textUndoManager.disableUndoRegistration()
        NSObject.cancelPreviousPerformRequests(withTarget: self)
    }
}
