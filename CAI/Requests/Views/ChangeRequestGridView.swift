import SwiftUI

/// The board view for Requests — the already-fetched, already-filtered list grouped by
/// status into side-by-side columns that reflow with the width (e.g. the sidebar
/// collapsing). Always shows all four of trm's own Kanban columns, even empty ones, so
/// the board keeps its shape; plus an "Other" column only when a non-standard status is
/// present. Approved (merging) and failed requests show under In progress, with their pill. Ported from trm-ios and restyled: hairline-bordered columns, no card shadows
/// (P13 keeps everything around the stage rail quiet).
struct ChangeRequestGridView: View {
    let requests: [ChangeRequest]
    /// Cards being saved, shown in the column they were dropped on.
    var moving: [String: ChangeRequestStatus] = [:]
    /// A card dropped on a status column (id, new status), as the web's board allows.
    var onMove: ((String, ChangeRequestStatus) -> Void)?

    private enum ColumnKey: Hashable {
        case status(ChangeRequestStatus)
        case other
    }

    private struct Column: Identifiable {
        let key: ColumnKey
        let title: String
        let mark: Color
        let requests: [ChangeRequest]
        var id: ColumnKey { key }
    }

    private var columns: [Column] {
        // Approved (merging) and failed show under In progress (`boardColumn`).
        let grouped = Dictionary(grouping: requests) { request -> ColumnKey in
            switch (moving[request.id] ?? request.status).boardColumn {
            case .other: return .other
            case let column: return .status(column)
            }
        }
        var result = ChangeRequestStatus.allCases.map { status in
            Column(
                key: .status(status),
                title: status.style.label,
                mark: status.style.mark,
                requests: grouped[.status(status)] ?? []
            )
        }
        if let other = grouped[.other] {
            result.append(Column(key: .other, title: "Other", mark: BFColor.neutral400, requests: other))
        }
        return result
    }

    /// Narrower than this, a column's title and cards break mid-word (iPad mini, Split
    /// View): the board scrolls sideways instead of squeezing.
    static let minColumnWidth: CGFloat = 140

    /// Every column the same width: an equal share of the board, never under
    /// `minColumnWidth`. A scroll view would otherwise size each one to its content.
    static func columnWidth(available: CGFloat, count: Int) -> CGFloat {
        guard count > 0 else { return minColumnWidth }
        let gaps = BFSpacing._3 * CGFloat(count - 1) + BFSpacing._4 * 2
        return max(minColumnWidth, ((available - gaps) / CGFloat(count)).rounded(.down))
    }

    var body: some View {
        GeometryReader { geo in
            let columns = self.columns
            let width = Self.columnWidth(available: geo.size.width, count: columns.count)
            ScrollView(.horizontal, showsIndicators: true) {
                HStack(alignment: .top, spacing: BFSpacing._3) {
                    ForEach(columns) { column in
                        BoardColumn(title: column.title, mark: column.mark, requests: column.requests,
                                    movingIds: Set(moving.keys), onDrop: dropHandler(for: column.key))
                            .frame(width: width)
                    }
                }
                .padding(.horizontal, BFSpacing._4)
                .padding(.vertical, BFSpacing._3)
                .frame(minHeight: geo.size.height, alignment: .top)
            }
            .scrollBounceBehavior(.basedOnSize, axes: .horizontal)
        }
        .background(BFColor.surfaceCanvas)
    }

    /// Only the real status columns take drops — "Other" has no status to set.
    private func dropHandler(for key: ColumnKey) -> ((String) -> Void)? {
        guard let onMove, case .status(let status) = key else { return nil }
        return { id in onMove(id, status) }
    }
}

private struct BoardColumn: View {
    let title: String
    let mark: Color
    let requests: [ChangeRequest]
    let movingIds: Set<String>
    let onDrop: ((String) -> Void)?
    @State private var isTargeted = false

    var body: some View {
        VStack(alignment: .leading, spacing: BFSpacing._2) {
            HStack(spacing: 6) {
                Circle().fill(mark).frame(width: 7, height: 7)
                Text(title)
                    .font(RQFont.rowTitle)
                    .foregroundStyle(.primary)
                    .lineLimit(1)
                Text("\(requests.count)")
                    .font(RQFont.meta)
                    .monospacedDigit()
                    .foregroundStyle(.secondary)
            }
            .padding(.horizontal, BFSpacing._2)
            .padding(.top, BFSpacing._2)

            if requests.isEmpty {
                Text("No requests")
                    .font(RQFont.meta)
                    .foregroundStyle(.tertiary)
                    .frame(maxWidth: .infinity, alignment: .center)
                    .padding(.vertical, BFSpacing._4)
            } else {
                ScrollView(.vertical, showsIndicators: false) {
                    LazyVStack(spacing: BFSpacing._2) {
                        ForEach(requests) { request in
                            NavigationLink(value: request.id) {
                                BoardCard(request: request, isMoving: movingIds.contains(request.id))
                            }
                            .disabled(movingIds.contains(request.id))
                            .buttonStyle(.plain)
                            .bfPointerHover()
                            .draggable(request.id) { BoardCard(request: request).frame(width: 220) }
                            .accessibilityIdentifier("requests.crRow.\(request.id)")
                        }
                    }
                    .padding(.horizontal, BFSpacing._2)
                    .padding(.bottom, BFSpacing._2)
                }
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .background(BFColor.surfaceSunken.opacity(0.5), in: RoundedRectangle(cornerRadius: BFRadius.xl, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: BFRadius.xl, style: .continuous)
                .strokeBorder(BFColor.primary, lineWidth: isTargeted ? 1.5 : 0)
        )
        .dropDestination(for: String.self) { ids, _ in
            guard let onDrop, let id = ids.first else { return false }
            onDrop(id)
            return true
        } isTargeted: { isTargeted = onDrop != nil && $0 }
    }
}

private struct BoardCard: View {
    let request: ChangeRequest
    var isMoving = false

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(request.requestNumber)
                .font(RQFont.number)
                .foregroundStyle(.secondary)
            Text(request.title)
                .font(RQFont.rowTitle)
                .foregroundStyle(.primary)
                .lineLimit(3)
                .multilineTextAlignment(.leading)
            HStack(spacing: 6) {
                // A status without a column of its own says what it is on the card.
                if request.status.hasBorrowedBoardColumn {
                    StatusPill(status: request.status)
                }
                StageRail(stage: request.stage, totalStages: request.totalStages, status: request.status)
                if let severity = request.severity, !severity.isBlank {
                    PriorityPill(text: severity)
                }
                Spacer(minLength: 4)
                OwnerBadge(name: request.createdByName, avatarURLString: request.createdByAvatarURL, showsName: false)
            }
        }
        .padding(BFSpacing._3)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(BFColor.surfaceRaised, in: RoundedRectangle(cornerRadius: BFRadius.lg, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: BFRadius.lg, style: .continuous)
                .strokeBorder(BFColor.hairline, lineWidth: 0.5)
        )
        .opacity(isMoving ? 0.55 : 1)
        .overlay {
            if isMoving {
                ProgressView()
                    .controlSize(.small)
                    .accessibilityLabel("Moving")
            }
        }
        .animation(.easeInOut(duration: 0.15), value: isMoving)
    }
}
