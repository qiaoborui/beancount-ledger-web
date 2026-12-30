#if os(iOS)
import UIKit

// What a posting's 成本与价格 sheet holds, in UIKit: how it is priced, and the
// amount with its currency. It is a system form, in the system's own colours.

/// `Picker(...).pickerStyle(.segmented)` in a form's row.
struct LedgerUIFormPicker: LedgerUIFormContent {
    var label: String
    var titles: [String]
    var chosen: Int
    var side: CGFloat = 20
    var choose: LedgerUIFormAction<Int>

    func makeContentView() -> any UIView & UIContentView { PickerView(self) }

    private final class PickerView: LedgerUIFormContentView<LedgerUIFormPicker> {
        private let segments = UISegmentedControl()

        override func build() {
            segments.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.choose.run(segments.selectedSegmentIndex)
            }, for: .valueChanged)
            pin(segments, NSDirectionalEdgeInsets(top: 15, leading: content.side, bottom: 15, trailing: content.side))
        }

        override func fill() {
            segments.accessibilityLabel = content.label
            if (0..<segments.numberOfSegments).map({ segments.titleForSegment(at: $0) }) != content.titles.map(Optional.some) {
                segments.removeAllSegments()
                for (index, title) in content.titles.enumerated() { segments.insertSegment(withTitle: title, at: index, animated: false) }
            }
            if segments.selectedSegmentIndex != content.chosen { segments.selectedSegmentIndex = content.chosen }
        }
    }
}

/// An amount, and its currency at the row's end.
struct LedgerUIFormMoney: LedgerUIFormContent {
    var amount: String
    var currency: String
    /// Shown while no currency is written.
    var usual: String
    var write: LedgerUIFormAction<String>
    var name: LedgerUIFormAction<String>

    func makeContentView() -> any UIView & UIContentView { MoneyView(self) }

    private final class MoneyView: LedgerUIFormContentView<LedgerUIFormMoney>, LedgerUIFormWriting, UITextFieldDelegate {
        private let amount = UITextField()
        private let currency = UITextField()
        var writing: UIView? { [amount, currency].first { $0.isFirstResponder } }

        override func build() {
            for field in [amount, currency] {
                field.delegate = self
                field.autocorrectionType = .no
                field.textColor = .label
                // The caret is the system's, not the app's tint.
                field.tintColor = .systemBlue
            }
            amount.keyboardType = .decimalPad
            amount.placeholder = String(localized: "金额")
            amount.accessibilityLabel = String(localized: "金额")
            amount.setContentHuggingPriority(.defaultLow - 1, for: .horizontal)
            amount.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
            currency.autocapitalizationType = .allCharacters
            currency.textAlignment = .right
            currency.accessibilityLabel = String(localized: "币种")
            amount.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.write.run(amount.text ?? "")
            }, for: .editingChanged)
            currency.addAction(UIAction { [weak self] _ in
                guard let self else { return }
                content.name.run(currency.text ?? "")
            }, for: .editingChanged)
            let row = LedgerUI.stack([amount, currency], axis: .horizontal, spacing: 8, alignment: .center)
            currency.widthAnchor.constraint(equalToConstant: 90).isActive = true
            pin(row, NSDirectionalEdgeInsets(top: 15, leading: 20, bottom: 15, trailing: 20), least: 22 + 1 / 3)
        }

        override func fill() {
            let body = UIFont.preferredFont(forTextStyle: .body)
            amount.font = .monospacedDigitSystemFont(ofSize: body.pointSize, weight: .regular)
            currency.font = body
            currency.placeholder = content.usual
            rebind()
        }

        override func rebind() {
            // Setting the same words would move the caret and end a word half typed.
            if amount.markedTextRange == nil, amount.text != content.amount { amount.text = content.amount }
            if currency.markedTextRange == nil, currency.text != content.currency { currency.text = content.currency }
        }

        func textFieldShouldReturn(_ textField: UITextField) -> Bool {
            textField.resignFirstResponder()
            return true
        }
    }
}
#endif
