import SwiftUI

// MARK: - AI risk panel
// The AI risk agent's advisory assessment of a request (web detail/AIRiskPanel.js): the latest
// assessment, Reanalyse and Ask, and earlier turns. It never acts on the request, and it is
// hidden unless the tenant has the agent enabled.

struct AIRiskPanel: View {
    @ObservedObject var model: AIRiskViewModel
    var onOpenRequest: ((String) -> Void)?

    var body: some View {
        Group {
            if model.isVisible, let state = model.state {
                VStack(alignment: .leading, spacing: BFSpacing._2) {
                    HStack {
                        RQFieldLabel("AI risk assessment")
                        Spacer()
                        Label("AI-generated · advisory", systemImage: "sparkles")
                            .font(RQFont.meta)
                            .foregroundStyle(.secondary)
                    }
                    VStack(alignment: .leading, spacing: BFSpacing._3) {
                        Text("Written by an AI agent to help approvers. It never approves, rejects or changes this "
                             + "request; check its evidence before relying on it.")
                            .font(RQFont.meta)
                            .foregroundStyle(.secondary)
                        if let latest = state.latest {
                            AIAssessmentView(assessment: latest, onOpenRequest: onOpenRequest)
                        } else {
                            Text("No assessment yet. The agent assesses a request when it is submitted.")
                                .font(RQFont.body)
                                .foregroundStyle(.secondary)
                        }
                        if let pending = model.pending {
                            HStack(spacing: BFSpacing._2) {
                                ProgressView().controlSize(.small)
                                Text(pending.text).font(RQFont.meta).foregroundStyle(.secondary)
                            }
                        }
                        if let notice = model.notice {
                            HStack {
                                Text(notice).font(RQFont.meta)
                                Button("Check now") { Task { await model.checkNow() } }
                                    .font(RQFont.meta.weight(.semibold))
                                    .buttonStyle(.borderless)
                            }
                        }
                        if let error = model.error {
                            InlineErrorBanner(message: error) { model.error = nil }
                        }
                        actions
                        if !state.history.isEmpty {
                            DisclosureGroup("Earlier assessments (\(state.history.count))") {
                                ForEach(state.history) { item in
                                    VStack(alignment: .leading, spacing: 2) {
                                        HStack(spacing: BFSpacing._2) {
                                            Text(item.triggerLabel).font(RQFont.meta.weight(.semibold))
                                            if let level = item.riskLevel { AIRiskBadge(level: level) }
                                            if let date = item.createdAt {
                                                Text(date.formatted(date: .abbreviated, time: .shortened))
                                                    .font(RQFont.meta).foregroundStyle(.tertiary)
                                            }
                                        }
                                        let line = item.unavailable ? item.reason : (item.question.isEmpty ? item.summary : item.question)
                                        if !line.isEmpty {
                                            Text(line).font(RQFont.meta).foregroundStyle(.secondary).lineLimit(3)
                                        }
                                    }
                                    .padding(.vertical, 2)
                                }
                            }
                            .font(RQFont.meta)
                        }
                    }
                    .padding(BFSpacing._3)
                    .background(BFColor.surfaceRaised, in: RoundedRectangle(cornerRadius: BFRadius.lg))
                    .overlay(RoundedRectangle(cornerRadius: BFRadius.lg).stroke(BFColor.hairline))
                }
                .accessibilityIdentifier("requests.detail.aiRisk")
            }
        }
        .task { await model.load() }
        .onDisappear { model.stop() }
    }

    private var actions: some View {
        VStack(alignment: .leading, spacing: BFSpacing._2) {
            Button("Reanalyse") { Task { await model.reanalyse() } }
                .buttonStyle(.bordered)
                .disabled(model.pending != nil)
                .accessibilityIdentifier("requests.detail.aiRisk.reanalyse")
            Text("Ask the agent about this request").font(RQFont.meta).foregroundStyle(.secondary)
            HStack(alignment: .bottom, spacing: BFSpacing._2) {
                TextField("For example: what could break if this is deployed on Friday?", text: $model.question,
                          axis: .vertical)
                    .lineLimit(1...4)
                    .textFieldStyle(.roundedBorder)
                    .disabled(model.pending != nil)
                Button("Ask") { Task { await model.ask() } }
                    .buttonStyle(.borderedProminent)
                    .tint(BFColor.primary)
                    .disabled(model.question.trimmingCharacters(in: .whitespaces).isEmpty
                              || model.isQuestionTooLong || model.pending != nil)
                    .accessibilityIdentifier("requests.detail.aiRisk.ask")
            }
            if model.isQuestionTooLong {
                Text("Questions can be at most \(AIRiskViewModel.questionMaxLength) characters.")
                    .font(RQFont.meta)
                    .foregroundStyle(BFColor.statusRedText)
            }
        }
    }
}

private struct AIRiskBadge: View {
    let level: AIRiskLevel

    var body: some View {
        let style = RQStatusStyle(family: level.family, label: level.label)
        Label(level.label, systemImage: level.icon)
            .font(RQFont.pill)
            .foregroundStyle(style.text)
            .padding(.horizontal, 8)
            .padding(.vertical, 3)
            .background(style.fill, in: Capsule())
            .fixedSize()
    }
}

private struct AIAssessmentView: View {
    let assessment: RQAIAssessment
    let onOpenRequest: ((String) -> Void)?

    var body: some View {
        VStack(alignment: .leading, spacing: BFSpacing._2) {
            if !assessment.question.isEmpty {
                Text("Q: \(assessment.question)").font(RQFont.body.weight(.semibold))
            }
            if !assessment.answer.isEmpty {
                Text("Answer").font(RQFont.label).foregroundStyle(.secondary)
                Text(assessment.answer).font(RQFont.body).textSelection(.enabled)
            }
            if assessment.unavailable {
                Text("No assessment this time" + (assessment.reason.isEmpty ? "." : ": \(assessment.reason)"))
                    .font(RQFont.body)
                    .foregroundStyle(.secondary)
            } else {
                if assessment.riskLevel != nil || assessment.score != nil {
                    HStack(spacing: BFSpacing._2) {
                        if let level = assessment.riskLevel { AIRiskBadge(level: level) }
                        if let score = assessment.score {
                            Text("Score \(score.formatted())").font(RQFont.meta).monospacedDigit()
                        }
                    }
                }
                if !assessment.summary.isEmpty {
                    Text(assessment.summary).font(RQFont.body).textSelection(.enabled)
                }
                if !assessment.factors.isEmpty {
                    Text("Factors").font(RQFont.label).foregroundStyle(.secondary)
                    ForEach(assessment.factors) { factor in
                        VStack(alignment: .leading, spacing: 2) {
                            if !factor.title.isEmpty { Text(factor.title).font(RQFont.body.weight(.semibold)) }
                            if !factor.detail.isEmpty { Text(factor.detail).font(RQFont.meta).foregroundStyle(.secondary) }
                            ForEach(factor.evidence, id: \.self) { ref in evidence(ref) }
                        }
                    }
                }
                list("Recommendations", assessment.recommendations)
                list("Missing information", assessment.missingInformation)
            }
            let meta = [assessment.model, assessment.confidence.isEmpty ? "" : "\(assessment.confidence) confidence",
                        assessment.createdAt.map { $0.formatted(date: .abbreviated, time: .shortened) } ?? ""]
                .filter { !$0.isEmpty }
            if !meta.isEmpty {
                Text(meta.joined(separator: " · ")).font(RQFont.meta).foregroundStyle(.tertiary)
            }
        }
    }

    @ViewBuilder
    private func list(_ title: String, _ items: [String]) -> some View {
        if !items.isEmpty {
            Text(title).font(RQFont.label).foregroundStyle(.secondary)
            ForEach(items, id: \.self) { item in
                Label(item, systemImage: "circle.fill")
                    .labelStyle(BulletLabelStyle())
                    .font(RQFont.body)
            }
        }
    }

    @ViewBuilder
    private func evidence(_ ref: String) -> some View {
        let link = RQAIAssessmentState.evidence(ref)
        if let url = link.url {
            Link(link.label, destination: url).font(RQFont.meta)
        } else if let id = link.changeRequestId, let onOpenRequest {
            Button(link.label) { onOpenRequest(id) }.font(RQFont.meta).buttonStyle(.borderless)
        } else {
            Text(link.label).font(RQFont.meta).foregroundStyle(.secondary)
        }
    }
}

private struct BulletLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 6) {
            configuration.icon.font(.system(size: 4)).foregroundStyle(.secondary)
            configuration.title
        }
    }
}
