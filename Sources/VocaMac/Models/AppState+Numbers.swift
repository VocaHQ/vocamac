// AppState+Numbers.swift
// VocaMac
//
// How dictated numbers are written, as one choice over two stored settings.

extension AppState {
    /// How dictated numbers are written; see `numbersAsDigitsChoice`.
    var numberWriting: NumberWriting {
        get {
            switch numbersAsDigitsChoice {
            case nil: return .automatic
            case true?: return .digits
            case false?: return numbersSpelledOut ? .spelledOut : .words
            }
        }
        set {
            numbersSpelledOut = newValue == .spelledOut
            switch newValue {
            case .automatic: numbersAsDigitsChoice = nil
            case .digits: numbersAsDigitsChoice = true
            case .words, .spelledOut: numbersAsDigitsChoice = false
            }
        }
    }
}
