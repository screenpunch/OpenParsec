import SwiftUI

// MARK: - Stats

final class StreamStats: ObservableObject {
	static let shared = StreamStats()

	struct Sample {
		var network, decode, encode, bitrate: Float
		var queued: Int
		var drawRate: Double
		var hostRate: Int
		var width, height: Int
		var format: String
		var path: String
		var warning: String

		var delayText: String { localizedFormat("%@ ms", String(format: "%.0f", network)) }
		var rateText: String { localizedFormat("%@ fps", String(format: "%.0f", drawRate)) }
		var bitrateText: String { localizedFormat("%@ Mbps", String(format: "%.1f", bitrate)) }
		var sizeText: String { "\(width) × \(height)" }
	}

	@Published var sample: Sample?
	@Published var render = ""
}

struct StreamStatsBar: View {
	@ObservedObject var stats: StreamStats

	var body: some View {
		if let sample = stats.sample {
			VStack(spacing: 2) {
				if #available(iOS 16, *) {
					ViewThatFits(in: .horizontal) {
						fullRow(sample)
						mediumRow(sample)
						shortRow(sample)
					}
				} else {
					shortRow(sample)
				}
				if !stats.render.isEmpty {
					Text(stats.render).foregroundStyle(.secondary).lineLimit(2)
				}
			}
			.font(.caption2.weight(.medium).monospacedDigit())
			.lineLimit(1)
			.fixedSize(horizontal: false, vertical: true)
			.padding(.horizontal, 12)
			.padding(.vertical, 5)
			.background(.regularMaterial, in: .rect(cornerRadius: 10, style: .continuous))
		}
	}

	private func fullRow(_ sample: StreamStats.Sample) -> some View {
		HStack(spacing: 14) {
			item("Network", sample.delayText)
			item("Decode", localizedFormat("%@ ms", String(format: "%.1f", sample.decode)))
			item("Encode", localizedFormat("%@ ms", String(format: "%.1f", sample.encode)))
			item("Queue", String(sample.queued))
			item("Draw", sample.rateText)
			if sample.hostRate > 0 { item("Host", localizedFormat("%@ fps", String(sample.hostRate))) }
			Text(sample.bitrateText)
			Text(verbatim: "\(sample.sizeText) \(sample.format)")
			Text(sample.path).foregroundStyle(.secondary)
			warning(sample)
		}
	}

	private func mediumRow(_ sample: StreamStats.Sample) -> some View {
		HStack(spacing: 14) {
			item("Network", sample.delayText)
			item("Decode", localizedFormat("%@ ms", String(format: "%.1f", sample.decode)))
			Text(sample.rateText)
			Text(sample.bitrateText)
			Text(sample.sizeText)
			warning(sample)
		}
	}

	private func shortRow(_ sample: StreamStats.Sample) -> some View {
		HStack(spacing: 14) {
			Text(sample.delayText)
			Text(sample.rateText)
			Text(sample.bitrateText)
			warning(sample)
		}
	}

	private func item(_ name: LocalizedStringKey, _ value: String) -> some View {
		HStack(spacing: 4) {
			Text(name).foregroundStyle(.secondary)
			Text(value)
		}
	}

	@ViewBuilder
	private func warning(_ sample: StreamStats.Sample) -> some View {
		if !sample.warning.isEmpty { Text(sample.warning).foregroundStyle(.orange) }
	}
}

// MARK: - Pieces

struct StreamHint: View {
	let text: String

	var body: some View {
		Text(text)
			.font(.subheadline.weight(.medium))
			.multilineTextAlignment(.center)
			.padding(.horizontal, 20)
			.padding(.vertical, 12)
			.background(.regularMaterial, in: .rect(cornerRadius: 20, style: .continuous))
			.padding(16)
			.transition(.opacity)
	}
}

private struct MenuTile: View {
	let title: LocalizedStringKey
	let icon: String
	var isOn = false
	let action: () -> Void

	var body: some View {
		Button(action: action) {
			VStack(spacing: 6) {
				Image(systemName: icon)
					.font(.system(size: 20, weight: .medium))
					.replacesSymbolSmoothly()
					.foregroundStyle(isOn ? AnyShapeStyle(.white) : AnyShapeStyle(.primary))
					.frame(width: 52, height: 52)
					.background(isOn ? AnyShapeStyle(Color.accentFill) : AnyShapeStyle(Color(.secondarySystemFill)), in: .circle)
				Text(title)
					.font(.caption2)
					.lineLimit(1)
					.minimumScaleFactor(0.8)
			}
			.frame(maxWidth: .infinity)
			.contentShape(.rect)
		}
		.accessibilityAddTraits(isOn ? .isSelected : [])
	}
}

private struct MenuChoice<Value: Hashable>: View {
	let title: LocalizedStringKey
	let current: String
	@Binding var selection: Value
	let options: [(label: String, value: Value)]

	var body: some View {
		Menu {
			Picker(title, selection: $selection) {
				ForEach(options, id: \.value) { option in
					Text(localizedString(option.label)).tag(option.value)
				}
			}
		} label: {
			HStack(spacing: 8) {
				Text(title)
				Spacer(minLength: 12)
				Text(localizedString(current)).foregroundStyle(.primary.opacity(0.8)).lineLimit(1)
				Image(systemName: "chevron.up.chevron.down").font(.caption2.bold()).foregroundStyle(.tertiary)
			}
			.font(.subheadline)
			.padding(.horizontal, 14)
			.frame(minHeight: 44)
			.contentShape(.rect)
		}
	}
}

private extension View {
	// Puts the view where the buttons are. The height is a share of the free space, so whatever is placed there fits.
	func placedWithButtons(in space: CGSize) -> some View {
		let settings = SettingsStore.shared
		let onLeft = settings.buttonsOnLeft, height = settings.buttonsHeight
		return alignmentGuide(.leading) { onLeft ? 0 : $0.width - space.width }
			.alignmentGuide(.top) { ($0.height - space.height) * height }
			.frame(width: space.width, height: space.height, alignment: .topLeading)
	}
}

// Can be dragged along either side of the screen, and fades while it isn't used.
private struct MovableButtons<Content: View>: View {
	let space: CGSize
	let keyboardShown: Bool
	@Binding var faded: Bool
	@ViewBuilder let content: Content

	@ObservedObject private var settings = SettingsStore.shared
	@GestureState(resetTransaction: Transaction(animation: .snappy)) private var drag = CGSize.zero
	@State private var size = CGSize.zero
	@State private var hovered = false

	private var inUse: Bool { drag != .zero || hovered || UIAccessibility.isVoiceOverRunning }

	var body: some View {
		content
			.background(GeometryReader { own in
				Color.clear
					.onAppear { size = own.size }
					.onChange(of: own.size) { size = $0 }
			})
			.onHover { hovered = $0 }
			.offset(drag)
			// Ahead of the buttons, or letting go would also press the one under the finger.
			.highPriorityGesture(DragGesture(minimumDistance: 8, coordinateSpace: .global)
				.updating($drag) { value, drag, _ in drag = value.translation }
				.onEnded { drop(at: $0.predictedEndTranslation) })
			.placedWithButtons(in: space)
			.task(id: [inUse, keyboardShown]) {
				withAnimation { faded = false }
				guard !inUse, (try? await Task.sleep(nanoseconds: 3_000_000_000)) != nil else { return }
				withAnimation(.easeInOut(duration: 0.6)) { faded = true }
			}
	}

	private func drop(at moved: CGSize) {
		let free = CGSize(width: space.width - size.width, height: space.height - size.height)
		let x = (settings.buttonsOnLeft ? 0 : free.width) + moved.width
		let y = free.height * settings.buttonsHeight + moved.height
		withAnimation(.snappy) {
			settings.buttonsOnLeft = x < free.width / 2
			if free.height > 0 { settings.buttonsHeight = min(max(y / free.height, 0), 1) }
		}
	}
}

// MARK: - Controls over the stream

extension ParsecView {
	var streamControls: some View {
		ZStack(alignment: .topLeading) {
			if showMenu {
				// Closes the menu without sending the tap to the computer.
				Color.black.opacity(0.001)
					.ignoresSafeArea()
					.onTapGesture { setMenu(false) }
					.accessibilityHidden(true)
					.transition(.passthroughRemoval())
			}
			GeometryReader { space in
				GlassGroup {
					if showMenu {
						menuPanel
							.placedWithButtons(in: space.size)
							.transition(.passthroughRemoval())
					} else if !showSettings && (!hideOverlay || !hideKeyboardButton) {
						MovableButtons(space: space.size, keyboardShown: showKeyboard, faded: $buttonsFaded) { floatingButtons }
							.transition(.passthroughRemoval())
					}
				}
			}
			.padding(12)
			.clearOfWindowControls(.top, sizeToFit: true)
		}
	}

	private var floatingButtons: some View {
		VStack(spacing: 0) {
			if !hideOverlay {
				floatingButton("Menu", "slider.horizontal.3") { setMenu(true) }
			}
			if !hideKeyboardButton {
				floatingButton("Keyboard", "keyboard", action: toggleKeyboard)
			}
			if koreanKeyboard && !hideOverlay {
				Button { parsecViewController.toggleKoreanInput() } label: {
					Text(verbatim: "한/영").font(.subheadline.bold()).frame(width: 48, height: 44).contentShape(.rect)
				}
				.accessibilityLabel("Toggle Korean input on Windows")
			}
		}
		.buttonStyle(.plain)
		.opacity(buttonsFaded ? 0.7 : 1)
		.padding(.vertical, 2)
		.glassControls(cornerRadius: 22, id: "controls", in: glass, interactive: true, faded: buttonsFaded)
	}

	private func floatingButton(_ title: LocalizedStringKey, _ icon: String, action: @escaping () -> Void) -> some View {
		Button(action: action) {
			Image(systemName: icon)
				.font(.system(size: 17, weight: .medium))
				.frame(width: 44, height: 46)
				.contentShape(.rect)
		}
		.accessibilityLabel(title)
		.accessibilityAction(named: "Move to the Other Side") { settingsStore.buttonsOnLeft.toggle() }
	}

	private func setMenu(_ shown: Bool) {
		if shown { ParsecView.getHostUserData() }
		withAnimation(.snappy(duration: 0.25)) { showMenu = shown }
	}

	private var menuPanel: some View {
		VStack(spacing: 0) {
			menuHeader
			if #available(iOS 16, *) {
				ViewThatFits(in: .vertical) {
					menuBody
					ScrollView { menuBody }
				}
			} else {
				ScrollView { menuBody.onHeightChange { menuHeight = $0 } }
					.frame(maxHeight: menuHeight)
			}
			HStack(spacing: 10) {
				Button(action: openSettings) {
					Text("Settings").frame(maxWidth: .infinity)
				}
				.buttonStyle(.bordered)
				.tint(.primary)
				Button(role: .destructive) { disconnect() } label: {
					Text("Disconnect").frame(maxWidth: .infinity)
				}
				.buttonStyle(.borderedProminent)
				.tint(.red)
			}
			.buttonBorderShape(.capsule)
			.controlSize(.large)
			.font(.subheadline.bold())
			.padding(.top, 14)
		}
		.padding(16)
		.frame(width: 340)
		.contentShape(.rect)
		.glassControls(cornerRadius: 28, id: "controls", in: glass)
	}

	private var menuHeader: some View {
		HStack(alignment: .top) {
			VStack(alignment: .leading, spacing: 2) {
				Text(ParsecBackgroundManager.shared.lastHostname ?? localizedString("Computer"))
					.font(.headline)
					.lineLimit(1)
				MenuStats()
			}
			Spacer(minLength: 8)
			Button { setMenu(false) } label: {
				Image(systemName: "xmark")
					.font(.system(size: 13, weight: .bold))
					.frame(width: 32, height: 32)
					.background(Color(.secondarySystemFill), in: .circle)
					.padding(6)
					.contentShape(.rect)
			}
			.buttonStyle(.plain)
			.padding(-6)
			.accessibilityLabel("Close")
		}
	}

	private var menuBody: some View {
		VStack(spacing: 14) {
			HStack(alignment: .top, spacing: 4) {
				MenuTile(title: "Keyboard", icon: "keyboard", isOn: showKeyboard) {
					setMenu(false)
					toggleKeyboard()
				}
				MenuTile(title: "Mute", icon: "speaker.slash.fill", isOn: muted, action: toggleMute)
				MenuTile(title: "Pinch Zoom", icon: "plus.magnifyingglass", isOn: zoomEnabled, action: toggleZoom)
				MenuTile(title: settingsStore.cursorMode == .direct ? "Direct" : "Touchpad", icon: settingsStore.cursorMode == .direct ? "hand.tap.fill" : "cursorarrow.motionlines", action: toggleTouchMode)
				MenuTile(title: "Hide", icon: "eye.slash") {
					setMenu(false)
					disableOverlay()
				}
			}
			VStack(spacing: 0) {
				MenuChoice(title: "Resolution", current: BestMatch.shown().title,
					selection: Binding(get: { BestMatch.shown() }, set: { changeResolution(res: $0) }),
					options: BestMatch.offered().map { (label: $0.title, value: $0) })
				separator
				MenuChoice(title: "Bitrate", current: settingsStore.bitrate == 0 ? "Computer's default" : localizedFormat("%d Mbps", settingsStore.bitrate),
					selection: Binding(get: { settingsStore.bitrate }, set: { changeBitRate(bitrate: $0) }),
					options: ParsecResolution.bitrateOptions.map { (label: $0.0, value: $0.1) })
				if dataModel.displayConfigs.count > 1 {
					separator
					MenuChoice(title: "Display", current: dataModel.displayConfigs.first { $0.id == dataModel.output }?.name ?? "Automatic",
						selection: Binding(get: { dataModel.output }, set: { changeDisplay(displayId: $0) }),
						options: [(label: "Automatic", value: "none")] + dataModel.displayConfigs.map { (label: "\($0.name) \($0.adapterName)", value: $0.id) })
				}
			}
			// Concentric with the panel: its 28 points less the 16 of padding.
			.background(Color(.tertiarySystemFill), in: .rect(cornerRadius: 12, style: .continuous))
		}
		.buttonStyle(.plain)
		.padding(.top, 14)
	}

	private var separator: some View {
		Divider().padding(.leading, 14)
	}

	// Part of the stream's own view, not a sheet: a sheet can take over the whole screen on a
	// sideways iPhone, and ParsecViewController drops its keyboard observers once it is covered.
	var streamSettings: some View {
		ZStack(alignment: .topTrailing) {
			if showSettings {
				Color.black.opacity(0.35)
					.ignoresSafeArea()
					.onTapGesture(perform: closeSettings)
					.transition(.passthroughRemoval())
				SettingsView(overStream: true, close: closeSettings)
					.frame(maxWidth: 420, maxHeight: 760)
					.clipConcentric(minimum: 28)
					.shadow(color: .black.opacity(0.5), radius: 30)
					.padding(10)
					.transition(.passthroughRemoval(offset: 440))
			}
		}
		.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topTrailing)
	}

	private func closeSettings() {
		withAnimation(.snappy) { showSettings = false }
	}
}

private struct MenuStats: View {
	@ObservedObject private var stats = StreamStats.shared

	var body: some View {
		HStack(spacing: 12) {
			if let sample = stats.sample {
				Text(sample.delayText)
				Text(sample.rateText)
				Text(sample.bitrateText)
				if !sample.warning.isEmpty { Text(sample.warning).foregroundStyle(.orange) }
			} else {
				Text("Connected")
			}
		}
		.font(.caption.monospacedDigit())
		.foregroundStyle(.primary.opacity(0.8))
		.lineLimit(1)
	}
}
