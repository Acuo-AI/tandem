import SwiftUI

struct TasksStepsView: View {
    let steps: TasksSteps
    @State private var open = false

    private typealias Look = ScheduledRunLook

    private var shown: [TasksStep] { open ? steps.steps : steps.shown }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            if steps.folded > 0 { foldButton }
            VStack(alignment: .leading, spacing: Look.stepGap) {
                ForEach(shown) { step in row(step) }
            }
            .overlay(alignment: .topLeading) {
                if shown.count > 1 {
                    Rectangle().fill(Look.rule).frame(width: 1)
                        .padding(.vertical, Look.stepIcon / 2 + 2)
                        .padding(.leading, Look.stepIcon / 2)
                }
            }
            .padding(.top, steps.folded > 0 ? Look.stepGap : 0)
        }
        .font(.system(size: Look.size))
    }

    private var foldButton: some View {
        let title = open ? TasksSteps.hideTitle : TasksSteps.earlierTitle(steps.folded)
        return Button { open.toggle() } label: {
            HStack(spacing: 0) {
                InterfaceIconView(icon: open ? .expand : .next, size: InterfaceIconSize.mark)
                    .frame(width: Look.stepIcon, height: Look.stepIcon)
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

    private func row(_ step: TasksStep) -> some View {
        HStack(alignment: .top, spacing: 0) {
            marker(step)
                .frame(width: Look.stepIcon, height: Look.stepIcon)
                .background(Theme.conversationBackground)
                .padding(.top, 2)
                .frame(width: Look.stepText - Look.stepLead, alignment: .leading)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 3) {
                Text(step.title)
                    .foregroundStyle(step.state == .upcoming || step.state == .done ? Look.muted : Theme.textPrimary)
                    .fixedSize(horizontal: false, vertical: true)
                if let detail = step.detail {
                    CompanionLineText(line: detail)
                        .font(.system(size: 12))
                        .foregroundStyle(Theme.textSecondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityValue(step.spoken)
    }

    @ViewBuilder private func marker(_ step: TasksStep) -> some View {
        switch step.state {
        case .current:
            ZStack {
                Circle().stroke(Theme.cardStroke, lineWidth: 1.5)
                Circle().trim(from: 0, to: 0.3).stroke(Theme.sage, style: StrokeStyle(lineWidth: 1.5, lineCap: .round))
                    .rotationEffect(.degrees(-90))
            }
            .padding(1)
        case .upcoming:
            Circle().strokeBorder(Look.muted, style: StrokeStyle(lineWidth: 1, dash: [2, 2]))
        case .done, .waiting, .stopped, .failed:
            InterfaceIconView(icon: step.icon ?? .tick, size: Look.stepIcon)
                .foregroundStyle(step.state == .failed ? Theme.accent : step.state == .done ? Look.muted : Theme.textPrimary)
        }
    }
}
