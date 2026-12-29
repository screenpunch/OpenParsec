import SwiftUI
import ParsecSDK
import Foundation
import AVFoundation
import Combine

struct ParsecStatusBar: View {
	@Binding var showMenu: Bool
	@ObservedObject private var stats = StreamStats.shared
	@Binding var showDCAlert: Bool
	@Binding var DCAlertText: String
	@Binding var isReconnecting: Bool
	@Binding var connectionLost: Bool
	@Binding var waitingForNetwork: Bool
	@Binding var waitingForStream: Bool
	@State var networkFailureSince: Date?
	@State var frameHeld = false
	@State var parsecViewController: ParsecViewController?
	@State var wasDisconnected: Bool = true
	@State var liveSince: CFTimeInterval?
	@State var pictureDue: CFTimeInterval?
	@State var streamSize = ""
	@State var seenInterfaceChanges = NetworkWatcher.shared.interfaceChanges
	let timer = Timer.publish(every: 0.5, on: .main, in: .common).autoconnect()
	let onSilentDisconnect: () -> Void

	init(showMenu: Binding<Bool>, showDCAlert: Binding<Bool>, DCAlertText: Binding<String>, parsecViewController: ParsecViewController, isReconnecting: Binding<Bool>, connectionLost: Binding<Bool>, waitingForNetwork: Binding<Bool>, waitingForStream: Binding<Bool>, onSilentDisconnect: @escaping () -> Void) {
		_showMenu = showMenu
		_showDCAlert = showDCAlert
		_DCAlertText = DCAlertText
		_isReconnecting = isReconnecting
		_connectionLost = connectionLost
		_waitingForNetwork = waitingForNetwork
		_waitingForStream = waitingForStream
		self.parsecViewController = parsecViewController
		self.onSilentDisconnect = onSilentDisconnect
	}

	var body: some View {
		if SettingsHandler.alwaysShowStatus, !showMenu {
			StreamStatsBar(stats: stats)
				// Leaves the side with the buttons free, in case they are at the top.
				.padding(SettingsStore.shared.buttonsOnLeft ? .leading : .trailing, 56)
				.padding(12)
				.frame(maxWidth: .infinity, maxHeight: .infinity, alignment: SettingsStore.shared.buttonsOnLeft ? .topTrailing : .topLeading)
				.clearOfWindowControls(.leading, sizeToFit: true)
				.allowsHitTesting(false)
				.zIndex(1)
		}
		EmptyView()
			.onReceive(timer) { _ in
				poll()
			}
	}

	var deviceState: String {
		var states: [String] = []
		if ProcessInfo.processInfo.isLowPowerModeEnabled { states.append(localizedString("Low Power")) }
		switch ProcessInfo.processInfo.thermalState {
		case .fair: states.append(localizedString("Warm"))
		case .serious: states.append(localizedString("Hot"))
		case .critical: states.append(localizedString("Very Hot"))
		default: break
		}
		return states.joined(separator: ", ")
	}

	func holdFrame(_ hold: Bool) {
		var pumping = false
		if #available(iOS 15.0, *) { pumping = PictureInPictureManager.shared.isPumping }
		if hold {
			frameHeld = true
			if !pumping { ParsecBackgroundManager.shared.glkViewController?.isPaused = true }
		} else if frameHeld {
			frameHeld = false
			if !pumping { ParsecBackgroundManager.shared.glkViewController?.isPaused = false }
		}
	}

	func pictureBack() {
		guard isReconnecting, liveSince != nil else { return }
		ParsecBackgroundManager.shared.onNextFrame = nil
		liveSince = nil
		withAnimation(.easeOut(duration: 0.3)) {
			isReconnecting = false
			waitingForStream = false
		}
		appNote("[reconnect] picture back")
	}

	func poll() {
		guard UIApplication.shared.applicationState != .inactive else { return }
		if showDCAlert || ParsecBackgroundManager.shared.isPaused || ParsecBackgroundManager.shared.endedByUser {
			return
		}

		var pcs = ParsecClientStatus()
		var status = CParsec.getStatusEx(&pcs)

		var pipActive = false
		if #available(iOS 15.0, *) {
			pipActive = PictureInPictureManager.shared.isPiPActive
		}
		let offline = NetworkWatcher.shared.noNetwork

		if waitingForNetwork {
			if offline {
				holdFrame(true)
				return
			}
			waitingForNetwork = false
			if let peerId = ParsecBackgroundManager.shared.lastPeerId {
				let mgr = ParsecBackgroundManager.shared
				mgr.reconnectAttempts = 1
				appNote("[reconnect] network back, reconnecting")
				isReconnecting = true
				parsecViewController?.resetKeyState()
				CParsec.reconnect(peerId)
				mgr.reconnectStartTime = Date()
				return
			}
		}

		if status == PARSEC_OK && !isReconnecting && !pipActive {
			if offline {
				appNote("[stream] no network, not waiting on sdk")
				status = NETWORK_ERR_INTERRUPTED
			} else if SettingsHandler.autoReconnect && NetworkWatcher.shared.interfaceChanges != seenInterfaceChanges {
				appNote("[stream] network interface changed, reconnecting")
				status = NETWORK_ERR_INTERRUPTED
			}
		}
		seenInterfaceChanges = NetworkWatcher.shared.interfaceChanges

		if status == PARSEC_OK && pcs.networkFailure && !isReconnecting && !pipActive {
			if networkFailureSince == nil { networkFailureSince = Date() }
			let lost = Date().timeIntervalSince(networkFailureSince!)
			let justResumed = Date().timeIntervalSince(ParsecBackgroundManager.shared.resumedAt ?? .distantPast) < 10
			connectionLost = true
			if lost >= 3 || justResumed {
				networkFailureSince = nil
				connectionLost = false
				ParsecBackgroundManager.shared.resumedAt = nil
				status = NETWORK_ERR_INTERRUPTED
				appNote("[stream] network failure held, treating it as a lost connection")
			}
		} else {
			networkFailureSince = nil
			connectionLost = false
		}

		if status != PARSEC_OK {
			liveSince = nil
			pictureDue = nil
			if DataManager.model.noPicture { DataManager.model.noPicture = false }
			waitingForStream = false
			ParsecBackgroundManager.shared.onNextFrame = nil
			holdFrame(true)
			if ParsecBackgroundManager.shared.isMarkedForReconnect {
				return
			}

			if offline && !pipActive {
				isReconnecting = false
				connectionLost = false
				if SettingsHandler.autoReconnect && ParsecBackgroundManager.shared.lastPeerId != nil {
					ParsecBackgroundManager.shared.reconnectAttempts = 0
					waitingForNetwork = true
					appNote("[stream] no network, waiting")
					return
				}
				appNote("[stream] ended, no network, alert")
				DCAlertText = localizedString("No network connection")
				showDCAlert = true
				return
			}

			let setupFailure = isReconnecting ? CParsec.setupError.flatMap { $0.at > ParsecBackgroundManager.shared.reconnectStartTime ? $0.line : nil } : nil

			if status == PARSEC_CONNECTING && isReconnecting && setupFailure == nil {
				if Date().timeIntervalSince(ParsecBackgroundManager.shared.reconnectStartTime) < 15 {
					return
				}
			}

			if status == CONNECT_WRN_APPROVAL && isReconnecting && setupFailure == nil {
				if Date().timeIntervalSince(ParsecBackgroundManager.shared.reconnectStartTime) < 60 {
					return
				}
			}

			// PiP: connection died (screen lock killed GPU). Kill connection+audio once,
			// subsequent polls exit via isMarkedForReconnect above.
			if pipActive {
				appNote("[stream] lost during picture in picture, status %d, reconnect owed", status.rawValue)
				CParsec.disconnect()
				try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
				ParsecBackgroundManager.shared.connectionDidEnd()
				ParsecBackgroundManager.shared.markForReconnect()
				wasDisconnected = true
				return
			}

			let retrySetupOnce = setupFailure != nil && ParsecBackgroundManager.shared.reconnectAttempts == 0
			let sizeFailed = BestMatch.brokeStream(status)
			if SettingsHandler.autoReconnect || retrySetupOnce || sizeFailed, !status.isPermanentFailure || (status == CONNECT_WRN_APPROVAL && setupFailure != nil), let peerId = ParsecBackgroundManager.shared.lastPeerId {
				let mgr = ParsecBackgroundManager.shared
				if !sizeFailed, mgr.reconnectAttempts < 3 {
					let gap: TimeInterval = mgr.reconnectAttempts == 0 ? 0 : mgr.reconnectAttempts == 1 ? 2 : 5
					if Date().timeIntervalSince(mgr.reconnectStartTime) < gap {
						return
					}
				}
				if sizeFailed {
					appNote("[picture] can't be decoded, %dx%d %@", pcs.decoder.0.width, pcs.decoder.0.height, pcs.decoder.0.h265 ? "H.265" : "H.264")
				}
				if sizeFailed ? BestMatch.recover() : mgr.reconnectAttempts < 3 {
					mgr.reconnectAttempts += 1
					if let setupFailure {
						appNote("[reconnect] attempt %d after status %d, SDK setup failed: %@", mgr.reconnectAttempts, status.rawValue, setupFailure)
					} else {
						appNote("[reconnect] attempt %d after status %d", mgr.reconnectAttempts, status.rawValue)
					}
					isReconnecting = true
					parsecViewController?.resetKeyState()
					CParsec.reconnect(peerId)
					mgr.reconnectStartTime = Date()
					return
				}
				mgr.reconnectAttempts = 0
			}

			isReconnecting = false
			wasDisconnected = true
			let silent = SettingsHandler.autoReconnect && !SettingsHandler.errorPrompts && !status.isPermanentFailure && !status.isScreenFailure && !status.isDecodeFailure
			appNote("[stream] ended, status %d, %@", status.rawValue, localizedString(silent ? "silent" : "alert"))
			if silent {
				// silent: auto-reconnect spent its retries, dont nag with an alert
				onSilentDisconnect()
			} else {
				if status == CONNECT_WRN_APPROVAL { CParsec.disconnect() }
				DCAlertText = status.connectionMessage()
				showDCAlert = true
			}
			return
		}

		holdFrame(connectionLost)

		let size = "\(pcs.decoder.0.width)x\(pcs.decoder.0.height)"
		if size != streamSize, pcs.decoder.0.width > 0 {
			streamSize = size
			appNote("[picture] stream is %@", size)
		}
		if CParsec.pictureArrived || CParsec.runningRenderer != .metal {
			BestMatch.saw(PictureSize(width: Int(pcs.decoder.0.width), height: Int(pcs.decoder.0.height)))
		}

		if CParsec.pictureArrived || CParsec.runningRenderer != .metal || pictureDue == nil {
			pictureDue = CACurrentMediaTime() + 5
			if DataManager.model.noPicture { DataManager.model.noPicture = false }
		} else if CACurrentMediaTime() > pictureDue!, !DataManager.model.noPicture {
			DataManager.model.noPicture = true
			appNote("[picture] connected, but none has arrived")
		}

		if isReconnecting {
			if liveSince == nil {
				liveSince = CACurrentMediaTime()
				withAnimation(.easeInOut(duration: 0.2)) { waitingForStream = true }
				ParsecBackgroundManager.shared.onNextFrame = { pictureBack() }
				ParsecBackgroundManager.shared.reconnectAttempts = 0
				appNote("[reconnect] live again")
				ParsecView.getHostUserData()
				// SDK forgets stream dims on reconnect, re-send them so the frame fills not corners
				if let vc = parsecViewController {
					CParsec.setFrame(vc.view.bounds.width, vc.view.bounds.height, vc.displayScale)
				}
			}
			if CParsec.runningRenderer != .metal || CACurrentMediaTime() - liveSince! > 6 {
				pictureBack()
			}
		}

		if showMenu || SettingsHandler.alwaysShowStatus {
			let decoder = String.fromBuffer(&pcs.decoder.0.name.0, length: 16).trimmingCharacters(in: CharacterSet(charactersIn: "\0"))
			let metrics = pcs.`self`.metrics.0
			stats.sample = StreamStats.Sample(
				network: metrics.networkLatency,
				decode: metrics.decodeLatency,
				encode: metrics.encodeLatency,
				bitrate: metrics.bitrate,
				queued: Int(metrics.queuedFrames),
				drawRate: CParsec.drawRate,
				hostRate: DataManager.model.encoderFPS,
				width: Int(pcs.decoder.0.width),
				height: Int(pcs.decoder.0.height),
				format: (pcs.decoder.0.h265 ? "H.265" : "H.264") + (pcs.decoder.0.color444 ? " 4:4:4" : ""),
				path: [NetworkWatcher.shared.interfaceDescription, decoder, CParsec.rendererName].filter { !$0.isEmpty }.joined(separator: ", "),
				warning: deviceState)
			stats.render = SettingsHandler.showRenderStats && CParsec.runningRenderer == .metal ? CParsec.renderStats : ""
		}
	}


}

// CRITICAL: This class exists to PERSIST the ParsecViewController instance across SwiftUI view updates.
// Do not remove or change to a struct. If ParsecViewController is recreated, the keyboard responder chain breaks.
class ParsecSession: ObservableObject {
    let controller: ParsecViewController

    init() {
        self.controller = ParsecViewController()
    }
}

struct ParsecView: View {
	var controller: ContentView?

	@State var showDCAlert: Bool = false
	@State var DCAlertText: String = "Disconnected (reason unknown)"

	@State var hideOverlay: Bool = false
	@State var hideKeyboardButton: Bool = false
	@State var koreanKeyboard: Bool = false
	@AppStorage("keyboardHintShown") var keyboardHintShown: Bool = false
	@AppStorage("keyboardPanHintShown") var keyboardPanHintShown: Bool = false
	@State var hint: String?
	@State var showMenu: Bool = false
	@Namespace var glass
	@State var menuHeight: CGFloat = 0
	@State var buttonsFaded: Bool = false
	@AppStorage("menuSwipeHintShown") var menuSwipeHintShown: Bool = false
	@AppStorage("moveHintShown") var moveHintShown: Bool = false

	@State var showKeyboard: Bool = false
	@State var zoomEnabled: Bool = false

	@State var muted: Bool = false
	@State var preferH265: Bool = true
	@State var isReconnecting: Bool = false
	@State var connectionLost: Bool = false
	@State var ended: Bool = false
	@State var showSettings: Bool = false
	@State var decoderAtOpen: DecoderPref = .h264
	@State var fpsAtOpen: Int = 0
	@State var pipAtOpen: Bool = false
	@State var resolutionAtOpen: ParsecResolution = .client
	@State var bitrateAtOpen: Int = 0
	@State var waitingForNetwork: Bool = false
	@State var waitingForStream: Bool = false

    // Persist the VC across view updates using StateObject.
    // CRITICAL: Changing this to @State or a simple var will break the keyboard after menu interactions.
	@StateObject var session = ParsecSession()

    // Observer shared state for updates
    @ObservedObject var dataModel = DataManager.model
	@ObservedObject var settingsStore = SettingsStore.shared

    // Computed property for convenience refactoring
    var parsecViewController: ParsecViewController {
        return session.controller
    }

	// @State var showDisplays: Bool = false

	init(_ controller: ContentView?) {
		self.controller = controller

		_muted = State(initialValue: SettingsHandler.startMuted)
		_zoomEnabled = State(initialValue: SettingsHandler.zoomEnabled)
    }

    // We need to set up the callback somewhere safer than init.
    // 'onAppear' is a good place, or inside the init of ParsecSession if possible (but it doesn't have access to binding).
    // Let's use onAppear/post.

	var body: some View {
		ZStack {

			UIViewControllerWrapper(self.parsecViewController)
				.ignoresSafeArea()
				.zIndex(1)

			ParsecStatusBar(showMenu: $showMenu, showDCAlert: $showDCAlert, DCAlertText: $DCAlertText, parsecViewController: parsecViewController, isReconnecting: $isReconnecting, connectionLost: $connectionLost, waitingForNetwork: $waitingForNetwork, waitingForStream: $waitingForStream, onSilentDisconnect: { disconnect() })
				.opacity(showSettings ? 0 : 1)
				.zIndex(1)

			if dataModel.isBlocked {
				StreamHint(text: localizedString("Host is using the machine"))
					.zIndex(2)
			} else if dataModel.noPicture {
				StreamHint(text: localizedString("No picture from the computer\nIts screen may be off. Tap to try to wake it."))
					.allowsHitTesting(false)
					.zIndex(2)
			}

			if let hint {
				StreamHint(text: hint)
					.frame(maxHeight: .infinity, alignment: showKeyboard ? .top : .center)
					.allowsHitTesting(false)
					.zIndex(2)
			}

			streamControls
				.zIndex(3)

			if isReconnecting || connectionLost || waitingForNetwork {
				ConnectionStatusView(
					title: overlayTitle,
					message: waitingForNetwork ? "OpenParsec will reconnect when you're back online" : nil,
					icon: waitingForNetwork ? "wifi.slash" : nil,
					close: ("Disconnect", { disconnect() }))
					.transition(.asymmetric(insertion: .identity, removal: .opacity))
					.zIndex(10)
			}

			streamSettings
				.zIndex(20)
		}
		.statusBarHidden(pictureOnly && SettingsHandler.hideStatusBar)
		.systemOverlaysHidden(pictureOnly)
		.onChange(of: pictureOnly) { parsecViewController.ownsScreen = $0 }
		.onChange(of: showDCAlert) { shown in
			if shown { ended = true }
		}
		.alert(isPresented: $showDCAlert) {
			Alert(title: Text(DCAlertText),
				  message: DCAlertText == localizedString("No network connection") ? Text("Reconnect once you're back online") : nil,
				  primaryButton: .default(Text("Reconnect"), action: {
					guard let peerId = ParsecBackgroundManager.shared.lastPeerId else {
						disconnect()
						return
					}
					if NetworkWatcher.shared.noNetwork {
						DispatchQueue.main.async {
							DCAlertText = localizedString("No network connection")
							showDCAlert = true
						}
						return
					}
					showDCAlert = false
					reconnectTo(peerId)
				  }),
				  secondaryButton: .cancel(Text("Close"), action: {disconnect()}))
		}
		.onChange(of: showMenu) { open in
			// The menu needs the room, most of all on a sideways iPhone.
			if open && showKeyboard { toggleKeyboard() }
		}
		.onChange(of: showSettings) { open in
			parsecViewController.keysPaused = open
			if !open { applyStreamSettings() }
		}
		.onChange(of: isReconnecting) { reconnecting in
			if !reconnecting {
				CParsec.setMuted(muted)
				if muted { CParsec.pause(video: false, audio: true) }
			}
		}
		.onChange(of: isReconnecting || waitingForNetwork || showDCAlert) { interrupted in
			if interrupted { parsecViewController.setKeyboardVisible(false) }
		}
		.onAppear(perform: post)
		.onReceive(NotificationCenter.default.publisher(for: NSNotification.Name("ParsecBackgroundDisconnect"))) { _ in
			if #available(iOS 15.0, *) {
				if PictureInPictureManager.shared.isPiPActive {
					return
				}
			}
			disconnect(isBackgroundDisconnect: true)
		}
		.background(Color.black.ignoresSafeArea())
	}

	// The picture has the screen to itself only while it is live with nothing over it. The menu, settings
	// and every connection message bring back the status bar, the window controls and the pointer.
	var pictureOnly: Bool {
		!(ended || showMenu || showSettings || isReconnecting || connectionLost || waitingForNetwork || dataModel.noPicture)
	}

	var overlayTitle: String {
		if waitingForNetwork {
			return localizedString("No network connection")
		}
		if !isReconnecting {
			return localizedString("Connection lost...")
		}
		if waitingForStream {
			return localizedString("Reconnected, waiting for the stream...")
		}
		return ParsecBackgroundManager.shared.lastHostname.map { localizedFormat("Reconnecting to %@...", $0) } ?? localizedString("Reconnecting...")
	}

	func post() {
		ParsecBackgroundManager.shared.streamMuted = muted
		ParsecBackgroundManager.shared.onRendererFallback = { [self] in
			ParsecBackgroundManager.shared.reconnectPending = true
			disconnect()
		}
		ParsecBackgroundManager.shared.onShouldDisconnect = {
			NotificationCenter.default.post(name: NSNotification.Name("ParsecBackgroundDisconnect"), object: nil)
		}
		ParsecBackgroundManager.shared.onEndedInBackground = { [self] in
			ParsecBackgroundManager.shared.onNextFrame = nil
			waitingForStream = false
			if showDCAlert || waitingForNetwork { return }
			isReconnecting = true
		}
		ParsecBackgroundManager.shared.onResumeEndedSession = { [self] in
			if showDCAlert || waitingForNetwork { return }
			guard let peerId = ParsecBackgroundManager.shared.lastPeerId else { return }
			appNote("[reconnect] back from the background, reconnecting")
			reconnectTo(peerId)
			ParsecBackgroundManager.shared.reconnectAttempts = 1
		}
		if #available(iOS 15.0, *) {
			PictureInPictureManager.shared.onPiPStopped = { [self] in
				if UIApplication.shared.applicationState != .active {
					ParsecBackgroundManager.shared.pauseInBackground(hold: UIApplication.shared.applicationState == .background)
				} else {
					if ParsecBackgroundManager.shared.isReconnecting {
						return
					}
					// Check actual Parsec status — timers don't reliably fire in background
					var pcs = ParsecClientStatus()
					let currentStatus = CParsec.getStatusEx(&pcs)
					if currentStatus != PARSEC_OK || ParsecBackgroundManager.shared.isMarkedForReconnect {
						CParsec.disconnect()
						try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
						ParsecBackgroundManager.shared.markForReconnect()
						DispatchQueue.main.async {
							self.disconnect(isBackgroundDisconnect: true)
						}
					}
				}
			}
			PictureInPictureManager.shared.onPiPStartFailed = {
				if UIApplication.shared.applicationState != .active {
					ParsecBackgroundManager.shared.pauseInBackground(hold: UIApplication.shared.applicationState == .background)
				}
			}
		}

		CParsec.applyConfig()
		CParsec.setMuted(muted)
		if muted { CParsec.pause(video: false, audio: true) }
		parsecViewController.setZoomEnabled(zoomEnabled)

		DataManager.model.constantFps = SettingsHandler.constantFps

		ParsecView.getHostUserData()

		hideOverlay = SettingsHandler.noOverlay
		hideKeyboardButton = !SettingsHandler.showKeyboardButton
		koreanKeyboard = SettingsHandler.koreanKeyboard
		parsecViewController.updateMenuEdgeSwipe(menuHidden: hideOverlay)
		offerHint()

		let overlayHidden = $hideOverlay
		let keyboardButtonHidden = $hideKeyboardButton
		let menuShown = $showMenu
		parsecViewController.onMenuEdgeSwipe = {
			overlayHidden.wrappedValue = false
			keyboardButtonHidden.wrappedValue = !SettingsHandler.showKeyboardButton
			menuShown.wrappedValue = true
			ParsecView.getHostUserData()
		}

        let keyboardShown = $showKeyboard
        parsecViewController.onKeyboardVisibilityChanged = { visible in
            keyboardShown.wrappedValue = visible
        }
		let hint = $hint
		let panHintShown = $keyboardPanHintShown
		parsecViewController.onKeyboardCoversPicture = {
			guard !panHintShown.wrappedValue else { return }
			panHintShown.wrappedValue = true
			withAnimation { hint.wrappedValue = localizedString("Part of the screen is under the keyboard\nDrag ↕︎ to move it into view") }
			DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
				withAnimation { hint.wrappedValue = nil }
			}
		}

		BestMatch.onKeptOwnSize = {
			withAnimation { hint.wrappedValue = localizedString("Parsec can't change this computer's resolution\nThat's normal for a Mac") }
			DispatchQueue.main.asyncAfter(deadline: .now() + 6) {
				withAnimation { hint.wrappedValue = nil }
			}
		}

		BestMatch.onFellBack = { failed in
			withAnimation { hint.wrappedValue = localizedFormat("%@ didn't work with this computer\nThe resolution is now %@", localizedString(failed.title), localizedString(BestMatch.shown().title)) }
			DispatchQueue.main.asyncAfter(deadline: .now() + 10) {
				withAnimation { hint.wrappedValue = nil }
			}
		}

		parsecViewController.onPointerNotCaptured = {
			withAnimation { hint.wrappedValue = localizedString("The mouse is not captured\nUse the app full screen, with no app in Slide Over") }
			DispatchQueue.main.asyncAfter(deadline: .now() + 5) {
				withAnimation { hint.wrappedValue = nil }
			}
		}

		parsecViewController.setKeyboardVisible(showKeyboard)
	}

	func openSettings() {
		decoderAtOpen = SettingsHandler.decoder
		fpsAtOpen = SettingsHandler.preferredFramesPerSecond
		pipAtOpen = SettingsHandler.enablePiP
		resolutionAtOpen = SettingsHandler.resolution
		bitrateAtOpen = SettingsHandler.bitrate
		showMenu = false
		if showKeyboard { toggleKeyboard() }
		withAnimation(.snappy) { showSettings = true }
	}

	func applyStreamSettings() {
		zoomEnabled = SettingsHandler.zoomEnabled
		parsecViewController.setZoomEnabled(zoomEnabled)
		parsecViewController.updatePanHandle()
		parsecViewController.positionCursorOverlay()
		hideOverlay = SettingsHandler.noOverlay
		hideKeyboardButton = !SettingsHandler.showKeyboardButton
		koreanKeyboard = SettingsHandler.koreanKeyboard
		parsecViewController.applyKoreanKeyboardSetting()
		parsecViewController.updateMenuEdgeSwipe(menuHidden: hideOverlay)
		offerHint()
		if SettingsHandler.clipboardSync { ClipboardSync.shared.start() } else { ClipboardSync.shared.stop() }

		var hostConfigChanged = false
		if SettingsHandler.resolution != resolutionAtOpen {
			BestMatch.picked(replacing: resolutionAtOpen)
			CParsec.applyConfig()
			hostConfigChanged = true
		}
		if SettingsHandler.constantFps != DataManager.model.constantFps {
			DataManager.model.constantFps = SettingsHandler.constantFps
			hostConfigChanged = true
		}
		if SettingsHandler.preferredFramesPerSecond != fpsAtOpen {
			hostConfigChanged = true
		}
		if hostConfigChanged { CParsec.updateHostVideoConfig() }
		if SettingsHandler.bitrate != bitrateAtOpen { applyBitrate() }
		if SettingsHandler.preferredFramesPerSecond != fpsAtOpen { parsecViewController.applyFrameRate() }
		if SettingsHandler.enablePiP != pipAtOpen {
			ParsecBackgroundManager.shared.reconnectPending = true
			disconnect()
		} else if SettingsHandler.decoder != decoderAtOpen {
			reconnectToApply()
		}
	}

	func reconnectToApply() {
		guard let peerId = ParsecBackgroundManager.shared.lastPeerId else { return }
		appNote("[reconnect] to apply settings")
		reconnectTo(peerId)
	}

	func reconnectTo(_ peerId: String) {
		isReconnecting = true
		ended = false
		ParsecBackgroundManager.shared.reconnectAttempts = 0
		parsecViewController.resetKeyState()
		CParsec.reconnect(peerId)
		ParsecBackgroundManager.shared.reconnectStartTime = Date()
	}

	func disableOverlay() {
		hideOverlay = true
		hideKeyboardButton = true
		showMenu = false
		parsecViewController.updateMenuEdgeSwipe(menuHidden: true)
		offerHint(always: true)
	}

	func offerHint(always: Bool = false) {
		let menu = hideOverlay && (always || !menuSwipeHintShown)
		let keyboard = hideKeyboardButton && (always || !keyboardHintShown)
		let move = !moveHintShown && !(hideOverlay && hideKeyboardButton)
		guard menu || keyboard || move else { return }
		if menu { menuSwipeHintShown = true }
		if keyboard { keyboardHintShown = true }
		if move { moveHintShown = true }
		let text = [menu ? localizedString("Swipe from the left edge for the menu") : nil, keyboard ? localizedString("Tap with three fingers to show or hide the keyboard") : nil, move ? localizedString("Drag the buttons to move them") : nil].compactMap { $0 }.joined(separator: "\n")
		withAnimation { hint = text }
		DispatchQueue.main.asyncAfter(deadline: .now() + (menu && keyboard ? 6 : 4)) {
			withAnimation { hint = nil }
		}
	}

	func toggleMute() {
		muted.toggle()
		ParsecBackgroundManager.shared.streamMuted = muted
		CParsec.setMuted(muted)
		if muted {
			CParsec.pause(video: false, audio: true)
		} else {
			CParsec.resume()
		}
	}

	func disconnect(isBackgroundDisconnect: Bool = false) {
		appNote(isBackgroundDisconnect ? "[stream] disconnect in the background" : "[stream] disconnect")
		// Before the list appears, so nothing depends on this view being torn down in time.
		ended = true
		parsecViewController.ownsScreen = false
		parsecViewController.setKeyboardVisible(false)
		if !isBackgroundDisconnect {
			ParsecBackgroundManager.shared.endSession()
		}
		ParsecBackgroundManager.shared.onResumeEndedSession = nil
		ParsecBackgroundManager.shared.onEndedInBackground = nil
		ParsecBackgroundManager.shared.onRendererFallback = nil
		ParsecBackgroundManager.shared.onNextFrame = nil
		ParsecBackgroundManager.shared.glkViewController?.isPaused = true

		if #available(iOS 15.0, *) {
			PictureInPictureManager.shared.teardown()
		}

		CParsec.sendReleaseMessage()
		CParsec.disconnect()
		DataManager.model.output = "none"
		self.parsecViewController.glkView.cleanUp()
		DispatchQueue.main.async {
			CParsec.drawRate = 0
			CParsec.renderStats = ""
		}

		parsecViewController.scrollView.zoomScale = 1.0
		parsecViewController.scrollView.contentOffset = .zero

		if let c = controller {
			c.setView(.main)
		}
	}

	func changeResolution(res: ParsecResolution) {
		let old = SettingsHandler.resolution
		SettingsHandler.resolution = res
		BestMatch.picked(replacing: old)
		DispatchQueue.main.async {
			CParsec.applyConfig()
			CParsec.updateHostVideoConfig()
		}
	}

	func changeBitRate(bitrate: Int) {
		SettingsHandler.bitrate = bitrate
		applyBitrate()
	}

	func applyBitrate() {
		let target = SettingsHandler.bitrate > 0 ? SettingsHandler.bitrate : DataManager.model.hostDefaultBitrate
		guard target > 0, target != DataManager.model.bitrate else { return }
		DataManager.model.bitrate = target
		CParsec.updateHostVideoConfig()
	}

	func toggleKeyboard() {
		DispatchQueue.main.async {
			showKeyboard.toggle()
			parsecViewController.setKeyboardVisible(showKeyboard)
		}
	}

	func toggleZoom() {
		DispatchQueue.main.async {
			zoomEnabled.toggle()
			parsecViewController.setZoomEnabled(zoomEnabled)
			SettingsHandler.zoomEnabled = zoomEnabled
		}
	}

	func toggleTouchMode() {
		DispatchQueue.main.async {
			SettingsHandler.cursorMode = SettingsHandler.cursorMode == .direct ? .touchpad : .direct
			parsecViewController.updatePanHandle()
		}
	}

	func changeDisplay(displayId: String) {
		DispatchQueue.main.async {
			DataManager.model.output = displayId
			CParsec.updateHostVideoConfig()
		}
	}

	static func getHostUserData() {
		let data = Data()
		CParsec.sendUserData(type: .getVideoConfig, message: data)
		CParsec.sendUserData(type: .getAdapterInfo, message: data)
	}

}

// from https://github.com/utmapp/UTM/blob/117e3a962f2f46f7d847632d65fa7a85a2bb0cfa/Platform/iOS/VMWindowView.swift#L314
private extension View {
	func systemOverlaysHidden(_ hidden: Bool) -> some View {
		if #available(iOS 16, *) {
			return self.persistentSystemOverlays(hidden ? .hidden : .automatic)
		} else {
			return self
		}
	}
}
