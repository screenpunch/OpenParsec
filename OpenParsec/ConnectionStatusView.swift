import SwiftUI

// Shown over the host list while connecting and over the stream while it recovers.
struct ConnectionStatusView: View {
	let title: String
	var message: LocalizedStringKey?
	var icon: String?
	var startedAt: Date?
	let close: (title: LocalizedStringKey, action: () -> Void)

	@ObservedObject private var settings = SettingsStore.shared
	@State private var showDetails = false
	@Environment(\.verticalSizeClass) private var height

	var body: some View {
		VStack(spacing: 20) {
			if let icon {
				Image(systemName: icon)
					.font(.system(size: 40, weight: .medium))
					.foregroundStyle(.secondary)
			} else {
				// The details need the room on a phone held sideways.
				if height != .compact {
					LogoMark(height: 72).padding(.bottom, 4)
				} else if !showDetails {
					LogoMark(height: 52)
				}
				ProgressView().controlSize(.large).tint(.white)
			}
			VStack(spacing: 6) {
				Text(title)
					.font(.title3.bold())
				Group {
					if let message {
						Text(message)
					} else if let startedAt {
						// Only worth showing once it takes longer than usual.
						TimelineView(.periodic(from: startedAt, by: 1)) { context in
							let seconds = Int(context.date.timeIntervalSince(startedAt))
							Text(seconds >= 4 ? localizedFormat("%d seconds", seconds) : " ").monospacedDigit()
						}
					}
				}
				.font(.subheadline)
				.foregroundStyle(.secondary)
			}
			.multilineTextAlignment(.center)
			if showDetails {
				ConnectionLogPanel()
			}
			HStack(spacing: 12) {
				if settings.showConnectionLog {
					Button(showDetails ? "Hide Details" : "Show Details") {
						withAnimation(.snappy) { showDetails.toggle() }
					}
				}
				Button(close.title, action: close.action)
					.keyboardShortcut(.cancelAction)
			}
			.floatingButtonStyle()
			.controlSize(.large)
			.tint(.primary)
		}
		.foregroundStyle(.white)
		.padding(24)
		.frame(maxWidth: .infinity, maxHeight: .infinity)
		// Blurred, so the text of the list behind does not run into the text in front.
		.background(.black.opacity(0.55), ignoresSafeAreaEdges: .all)
		.background(.regularMaterial, ignoresSafeAreaEdges: .all)
		.contentShape(.rect)
	}
}

private struct ConnectionLogPanel: View {
	@ObservedObject private var log = ConnectionLog.shared
	@State private var contentHeight: CGFloat = 0

	var body: some View {
		ScrollView {
			VStack(alignment: .leading, spacing: 8) {
				ForEach(log.lines) { ConnectionLogRow(line: $0) }
			}
			.frame(maxWidth: .infinity, alignment: .leading)
			.textSelection(.enabled)
			.padding(14)
			.onHeightChange { contentHeight = $0 }
		}
		.startsAtBottom()
		.bouncesOnlyWhenScrollable()
		// As tall as its lines, until there are too many to show at once.
		.frame(maxWidth: 560, maxHeight: min(contentHeight, 280))
		// Rows scrolling out of view fade instead of being cut through. At rest this only covers the padding.
		.mask {
			VStack(spacing: 0) {
				LinearGradient(colors: [.clear, .black], startPoint: .top, endPoint: .bottom).frame(height: 14)
				Color.black
				LinearGradient(colors: [.black, .clear], startPoint: .top, endPoint: .bottom).frame(height: 14)
			}
		}
		.background(Color(.secondarySystemBackground))
		.clipShape(.rect(cornerRadius: 16, style: .continuous))
	}
}

private struct ConnectionLogRow: View {
	let line: ConnectionLog.Line

	@Environment(\.dynamicTypeSize) private var textSize
	@ScaledMetric(relativeTo: .caption2) private var timeWidth = 52
	@ScaledMetric(relativeTo: .caption2) private var sourceWidth = 64

	var body: some View {
		let large = textSize.isAccessibilitySize
		// The largest text sizes need the whole width for the message.
		AdaptiveStack(stacked: large, alignment: .firstTextBaseline, spacing: 6, stackedSpacing: 2) {
			HStack(alignment: .firstTextBaseline, spacing: 6) {
				Text(line.time)
					.monospacedDigit()
					.opacity(0.8)
					.frame(width: large ? nil : timeWidth, alignment: .leading)
				Text(line.source)
					.fontWeight(.semibold)
					.frame(width: large ? nil : sourceWidth, alignment: .leading)
			}
			.font(.caption2)
			.foregroundStyle(.secondary)
			.lineLimit(1)
			.minimumScaleFactor(0.8)
			message
				.font(.caption)
				.foregroundStyle(line.isProblem ? AnyShapeStyle(.orange) : AnyShapeStyle(.white.opacity(0.9)))
				.fixedSize(horizontal: false, vertical: true)
				.frame(maxWidth: .infinity, alignment: .leading)
		}
		.accessibilityElement(children: .combine)
	}

	private var message: Text {
		let repeats = line.count > 1 ? " ×\(line.count)" : ""
		let text = Text(verbatim: line.message + repeats)
		return line.isProblem ? Text("\(Image(systemName: "exclamationmark.triangle.fill")) \(text)") : text
	}
}
