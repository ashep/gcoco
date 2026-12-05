import AppKit
import SwiftUI

/// A text field for a number in millimetres, backed by `NSTextField` because
/// SwiftUI's `TextField` can neither select its contents on click nor refuse
/// non-numeric typing.
///
/// - A click into the field selects all of it, so typing replaces the number;
///   further clicks while editing place the caret as usual. Tab selects all too.
/// - Only digits, one decimal separator (`.` or `,`) and, if `allowsNegative`,
///   a leading minus can be typed.
/// - The value is committed on Return or when focus leaves; an empty field
///   reverts to the current value.
struct NumberField: NSViewRepresentable {
    @Binding var value: Double
    var fractionDigits = 3
    var allowsNegative = false
    var alignment: NSTextAlignment = .right

    func makeNSView(context: Context) -> SelectingTextField {
        let field = SelectingTextField()
        field.formatter = NumberTextFormatter()
        field.delegate = context.coordinator
        field.font = .monospacedDigitSystemFont(ofSize: NSFont.systemFontSize, weight: .regular)
        field.lineBreakMode = .byClipping
        field.cell?.isScrollable = true
        field.setContentHuggingPriority(.defaultLow, for: .horizontal)
        field.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
        return field
    }

    func updateNSView(_ field: SelectingTextField, context: Context) {
        context.coordinator.parent = self
        let formatter = field.formatter as! NumberTextFormatter
        formatter.fractionDigits = fractionDigits
        formatter.allowsNegative = allowsNegative
        field.alignment = alignment
        field.isEnabled = context.environment.isEnabled
        // Don't overwrite what the user is typing.
        if field.currentEditor() == nil, field.objectValue as? Double != value {
            field.objectValue = value
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, NSTextFieldDelegate {
        var parent: NumberField

        init(_ parent: NumberField) { self.parent = parent }

        func controlTextDidEndEditing(_ note: Notification) {
            guard let field = note.object as? NSTextField else { return }
            if let v = field.objectValue as? Double, v != parent.value {
                parent.value = v
            }
            // Show the stored value: reverts an empty field and normalises formatting.
            field.objectValue = parent.value
        }
    }
}

final class SelectingTextField: NSTextField {
    /// Set when a click gives the field focus. The window makes the field first
    /// responder (and starts editing) before `mouseDown`, so editing state alone
    /// can't tell a focusing click from a click while already editing.
    private var focusedByClick = false

    override func becomeFirstResponder() -> Bool {
        let became = super.becomeFirstResponder()
        focusedByClick = became && NSApp.currentEvent?.type == .leftMouseDown
        return became
    }

    override func mouseDown(with event: NSEvent) {
        // Tracks the click until the mouse goes up, placing the caret.
        super.mouseDown(with: event)
        if focusedByClick {
            focusedByClick = false
            currentEditor()?.selectAll(nil)
        }
    }
}

/// Formats with the user's decimal separator, reads `.` or `,`, and refuses
/// anything but a number while typing.
final class NumberTextFormatter: Formatter {
    var fractionDigits = 3
    var allowsNegative = false

    override func string(for obj: Any?) -> String? {
        guard let v = obj as? Double else { return nil }
        return v.formatted(.number.precision(.fractionLength(0...fractionDigits)).grouping(.never))
    }

    override func getObjectValue(_ obj: AutoreleasingUnsafeMutablePointer<AnyObject?>?,
                                 for string: String,
                                 errorDescription: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        let s = string.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: ",", with: ".")
        guard let v = Double(s), v.isFinite, allowsNegative || v >= 0 else {
            // Empty or a lone "-" / ".": no value, so editing ends and the old value is shown.
            obj?.pointee = nil
            return s.isEmpty || s == "-" || s == "." || s == "-."
        }
        obj?.pointee = v as NSNumber
        return true
    }

    override func isPartialStringValid(_ partial: String,
                                       newEditingString: AutoreleasingUnsafeMutablePointer<NSString?>?,
                                       errorDescription: AutoreleasingUnsafeMutablePointer<NSString?>?) -> Bool {
        var rest = Substring(partial)
        if allowsNegative, rest.first == "-" { rest = rest.dropFirst() }
        var separators = 0
        for c in rest {
            if c == "." || c == "," {
                separators += 1
                if separators > 1 { return false }
            } else if !("0"..."9").contains(c) {
                return false
            }
        }
        return true
    }
}
