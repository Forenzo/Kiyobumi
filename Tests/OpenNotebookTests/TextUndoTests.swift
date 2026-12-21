import XCTest
import AppKit
import QuartzCore
@testable import OpenNotebook

final class TextUndoTests: XCTestCase {
    @MainActor
    private func drainAppKitCycle(until condition: () -> Bool) {
        let deadline = Date().addingTimeInterval(0.5)
        while !condition() && Date() < deadline {
            autoreleasepool {
                CATransaction.flush()
                RunLoop.main.run(mode: .default, before: Date().addingTimeInterval(0.01))
            }
        }
    }

    @MainActor
    func testNativeTypingUndoRedoAndIsolation() {
        _ = NSApplication.shared
        for view in [CanvasTextView(frame: .zero), ShadedCellTextView(frame: .zero)] as [UndoSafeTextView] {
            view.isEditable = true
            view.allowsUndo = true
            let manager = view.textUndoManager
            manager.groupsByEvent = false
            manager.beginUndoGrouping()
            view.insertText("Hello", replacementRange: NSRange(location: 0, length: 0))
            view.breakUndoCoalescing()
            manager.endUndoGrouping()
            XCTAssertEqual(view.string, "Hello")
            XCTAssertTrue(manager.canUndo)
            manager.undo()
            XCTAssertEqual(view.string, "")
            manager.redo()
            XCTAssertEqual(view.string, "Hello")
            view.resetTextUndo()
            XCTAssertFalse(manager.canUndo)
            XCTAssertFalse(manager.canRedo)
        }
    }

    @MainActor
    func testDetachedEditorCannotLeaveUndoTargetsInWindow() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        let survivor = CanvasTextView(frame: .zero)
        weak var weakRemoved: ShadedCellTextView?
        let manager: UndoManager
        autoreleasepool {
            var removed: ShadedCellTextView? = ShadedCellTextView(frame: .zero)
            weakRemoved = removed
            manager = removed!.textUndoManager
            XCTAssertFalse(manager === survivor.textUndoManager)
            window.contentView!.addSubview(removed!)
            XCTAssertFalse(removed!.undoManager === window.undoManager)
            removed!.allowsUndo = true
            manager.groupsByEvent = false
            manager.beginUndoGrouping()
            removed!.insertText("Cell", replacementRange: NSRange(location: 0, length: 0))
            removed!.breakUndoCoalescing()
            manager.endUndoGrouping()
            removed!.detachTextUndo()
            XCTAssertTrue(removed!.isUndoDetached)
            XCTAssertNil(removed!.undoManager)
            removed!.removeFromSuperview()
            removed = nil
        }
        // Keep window and manager alive; AppKit display cycle and autorelease
        // pool must release the detached editor completely.
        drainAppKitCycle { weakRemoved == nil }
        XCTAssertNil(weakRemoved)
        XCTAssertFalse(manager.canUndo)
        XCTAssertFalse(manager.canRedo)
        XCTAssertFalse(window.undoManager?.canUndo ?? false)
        manager.undo() // Must be harmless even if the old manager is retained.
        window.close()
    }

    @MainActor
    func testDetachedCanvasTextViewDeallocatesAndDisablesFutureUndo() {
        _ = NSApplication.shared
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 300, height: 300),
                              styleMask: [.titled], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        weak var weakEditor: CanvasTextView?
        let manager: UndoManager
        autoreleasepool {
            let container = NSTextContainer(containerSize: NSSize(width: 240, height: 1000))
            let layout = NSLayoutManager(); layout.addTextContainer(container)
            let storage = NSTextStorage(); storage.addLayoutManager(layout)
            var editor: CanvasTextView? = CanvasTextView(frame: NSRect(x: 0, y: 0, width: 240, height: 100), textContainer: container)
            weakEditor = editor
            manager = editor!.textUndoManager
            window.contentView!.addSubview(editor!)
            editor!.isEditable = true
            editor!.allowsUndo = true
            manager.groupsByEvent = false
            manager.beginUndoGrouping()
            editor!.insertText("Canvas text", replacementRange: NSRange(location: 0, length: 0))
            editor!.breakUndoCoalescing()
            manager.endUndoGrouping()
            XCTAssertTrue(manager.canUndo)
            editor!.detachTextUndo()
            XCTAssertNil(editor!.undoManager)
            editor!.removeFromSuperview()
            editor = nil
        }
        drainAppKitCycle { weakEditor == nil }
        XCTAssertNil(weakEditor)
        XCTAssertFalse(manager.canUndo)
        XCTAssertFalse(manager.canRedo)
        manager.undo()
        window.close()
    }
}
