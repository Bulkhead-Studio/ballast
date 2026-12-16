import Foundation

extension Double {
    /// Formats a point value with up to two fraction digits using Swift FormatStyle.
    var pointString: String {
        formatted(.number.precision(.fractionLength(0 ... 2)).grouping(.never))
    }

    /// Compact widget label: drops trailing ".0", otherwise keeps one fraction digit.
    var widgetString: String {
        if truncatingRemainder(dividingBy: 1) == 0 {
            return Int(self).formatted(.number.grouping(.never))
        }
        return formatted(.number.precision(.fractionLength(1)).grouping(.never))
    }
}
