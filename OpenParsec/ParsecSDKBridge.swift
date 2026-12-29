import ParsecSDK
import MetalKit
import UIKit
import MetricKit
import os

let sdkLog = OSLog(subsystem: "com.aigch.OpenParsec", category: "sdk")
let appLog = OSLog(subsystem: "com.aigch.OpenParsec", category: "app")

final class DiagnosticReports: NSObject, MXMetricManagerSubscriber {
	static let shared = DiagnosticReports()
	private let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0].appendingPathComponent("Diagnostics", isDirectory: true)

	var files: [URL] {
		((try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []).sorted { $0.lastPathComponent > $1.lastPathComponent }
	}

	func didReceive(_ payloads: [MXDiagnosticPayload]) {
		try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
		let stamp = DateFormatter()
		stamp.locale = Locale(identifier: "en_US_POSIX")
		stamp.dateFormat = "yyyy-MM-dd HH.mm.ss"
		for (i, payload) in payloads.enumerated() {
			try? payload.jsonRepresentation().write(to: folder.appendingPathComponent("OpenParsec report \(stamp.string(from: payload.timeStampEnd)) \(i).json"))
		}
		for old in files.dropFirst(10) {
			try? FileManager.default.removeItem(at: old)
		}
		appNote("[diag] %d crash or hang reports received", payloads.count)
	}
}

final class ConnectionLog: ObservableObject {
	static let shared = ConnectionLog()

	// An entry split into the parts the on-screen log puts in columns.
	struct Line: Identifiable, Equatable {
		let id: Int
		let source: String
		let message: String
		let isProblem: Bool
		var time = ""
		var count = 1

		init(id: Int, text: String) {
			self.id = id
			var source = ""
			var message = Substring(text)
			// "sdk [I] message" from the SDK, "[connect] message" from the app.
			if message.hasPrefix("sdk [") {
				source = "SDK"
				message = message.dropFirst(4)
			}
			if message.hasPrefix("["), let end = message.firstIndex(of: "]") {
				let tag = message[message.index(after: message.startIndex)..<end]
				if source.isEmpty { source = tag == "pip" ? "PiP" : tag.capitalized }
				message = message[message.index(after: end)...]
			}
			self.source = source
			self.message = message.trimmingCharacters(in: .whitespacesAndNewlines)
			isProblem = text.range(of: Self.problems, options: [.regularExpression, .caseInsensitive]) != nil
		}

		private static let problems = #"\b(errors?|fail(ed|ure)?|could not|gave up|lost|refused|denied|time(d )?out|no network)\b|(=|status|result|code|error) -\d|HTTP [45]\d\d"#
	}

	private struct Entry {
		var at: Date
		let text: String
		var line: Line
	}

	@Published private(set) var lines: [Line] = []
	private var nextID = 0
	private var entries: [Entry] = []
	private let lock = NSLock()
	private var pending: [(at: Date, text: String)] = []
	private var flushScheduled = false
	private var saveScheduled = false
	private let saving = DispatchQueue(label: "OpenParsec log", qos: .utility)
	private static let folder = FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask)[0]
	private let file = folder.appendingPathComponent("connection.log")
	private let earlierFile = folder.appendingPathComponent("connection-earlier.log")
	private let clock: DateFormatter = {
		let f = DateFormatter()
		f.dateFormat = "HH:mm:ss"
		return f
	}()

	func add(_ text: String) {
		lock.lock()
		pending.append((Date(), text))
		let schedule = !flushScheduled
		flushScheduled = true
		lock.unlock()
		if schedule {
			DispatchQueue.main.asyncAfter(deadline: .now() + 0.25) { self.flush() }
		}
	}

	private func flush() {
		lock.lock()
		let fresh = pending
		pending.removeAll()
		flushScheduled = false
		lock.unlock()
		for item in fresh {
			if let last = entries.indices.last, entries[last].text == item.text {
				entries[last].line.count += 1
				entries[last].at = item.at
			} else {
				entries.append(Entry(at: item.at, text: item.text, line: Line(id: nextID, text: item.text)))
				nextID += 1
			}
			entries[entries.count - 1].line.time = clock.string(from: item.at)
		}
		if entries.count > 200 {
			entries.removeFirst(entries.count - 200)
		}
		lines = entries.map(\.line).filter { !$0.message.isEmpty }
		save()
	}

	/// The problem worth reporting is often from just before the app was closed.
	private init() {
		try? FileManager.default.removeItem(at: earlierFile)
		try? FileManager.default.moveItem(at: file, to: earlierFile)
	}

	private func save() {
		guard !saveScheduled else { return }
		saveScheduled = true
		DispatchQueue.main.asyncAfter(deadline: .now() + 1) { [self] in
			saveScheduled = false
			let text = body()
			saving.async { [file] in try? text.write(to: file, atomically: true, encoding: .utf8) }
		}
	}

	func export(header: String) -> String {
		var text = header + "\n\n" + body()
		if let earlier = try? String(contentsOf: earlierFile, encoding: .utf8), !earlier.isEmpty {
			text += "\nBefore the app was last opened:\n\n" + earlier
		}
		return text
	}

	private func body() -> String {
		let stamp = DateFormatter()
		stamp.locale = Locale(identifier: "en_US_POSIX")
		stamp.dateFormat = "yyyy-MM-dd HH:mm:ss.SSS"
		return entries.map { "[\(stamp.string(from: $0.at))] \($0.text)\($0.line.count > 1 ? " x\($0.line.count)" : "")\n" }.joined()
	}
}

func appNote(_ key: String, _ arguments: CVarArg...) {
	let diagnostic = String(format: key, locale: Locale(identifier: "en_US_POSIX"), arguments: arguments)
	os_log("%{public}@", log: appLog, diagnostic)
	ConnectionLog.shared.add(diagnostic)
}

/// Plays sound from the computer, but not before its picture. A computer whose screen is off can
/// connect with no picture and send noise.
private let soundArrived: ParsecAudioCallback = { pcm, frames, opaque in
	guard let pcm else { return }
	SoundCheck.note(pcm, Int(frames))
	if CParsec.pictureArrived || CParsec.runningRenderer != .metal { audio_cb(pcm, frames, opaque) }
}

/// Describes the first sound of a connection in the log, for reports of noise.
private enum SoundCheck {
	private static let lock = NSLock()
	private static var due: CFTimeInterval?
	private static var reports = 0
	private static var chunks = 0
	private static var frames = 0
	private static var repeats = 0
	private static var loudest = 0
	private static var previous: [Int16] = []

	static func restart() {
		lock.lock()
		due = nil
		reports = 0
		lock.unlock()
	}

	static func note(_ pcm: UnsafePointer<Int16>, _ count: Int) {
		lock.lock()
		defer { lock.unlock() }
		guard reports < 3, count > 0 else { return }
		let now = CACurrentMediaTime()
		guard let due else {
			self.due = now + 5
			chunks = 0
			frames = 0
			repeats = 0
			loudest = 0
			return
		}
		let chunk = Array(UnsafeBufferPointer(start: pcm, count: count * 2))
		let peak = chunk.reduce(0) { max($0, abs(Int($1))) }
		chunks += 1
		frames += count
		loudest = max(loudest, peak)
		if peak > 0 && chunk == previous { repeats += 1 }
		previous = chunk
		guard now >= due else { return }
		reports += 1
		self.due = nil
		appNote("[sound] %d chunks, %d%% of real time, loudest %d%%, %d repeated, %@", chunks, frames / 2400, loudest * 100 / 32768, repeats,
			CParsec.pictureArrived ? "with a picture" : "no picture yet")
	}
}

enum RendererType: Int {
	case opengl
    case metal
}

enum DecoderPref: Int {
    case h264 = 0
    case h265 = 1
}

enum VideoScaling: Int {
	case fit
	case fill
	case stretch
}

enum CursorMode: Int {
    case touchpad = 0
    case direct = 1
}

enum RightClickPosition: Int {
	case firstFinger = 0
	case middle = 1
	case secondFinger = 2
}

enum MenuSwipeEdge: Int {
	case left
	case right
	case off
}

struct KeyBoardKeyEvent {
	var input: UIKey?
	var isPressBegin: Bool
}

class ParsecSDKBridge: ParsecService {
	var hostWidth: Float = 1920

	var hostHeight: Float = 1080

	static let PARSEC_VER: UInt32 = UInt32((PARSEC_VER_MAJOR << 16) | PARSEC_VER_MINOR)

	private var _parsec: OpaquePointer!
	private var _audio: OpaquePointer!
	private let _audioPtr: UnsafeRawPointer

	private var isVirtualShiftOn = false

	public var clientWidth: Float = 1920
	public var clientHeight: Float = 1080
	private var hasFrame = false
	private var didSetDimensions = false

	public var netProtocol: Int32 = 1
	public var mediaContainer: Int32 = 0
	public var pngCursor: Bool = false
	private let generationLock = NSLock()
	private var currentGeneration = 0
	private var pollGeneration: Int {
		get {
			generationLock.lock()
			defer { generationLock.unlock() }
			return currentGeneration
		}
		set {
			generationLock.lock()
			currentGeneration = newValue
			generationLock.unlock()
		}
	}
	var didSetResolution = false
	private var didReleaseOnConnect = false
	private var capsLock = false

	public var mouseInfo = MouseInfo()
	// when we last told the host where to put the cursor
	private var lastMoveSent: CFTimeInterval = 0
	private var dimsSetAt: CFTimeInterval = 0
	private var clientScale: Float = 1
	private var pointerInside = false

	init() {
		os_log("%{public}@", log: sdkLog, "Parsec SDK Version: " + String(ParsecSDKBridge.PARSEC_VER))
		let runtimeVer = ParsecVersion()
		os_log("%{public}@", log: sdkLog, "Parsec SDK binary: \(runtimeVer >> 16).\(runtimeVer & 0xFFFF)")

		ParsecSetLogCallback(
			{ (level, msg, _) in
				guard let msg = msg else { return }
				let line = LogRedaction.apply("[\(level == LOG_DEBUG ? "D" : "I")] \(String(cString: msg))")
				os_log("%{public}@", log: sdkLog, type: level == LOG_DEBUG ? .info : .default, line)
				ConnectionLog.shared.add("sdk \(line)")
				if line.contains("signal_") && line.contains("] = -") {
					let at = Date()
					DispatchQueue.main.async { CParsec.setupError = (line, at) }
				}
			}, nil)

		audio_init(&_audio)

		self._audioPtr = UnsafeRawPointer(_audio)

		do {
			let reservedCfg = ["ssHost": "kessel-ws.parsec.app"]
			let json = JSONEncoder()
			var jsonData = try json.encode(reservedCfg)
			jsonData.append(0)
			jsonData.withUnsafeBytes { (jsonStrBPtr: UnsafeRawBufferPointer) in
				guard let jsonStrPtr = jsonStrBPtr.baseAddress else {
					return
				}
				// The SDK turns UPnP on by default, and the MiniUPnPc 2.0 it bundles is in the range
				// affected by CVE-2017-8798, which anything on the same network could try.
				var config = ParsecConfig(upnp: 0, clientPort: 0, hostPort: 0)
				ParsecInit(ParsecSDKBridge.PARSEC_VER, &config, jsonStrPtr, &_parsec)
			}

		} catch {
			print("error: \(error)")
		}

	}

	deinit {
		ParsecDestroy(_parsec)
		audio_destroy(&_audio)
	}

	func connect(_ peerID: String) -> ParsecStatus {
		CParsec.pictureArrived = false
		BestMatch.start(peerID)
		SoundCheck.restart()
		var decoders = [ParsecDecoder](repeating: ParsecDecoder(), count: 8)
		let count = Int(ParsecGetDecoders(&decoders, UInt32(decoders.count)))
		let list = decoders.prefix(count).map { d -> String in
			var d = d
			return "\(d.index) \(String.fromBuffer(&d.name.0, length: 16).trimmingCharacters(in: CharacterSet(charactersIn: "\0")))\(d.h265 ? " h265" : "")"
		}
		appNote("[decoder] %@", list.joined(separator: ", "))

		let size = BestMatch.asked
		var parsecClientCfg = ParsecClientConfig()
		parsecClientCfg.video.0.decoderIndex = 1
		parsecClientCfg.video.0.resolutionX = Int32(size.width)
		parsecClientCfg.video.0.resolutionY = Int32(size.height)
		parsecClientCfg.video.0.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.video.1.decoderIndex = 1
		parsecClientCfg.video.1.resolutionX = Int32(size.width)
		parsecClientCfg.video.1.resolutionY = Int32(size.height)
		parsecClientCfg.video.1.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.mediaContainer = 0
		parsecClientCfg.protocol = 1
		// parsecClientCfg.secret = ""
		parsecClientCfg.pngCursor = false

		self.startBackgroundTask()
		didReleaseOnConnect = false
		didSetDimensions = false
		inputNoted = [:]

		let status = ParsecClientConnect(_parsec, &parsecClientCfg, NetworkHandler.clinfo?.session_id, peerID)

		if status == PARSEC_OK || status == PARSEC_CONNECTING {
			ParsecBackgroundManager.shared.connectionDidStart()
		}

		return status
	}

	func disconnect() {

		pollGeneration += 1
		// must go before the disconnect, after it the release never reaches the host
		sendReleaseMessage()
		ParsecClientDisconnect(_parsec)
		audio_clear(&_audio)

		ParsecBackgroundManager.shared.connectionDidEnd()
	}

	func reconnect(_ peerID: String) -> ParsecStatus {
		sendReleaseMessage()
		pollGeneration += 1
		didSetResolution = false
		ParsecClientDisconnect(_parsec)
		audio_clear(&_audio)
		audio_hold(false, _audioPtr)
		ParsecBackgroundManager.shared.connectionDidEnd()
		let status = connect(peerID)
		if status != PARSEC_OK && status != PARSEC_CONNECTING {
			ParsecBackgroundManager.shared.connectionDidEnd()
		}
		return status
	}

	private var inputNoted: [String: Int32] = [:]

	private func send(_ message: inout ParsecMessage) {
		// Hardware keyboards, mice and controllers keep reporting input behind the lock screen.
		guard !AppLock.shared.isLocked || message.type == MESSAGE_RELEASE else { return }
		noteInput(message.type, ParsecClientSendMessage(_parsec, &message))
	}

	// Logs the first input of each kind in a connection and any change in how it goes, for reports of
	// a dead keyboard or trackpad. Never which key.
	private func noteInput(_ type: ParsecMessageType, _ status: ParsecStatus) {
		let kind: String
		switch type {
		case MESSAGE_KEYBOARD: kind = "key"
		case MESSAGE_MOUSE_BUTTON: kind = "click"
		case MESSAGE_MOUSE_MOTION: kind = "movement"
		default: return
		}
		guard Thread.isMainThread, inputNoted[kind] != status.rawValue else { return }
		inputNoted[kind] = status.rawValue
		appNote("[input] %@ sent, status %d", kind, status.rawValue)
	}

	func sendReleaseMessage() {
		var msg = ParsecMessage()
		msg.type = MESSAGE_RELEASE
		send(&msg)
		isVirtualShiftOn = false
		DispatchQueue.main.async {
			NotificationCenter.default.post(name: NSNotification.Name("ParsecInputReleased"), object: nil)
		}
	}

	@discardableResult
	func pause(video: Bool = true, audio: Bool = true) -> ParsecStatus {
		let status = ParsecClientPause(_parsec, video, audio)
		if audio {
			audio_hold(true, _audioPtr)
		}
		return status
	}

	@discardableResult
	func resume() -> ParsecStatus {
		audio_hold(false, _audioPtr)
		return ParsecClientPause(_parsec, false, false)
	}

	func getStatus() -> ParsecStatus {

		return ParsecClientGetStatus(_parsec, nil)
	}

	func getStatusEx(_ pcs: inout ParsecClientStatus) -> ParsecStatus {
		let ans = ParsecClientGetStatus(_parsec, &pcs)
		if pcs.decoder.0.width > 0 && pcs.decoder.0.height > 0 {
			self.hostHeight = Float(pcs.decoder.0.height)
			self.hostWidth = Float(pcs.decoder.0.width)
		}

		// the teardown release may not have made it out, this one goes over a socket we know is live
		if ans == PARSEC_OK && !didReleaseOnConnect {
			didReleaseOnConnect = true
			sendReleaseMessage()
		}

		return ans
	}

	func setFrame(_ width: CGFloat, _ height: CGFloat, _ scale: CGFloat) {

		ParsecClientSetDimensions(_parsec, UInt8(DEFAULT_STREAM), UInt32(width), UInt32(height), Float(scale))
		if !didSetDimensions { dimsSetAt = CACurrentMediaTime() }
		didSetDimensions = true

		let oldSize = CGSize(width: CGFloat(clientWidth), height: CGFloat(clientHeight))
		clientWidth = Float(width)
		clientHeight = Float(height)
		clientScale = Float(scale)
		pointerInside = false
		guard hasFrame, oldSize.width > 0, oldSize.height > 0 else {
			hasFrame = true
			mouseInfo.mouseX = Int32(width / 2)
			mouseInfo.mouseY = Int32(height / 2)
			return
		}
		let moved = carryCursor(CGPoint(x: CGFloat(mouseInfo.mouseX), y: CGFloat(mouseInfo.mouseY)), from: oldSize, to: CGSize(width: width, height: height))
		mouseInfo.mouseX = Int32(moved.x.rounded())
		mouseInfo.mouseY = Int32(moved.y.rounded())
	}

	private func carryCursor(_ point: CGPoint, from old: CGSize, to new: CGSize) -> CGPoint {
		let host = CGSize(width: CGFloat(hostWidth), height: CGFloat(hostHeight))
		guard host.width > 0, host.height > 0 else {
			return CGPoint(x: point.x * new.width / old.width, y: point.y * new.height / old.height)
		}
		let oldScale = min(old.width / host.width, old.height / host.height)
		let newScale = min(new.width / host.width, new.height / host.height)
		let hostX = (point.x - (old.width - host.width * oldScale) / 2) / oldScale
		let hostY = (point.y - (old.height - host.height * oldScale) / 2) / oldScale
		let x = hostX * newScale + (new.width - host.width * newScale) / 2
		let y = hostY * newScale + (new.height - host.height * newScale) / 2
		return CGPoint(x: min(max(x, 0), new.width), y: min(max(y, 0), new.height))
	}

	// timeout in ms, 16 == 60 FPS, 8 == 120 FPS, etc.
	func renderGLFrame(timeout: UInt32 = 16) {

		ParsecClientGLRenderFrame(_parsec, UInt8(DEFAULT_STREAM), nil, nil, timeout)
	}

	func glDestroy() {
		ParsecClientGLDestroy(_parsec, UInt8(DEFAULT_STREAM))
	}

	func pollFrame(timeout: UInt32, callback: ParsecFrameCallback, opaque: UnsafeRawPointer) -> ParsecStatus {
		ParsecClientPollFrame(_parsec, UInt8(DEFAULT_STREAM), callback, timeout, opaque)
	}

	@discardableResult
	func pollAudio(timeout: UInt32 = 16) -> ParsecStatus { // timeout in ms, 16 == 60 FPS, 8 == 120 FPS, etc.
		return ParsecClientPollAudio(_parsec, soundArrived, timeout, _audioPtr)
	}

	var mousePositionRelative = false

	@discardableResult
	func pollEvent(timeout: UInt32 = 16, sawCursor: inout Bool) -> Bool { // timeout in ms, 16 == 60 FPS, 8 == 120 FPS, etc.
		var e: ParsecClientEvent!
		var _event = ParsecClientEvent()
		var pollSuccess = false
		withUnsafeMutablePointer(to: &_event, {(_eventPtr) in
			pollSuccess = ParsecClientPollEvents(_parsec, timeout, _eventPtr)
			e = _eventPtr.pointee
		})
		if !pollSuccess {
			return ParsecClientGetStatus(_parsec, nil) != PARSEC_OK
		}
		if e.type == CLIENT_EVENT_CURSOR {
			handleCursorEvent(event: e.cursor, sawCursor: &sawCursor)
		} else if e.type == CLIENT_EVENT_USER_DATA {
			handleUserDataEvent(event: e.userData)
		} else if e.type == CLIENT_EVENT_STREAM {
			os_log("%{public}@", log: sdkLog, "[stream] s=\(e.stream.stream) status=\(e.stream.status.rawValue)")
		} else if e.type == CLIENT_EVENT_BLOCKED {
			DispatchQueue.main.async { DataManager.model.isBlocked = true }
		} else if e.type == CLIENT_EVENT_UNBLOCKED {
			DispatchQueue.main.async { DataManager.model.isBlocked = false }
		}
		return false
	}

	func handleUserDataEvent(event: ParsecClientUserDataEvent) {

		let pointer = ParsecGetBuffer(_parsec, event.key)
		if pointer == nil {
			return
		}
		switch event.id {
		case ParsecUserDataType.clipboard.rawValue:
			ClipboardSync.shared.receive(String(cString: pointer!.assumingMemoryBound(to: CChar.self)))
		case 11:
			do {
				let decoder = JSONDecoder()
				let config = try decoder.decode(ParsecUserDataVideoConfig.self, from: Data(bytesNoCopy: pointer!, count: strlen(pointer!), deallocator: .none))
				let videoConfig = config.video.first
				DispatchQueue.main.async {
					if let cfg = videoConfig {
						DataManager.model.bitrate = cfg.encoderMaxBitrate
						DataManager.model.encoderFPS = cfg.encoderFPS
						DataManager.model.constantFps = cfg.fullFPS
					}
					if !self.didSetResolution {
						self.didSetResolution = true
						appNote("[picture] computer type %d", videoConfig?.hostOS ?? -1)
						if DataManager.model.hostDefaultBitrate == 0 {
							DataManager.model.hostDefaultBitrate = DataManager.model.bitrate
						}
						DataManager.model.constantFps = SettingsHandler.constantFps
						if SettingsHandler.bitrate > 0 {
							DataManager.model.bitrate = SettingsHandler.bitrate
						}
						self.updateHostVideoConfig()
					}
				}

			} catch {
				os_log("%{public}@", "error while parsing user data: \(error.localizedDescription)")
			}
		case 12:
			do {
				let decoder = JSONDecoder()
				let config = try decoder.decode(Array<ParsecDisplayConfig>.self, from: Data(bytesNoCopy: pointer!, count: strlen(pointer!), deallocator: .none))
				DispatchQueue.main.async {
					DataManager.model.displayConfigs = config
				}
			} catch {
				os_log("%{public}@", "error while parsing user data: \(error.localizedDescription)")
			}
		default:
			break
		}

		ParsecFree(pointer)

	}

	func handleCursorEvent(event: ParsecClientCursorEvent, sawCursor: inout Bool) {
		let prevHidden = mouseInfo.cursorHidden
		let prevRelative = mouseInfo.mousePositionRelative
		mouseInfo.cursorHidden = event.cursor.hidden
		mouseInfo.mousePositionRelative = event.cursor.relative

		// cursor events are the only time the host tells us where its cursor is, so follow it, a mouse
		// on the host or another guest may have moved it. an event right after our own move is just
		// that move coming back, and before setFrame the sdk has no dims to scale the position with
		let isEcho = CACurrentMediaTime() - lastMoveSent < 0.3
		let settling = CACurrentMediaTime() - dimsSetAt < 1
		// a report at the picture's top left corner carries no position
		let scale = min(clientWidth / hostWidth, clientHeight / hostHeight)
		let atOrigin = abs(Float(event.cursor.positionX) - (clientWidth - hostWidth * scale) / 2) < 1 && abs(Float(event.cursor.positionY) - (clientHeight - hostHeight * scale) / 2) < 1
		if didSetDimensions && !settling && !atOrigin && (prevHidden || prevRelative || !isEcho) && !event.cursor.relative && !event.cursor.hidden {
			let shown = fromFitted(Float(event.cursor.positionX), Float(event.cursor.positionY))
			mouseInfo.mouseX = ParsecSDKBridge.clamp(Int32(shown.x.rounded()), minValue: 0, maxValue: Int32(clientWidth))
			mouseInfo.mouseY = ParsecSDKBridge.clamp(Int32(shown.y.rounded()), minValue: 0, maxValue: Int32(clientHeight))
		}

		if event.cursor.imageUpdate || !sawCursor {
			sawCursor = true
			let imgKey = event.key
			let pointer = ParsecGetBuffer(_parsec, imgKey)
			if pointer == nil {
				return
			}
			let size = event.cursor.size
			let width = event.cursor.width
			let height = event.cursor.height
			guard width > 0, height > 0, Int(size) >= Int(width) * Int(height) * 4 else {
				ParsecFree(pointer)
				return
			}
			mouseInfo.cursorWidth = Int(width)
			mouseInfo.cursorHeight = Int(height)

			mouseInfo.cursorHotX = Int(event.cursor.hotX)
			mouseInfo.cursorHotY = Int(event.cursor.hotY)
			mouseInfo.isTextCursor = TextPointer.matches(UnsafeRawBufferPointer(start: pointer, count: Int(size)), width: Int(width), height: Int(height))

			let elmentLength: Int = 4
			let render: CGColorRenderingIntent = CGColorRenderingIntent.defaultIntent
			let rgbColorSpace = CGColorSpaceCreateDeviceRGB()
			let bitmapInfo: CGBitmapInfo = CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue)
			if let providerRef = CGDataProvider(data: NSData(bytes: pointer, length: Int(size))),
				let cgimage = CGImage(width: Int(width), height: Int(height), bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: Int(width) * elmentLength, space: rgbColorSpace, bitmapInfo: bitmapInfo, provider: providerRef, decode: nil, shouldInterpolate: true, intent: render) {
				mouseInfo.cursorImg = cgimage
			}
			ParsecFree(pointer)
		}
	}

	func setMuted(_ muted: Bool) {
		audio_mute(muted, _audioPtr)
	}

	func restartAudio() {
		audio_clear(&_audio)
	}

	func applyConfig() {
		// The same size as in connect() and updateHostVideoConfig(). A 0 here asks the host to keep its
		// own resolution, right after connect() asked it to change.
		let size = BestMatch.asked
		var parsecClientCfg = ParsecClientConfig()

		parsecClientCfg.video.0.decoderIndex = 1
		parsecClientCfg.video.0.resolutionX = Int32(size.width)
		parsecClientCfg.video.0.resolutionY = Int32(size.height)
		parsecClientCfg.video.0.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.video.1.decoderIndex = 1
		parsecClientCfg.video.1.resolutionX = Int32(size.width)
		parsecClientCfg.video.1.resolutionY = Int32(size.height)
		parsecClientCfg.video.1.decoderH265 = SettingsHandler.decoder == .h265

		parsecClientCfg.mediaContainer = mediaContainer
		parsecClientCfg.protocol = netProtocol
		// parsecClientCfg.secret = ""
		parsecClientCfg.pngCursor = pngCursor

		ParsecClientSetConfig(_parsec, &parsecClientCfg)
	}

	func sendMouseMessage(_ button: ParsecMouseButton, _ x: Int32, _ y: Int32, _ pressed: Bool) {
		// Send the mouse position
		sendMousePosition(x, y)

		// Send the mouse button state
		sendMouseClickMessage(button, pressed)
	}

	func sendMouseClickMessage(_ button: ParsecMouseButton, _ pressed: Bool) {
		if pressed && !pointerInside && !mouseInfo.mousePositionRelative {
			let sdk = toFitted(Float(mouseInfo.mouseX), Float(mouseInfo.mouseY))
			let x = Int32(sdk.x.rounded()), y = Int32(sdk.y.rounded())
			let inside = pulledInside(x, y)
			if abs(inside.x - x) <= 12 && abs(inside.y - y) <= 12 {
				sendMotion(inside.x, inside.y)
			}
		}
		var buttonMessage = ParsecMessage()
		buttonMessage.type = MESSAGE_MOUSE_BUTTON
		buttonMessage.mouseButton.button = button
		buttonMessage.mouseButton.pressed = pressed
		send(&buttonMessage)
	}

	func sendMouseDelta(_ dx: Int32, _ dy: Int32) {
		if mouseInfo.mousePositionRelative {
			sendMouseRelativeMove(dx, dy)
		} else {
			sendMousePosition(mouseInfo.mouseX + dx, mouseInfo.mouseY + dy)
		}

	}
	static func clamp<T>(_ value: T, minValue: T, maxValue: T) -> T where T: Comparable {
		return min(max(value, minValue), maxValue)
	}

	private func toFitted(_ x: Float, _ y: Float) -> (x: Float, y: Float) {
		guard SettingsHandler.videoScaling != .fit, hostWidth > 0, hostHeight > 0 else { return (x, y) }
		let p = CursorPositionHelper.picture()
		let fit = min(clientWidth / hostWidth, clientHeight / hostHeight)
		return ((x - p.x) / p.sx * fit + (clientWidth - hostWidth * fit) / 2, (y - p.y) / p.sy * fit + (clientHeight - hostHeight * fit) / 2)
	}

	private func fromFitted(_ x: Float, _ y: Float) -> (x: Float, y: Float) {
		guard SettingsHandler.videoScaling != .fit, hostWidth > 0, hostHeight > 0 else { return (x, y) }
		let p = CursorPositionHelper.picture()
		let fit = min(clientWidth / hostWidth, clientHeight / hostHeight)
		return ((x - (clientWidth - hostWidth * fit) / 2) / fit * p.sx + p.x, (y - (clientHeight - hostHeight * fit) / 2) / fit * p.sy + p.y)
	}

	func sendMousePosition(_ x: Int32, _ y: Int32) {
		mouseInfo.mouseX = ParsecSDKBridge.clamp(x, minValue: 0, maxValue: Int32(self.clientWidth))
		mouseInfo.mouseY = ParsecSDKBridge.clamp(y, minValue: 0, maxValue: Int32(self.clientHeight))
		let sdk = toFitted(Float(x), Float(y))
		sendMotion(Int32(sdk.x.rounded()), Int32(sdk.y.rounded()))
	}

	private func sendMotion(_ x: Int32, _ y: Int32) {
		lastMoveSent = CACurrentMediaTime()
		let inside = pulledInside(x, y)
		pointerInside = inside.x == x && inside.y == y
		var motionMessage = ParsecMessage()
		motionMessage.type = MESSAGE_MOUSE_MOTION
		motionMessage.mouseMotion.x = x
		motionMessage.mouseMotion.y = y
		send(&motionMessage)
	}

	private func pulledInside(_ x: Int32, _ y: Int32) -> (x: Int32, y: Int32) {
		let width = (clientWidth.rounded(.down) * clientScale).rounded(.toNearestOrEven)
		let height = (clientHeight.rounded(.down) * clientScale).rounded(.toNearestOrEven)
		guard hasFrame, width > 0, height > 0, hostWidth > 0, hostHeight > 0 else { return (x, y) }
		let fit = min(height / hostHeight, width / hostWidth)
		func pull(_ value: Int32, _ size: Float, _ side: Float) -> Int32 {
			let first = (side - size) * 0.5
			let low = (first.rounded(.up) / clientScale).rounded(.up)
			let high = (((first + size).rounded(.up) - 1) / clientScale).rounded(.down)
			return ParsecSDKBridge.clamp(value, minValue: Int32(low), maxValue: Int32(high))
		}
		return (pull(x, fit * hostWidth, width), pull(y, fit * hostHeight, height))
	}

	func sendMouseRelativeMove(_ dx: Int32, _ dy: Int32) {
		var motionMessage = ParsecMessage()
		motionMessage.type = MESSAGE_MOUSE_MOTION
		motionMessage.mouseMotion.x = dx
		motionMessage.mouseMotion.y = dy
		motionMessage.mouseMotion.relative = true
		send(&motionMessage)
	}

	func getKeyCodeByText(text: String) -> (ParsecKeycode?, Bool) {
		var keyCode: ParsecKeycode?
		var useShift = false
		if text.count == 1 {
			let char = Character(text)
			if char.isLetter || char.isNumber {
				keyCode = KeyCodeTranslators.parsecKeyCodeTranslator(text.uppercased())
				if char.isUppercase {
					useShift = true
				}
			} else if char.isNewline {
				keyCode = ParsecKeycode(40)
			} else if char.isWhitespace {
				keyCode = ParsecKeycode(44)
			} else {
				let (keycodeRaw, keyMod) = KeyCodeTranslators.getParsecKeycode(for: text)
				if keycodeRaw != -1 {
					keyCode = ParsecKeycode(UInt32(keycodeRaw))
					if keyMod {
						useShift = true
					}
				}
			}
		} else {
			keyCode = KeyCodeTranslators.parsecKeyCodeTranslator(text)
		}

		return (keyCode, useShift)
	}

	func sendVirtualKeyboardInput(text: String) {
		let (keyCode, useShift) = getKeyCodeByText(text: text)

		guard let keyCode else {
			return
		}
		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		let sendShift = !isVirtualShiftOn && useShift
		if sendShift {
			keyboardMessagePress.keyboard = ParsecKeyboardMessage(code: KEY_LSHIFT, mod: MOD_NONE, pressed: true, __pad: (0, 0, 0))
			send(&keyboardMessagePress)
		}
		keyboardMessagePress.keyboard = ParsecKeyboardMessage(code: keyCode, mod: MOD_NONE, pressed: true, __pad: (0, 0, 0))
		send(&keyboardMessagePress)

		// add release delay in case some games ignore instant key release
		DispatchQueue.main.asyncAfter(deadline: .now() + 0.02) {
			var release = ParsecMessage()
			release.type = MESSAGE_KEYBOARD
			release.keyboard = ParsecKeyboardMessage(code: keyCode, mod: MOD_NONE, pressed: false, __pad: (0, 0, 0))
			self.send(&release)
			if sendShift {
				release.keyboard = ParsecKeyboardMessage(code: KEY_LSHIFT, mod: MOD_NONE, pressed: false, __pad: (0, 0, 0))
				self.send(&release)
			}
		}
	}

	func sendVirtualKeyboardInput(text: String, isOn: Bool) {
		let (keyCode, _) = getKeyCodeByText(text: text)

		guard let keyCode else {
			return
		}

		if keyCode.rawValue == 225 {
			isVirtualShiftOn = isOn
		}

		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		keyboardMessagePress.keyboard.pressed = isOn
		keyboardMessagePress.keyboard.code = keyCode
		send(&keyboardMessagePress)

	}

	func sendKeyboardMessage(event: KeyBoardKeyEvent) {
		if event.input == nil {
			return
		}

		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		keyboardMessagePress.keyboard.code = ParsecKeycode(UInt32(KeyCodeTranslators.uiKeyCodeToInt(key: event.input?.keyCode ?? UIKeyboardHIDUsage.keyboardErrorUndefined)))
		keyboardMessagePress.keyboard.pressed = event.isPressBegin
		capsLock = event.input?.modifierFlags.contains(.alphaShift) == true
		keyboardMessagePress.keyboard.mod = capsLock ? MOD_CAPS : MOD_NONE
		send(&keyboardMessagePress)
	}

	func sendKeyboardMessage(keyCode: UInt32, pressed: Bool)
	{
		var keyboardMessagePress = ParsecMessage()
		keyboardMessagePress.type = MESSAGE_KEYBOARD
		keyboardMessagePress.keyboard.code = ParsecKeycode(keyCode)
		keyboardMessagePress.keyboard.pressed = pressed
		keyboardMessagePress.keyboard.mod = capsLock ? MOD_CAPS : MOD_NONE
		send(&keyboardMessagePress)
	}
	
	func sendGameControllerButtonMessage(controllerId: UInt32, _ button:ParsecGamepadButton, pressed: Bool)
	{
		var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_BUTTON
		pmsg.gamepadButton.id = controllerId
		pmsg.gamepadButton.button = button
		pmsg.gamepadButton.pressed = pressed
		send(&pmsg)
	}

	/*static func sendGameControllerTriggerButtonMessage(controllerId: UInt32, _ button:ParsecGamepadAxis, pressed: Bool)
	{
	    var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_AXIS
		pmsg.gamepadAxis.id = controllerId
		pmsg.gamepadAxis.button = button
		pmsg.gamepadAxis.pressed = pressed
		send(&pmsg)
	}*/

	func sendGameControllerAxisMessage(controllerId: UInt32, _ button: ParsecGamepadAxis, _ value: Int16) {
	    var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_AXIS
		pmsg.gamepadAxis.id = controllerId
		pmsg.gamepadAxis.axis = button
		pmsg.gamepadAxis.value = value
		send(&pmsg)
	}

	func sendGameControllerStateMessage(controllerId: UInt32, buttons: UInt16, thumbLX: Int16, thumbLY: Int16, thumbRX: Int16, thumbRY: Int16, leftTrigger: UInt8, rightTrigger: UInt8) {
		var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_STATE
		pmsg.gamepadState.id = controllerId
		pmsg.gamepadState.buttons = buttons
		pmsg.gamepadState.thumbLX = thumbLX
		pmsg.gamepadState.thumbLY = thumbLY
		pmsg.gamepadState.thumbRX = thumbRX
		pmsg.gamepadState.thumbRY = thumbRY
		pmsg.gamepadState.leftTrigger = leftTrigger
		pmsg.gamepadState.rightTrigger = rightTrigger
		send(&pmsg)
	}

	func sendGameControllerUnplugMessage(controllerId: UInt32) {
	    var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_GAMEPAD_UNPLUG
		pmsg.gamepadUnplug.id = controllerId
		send(&pmsg)
	}

	func sendWheelMsg(x: Int32, y: Int32) {
		var pmsg = ParsecMessage()
		pmsg.type = MESSAGE_MOUSE_WHEEL
		pmsg.mouseWheel.x = x
		pmsg.mouseWheel.y = y
		send(&pmsg)
	}

	func startBackgroundTask() {

		pollGeneration += 1
		let generation = pollGeneration

		let audio = DispatchWorkItem { [weak self] in
			while let self = self, self.pollGeneration == generation {
				if self.pollAudio() == PARSEC_NOT_RUNNING {
					usleep(50_000)
				}
			}
		}

		let event = DispatchWorkItem { [weak self] in
			var sawCursor = false
			while let self = self, self.pollGeneration == generation {
				if self.pollEvent(sawCursor: &sawCursor) {
					usleep(50_000)
				}
			}
		}

		DispatchQueue.global(qos: .userInteractive).async(execute: audio)
		DispatchQueue.global(qos: .userInitiated).async(execute: event)
	}

	func sendUserData(type: ParsecUserDataType, message: Data) {
        var nullTerminatedMessage = message
        nullTerminatedMessage.append(0)
		nullTerminatedMessage.withUnsafeBytes { ptr in
			let ptr2 = ptr.baseAddress?.assumingMemoryBound(to: CChar.self)
			ParsecClientSendUserData(_parsec, type.rawValue, ptr2)
		}
	}

	func updateHostVideoConfig() {
		let size = BestMatch.asked
		var videoConfig = ParsecUserDataVideoConfig()
		videoConfig.video[0].resolutionX = size.width
		videoConfig.video[0].resolutionY = size.height
		videoConfig.video[0].encoderMaxBitrate = DataManager.model.bitrate
		videoConfig.video[0].encoderFPS = SettingsHandler.frameRate
		videoConfig.video[0].fullFPS = DataManager.model.constantFps
		videoConfig.video[0].output = DataManager.model.output
		let encoder = JSONEncoder()
		let data = try! encoder.encode(videoConfig)
		appNote("[picture] asked for %@ at %d fps", size == .unchanged ? "the computer's own size" : "\(size.width)x\(size.height)", SettingsHandler.frameRate)
		CParsec.sendUserData(type: .setVideoConfig, message: data)
		BestMatch.requested()
	}
}
