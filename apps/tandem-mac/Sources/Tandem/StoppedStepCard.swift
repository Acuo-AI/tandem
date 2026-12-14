import SwiftUI

enum StoppedStepCopy {
    static let left = "Not run"
    static let notAllowed = "Not run: not allowed"
    static let declined = "Declined, not run"
    static let unconfirmed = "Stopped before this step was confirmed. Check whether it happened."
    static let stepLabel = "Step: "

    static func line(_ reason: String, why: NativeRuleWhy? = nil) -> CompanionLine {
        switch reason {
        case NativeTaskStop.declined: return .literal(declined)
        case NativeTaskStop.unconfirmed: return .literal(unconfirmed)
        default: return .literal(rest(why))
        }
    }

    static func rest(_ why: NativeRuleWhy?) -> String {
        guard let why, RefusalCopy.label(why) == RefusalCopy.notAllowed else { return left }
        return notAllowed
    }

    static func plain(_ stop: NativeTaskStop, why: NativeRuleWhy?, places: RulePlaces, name: String?) -> String {
        var parts = [line(stop.reason, why: why).plain(name: name), stop.step]
        if stop.reason == NativeTaskStop.left, let why { parts.append(RefusalCopy.plain(why, places: places, name: name)) }
        if let earlier = stop.earlier, !earlier.isEmpty { parts.append(earlier) }
        return parts.joined(separator: "\n\n")
    }

    static func strings(name: String?) -> [String] {
        [left, notAllowed, declined, unconfirmed, stepLabel]
    }
}

struct StoppedStepView: View {
    let stop: NativeTaskStop
    let why: NativeRuleWhy?

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            CompanionLineText(line: StoppedStepCopy.line(stop.reason, why: why))
                .font(.system(size: 13))
                .foregroundStyle(Theme.textPrimary)
                .fixedSize(horizontal: false, vertical: true)
            let block = Text(verbatim: stop.step)
                .font(.system(size: 11, design: .monospaced))
                .foregroundStyle(Theme.textPrimary)
                .textSelection(.enabled)
                .frame(maxWidth: .infinity, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(10)
            Group {
                if stop.step.count > 700 || stop.step.split(separator: "\n").count > 10 {
                    ScrollView { block }.frame(height: 220)
                } else {
                    block
                }
            }
            .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(Theme.bg))
            .accessibilityLabel(StoppedStepCopy.stepLabel + stop.step)
            if stop.reason == NativeTaskStop.left, let why {
                RefusalReasonLine(why: why)
            }
            if let earlier = stop.earlier, !earlier.isEmpty {
                Text(verbatim: earlier)
                    .font(.system(size: 12))
                    .foregroundStyle(Theme.textSecondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}
