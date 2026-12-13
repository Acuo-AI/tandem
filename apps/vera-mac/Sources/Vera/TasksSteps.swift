import SwiftUI

struct TasksStepsView: View {
    let steps: TasksSteps
    @State private var open = false

    private typealias Look = ScheduledRunLook

    private var shown: [TasksStep] { open ? steps.steps : steps.shown }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if steps.folded > 0 { foldButton }
            VStack(alignment: .leading, spacing: 0) {
                ForEach(Array(shown.enumerated()), id: \.element.id) { index, step in
                    row(step, last: index == shown.count - 1)
                }
            }
            .padding(.top, steps.folded > 0 ? Look.stepGap : 0)
        }
        .font(.system(size: Mark.titleSize))
    }

    private var foldButton: some View {
        let title = open ? TasksSteps.hideTitle : TasksSteps.earlierTitle(steps.folded)
        return Button { open.toggle() } label: {
            HStack(spacing: 0) {
                InterfaceIconView(icon: open ? .expand : .next, size: InterfaceIconSize.mark)
                    .frame(width: Mark.size, height: Mark.size)
                    .frame(width: Look.stepText - Look.stepLead, alignment: .leading)
                    .accessibilityHidden(true)
                Text(title)
            }
            .foregroundStyle(Look.muted)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(TasksSteps.foldLabel(steps.folded, open: open))
        .accessibilityValue(open ? "Expanded" : "Collapsed")
    }

    private func row(_ step: TasksStep, last: Bool) -> some View {
        HStack(alignment: .top, spacing: 0) {
            VStack(spacing: 0) {
                TasksStepMarker(state: step.state)
                    .padding(.top, Mark.top)
                if !last {
                    Rectangle().fill(Theme.stepMarker.opacity(Mark.lineOpacity)).frame(width: Mark.line)
                        .frame(maxHeight: .infinity)
                        .padding(.vertical, Mark.gap)
                }
            }
            .frame(width: Mark.size)
            .frame(width: Look.stepText - Look.stepLead, alignment: .leading)
            .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(step.title)
                    .font(.system(size: Mark.titleSize))
                    .foregroundStyle(step.state == .upcoming || step.state == .done ? Theme.textSecondary : Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = step.detail {
                    CompanionLineText(line: detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
            .padding(.bottom, last ? 0 : Look.stepGap)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityElement(children: .combine)
        .accessibilityValue(step.spoken)
    }

    fileprivate enum Mark {
        static let size: CGFloat = 14
        static let top: CGFloat = 1
        static let gap: CGFloat = 3
        static let line: CGFloat = 1
        static let lineOpacity: Double = 0.55
        static let titleSize: CGFloat = 13
    }
}

struct TasksStepMarker: View {
    let state: TasksStep.State

    private typealias Look = ScheduledRunLook
    private let size: CGFloat = 14

    var body: some View {
        ZStack {
            switch state {
            case .current:
                Circle().stroke(Theme.cardStroke, lineWidth: 1.5)
                Circle().trim(from: 0, to: 0.3).stroke(Theme.sage, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            case .upcoming:
                Circle().strokeBorder(Theme.stepMarker, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
            case .done:
                Circle().fill(Theme.stepMarker)
                TasksStepGlyph.tick.stroke(Theme.conversationBackground, style: StrokeStyle(lineWidth: 1.6, lineCap: .round, lineJoin: .round))
            case .waiting:
                Circle().fill(Theme.stepMarker)
                TasksStepGlyph.pause.fill(Theme.conversationBackground)
            case .stopped:
                Circle().fill(Theme.stepMarker)
                TasksStepGlyph.square.fill(Theme.conversationBackground)
            case .failed:
                Circle().fill(Theme.attention)
                TasksStepGlyph.cross.stroke(Theme.conversationBackground, style: StrokeStyle(lineWidth: 1.6, lineCap: .round))
            }
        }
        .frame(width: size, height: size)
    }
}

enum TasksStepGlyph: Shape {
    case tick, pause, square, cross

    func path(in rect: CGRect) -> Path {
        let w = rect.width, h = rect.height
        var path = Path()
        switch self {
        case .tick:
            path.move(to: CGPoint(x: w * 0.29, y: h * 0.52))
            path.addLine(to: CGPoint(x: w * 0.44, y: h * 0.67))
            path.addLine(to: CGPoint(x: w * 0.72, y: h * 0.36))
        case .pause:
            path.addRoundedRect(in: CGRect(x: w * 0.33, y: h * 0.3, width: w * 0.12, height: h * 0.4), cornerSize: CGSize(width: 0.5, height: 0.5))
            path.addRoundedRect(in: CGRect(x: w * 0.55, y: h * 0.3, width: w * 0.12, height: h * 0.4), cornerSize: CGSize(width: 0.5, height: 0.5))
        case .square:
            path.addRoundedRect(in: CGRect(x: w * 0.32, y: h * 0.32, width: w * 0.36, height: h * 0.36), cornerSize: CGSize(width: 1, height: 1))
        case .cross:
            path.move(to: CGPoint(x: w * 0.35, y: h * 0.35))
            path.addLine(to: CGPoint(x: w * 0.65, y: h * 0.65))
            path.move(to: CGPoint(x: w * 0.65, y: h * 0.35))
            path.addLine(to: CGPoint(x: w * 0.35, y: h * 0.65))
        }
        return path
    }
}
