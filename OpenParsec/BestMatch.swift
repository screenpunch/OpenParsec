import ParsecSDK
import UIKit

struct PictureSize: Equatable {
	var width: Int
	var height: Int

	/// Asking for 0 leaves the computer at its own size.
	static let own = PictureSize(width: 0, height: 0)

	// Encoders round the edges off some sizes.
	func isClose(to other: PictureSize) -> Bool {
		abs(width - other.width) <= 16 && abs(height - other.height) <= 16
	}
}

/// Finds a common size that suits this screen. A computer doesn't say which sizes it has, so this asks for
/// one, looks at the picture that comes back, and tries the next if the computer didn't use it.
enum BestMatch {
	private static let common = [(3840, 2160), (2560, 1600), (2560, 1440), (1920, 1200), (1920, 1080), (1280, 800), (1280, 720)]
		.map { PictureSize(width: $0.0, height: $0.1) }
	private static let savedKey = "bestMatch"

	private(set) static var size = PictureSize.own
	static var onKeptOwnSize: ((PictureSize) -> Void)?

	private static var computer = ""
	private static var tried: [PictureSize] = []
	private static var lastSeen: PictureSize?
	private static var checks = 0

	/// Best first. A size close to the screen's own stays sharp, and a similar shape leaves less of the screen black.
	static func ranked(pixels: CGSize, scale: CGFloat) -> [PictureSize] {
		let width = max(pixels.width, pixels.height), height = min(pixels.width, pixels.height)
		func fit(_ size: PictureSize) -> CGFloat {
			min(width / CGFloat(size.width), height / CGFloat(size.height))
		}
		func cost(_ size: PictureSize) -> CGFloat {
			let shown = CGFloat(size.width * size.height) * fit(size) * fit(size) / (width * height)
			return abs(log2(fit(size))) + 2 * (1 - shown)
		}
		// More than three of the computer's pixels to a point is too small to read, which rules out the biggest on a phone.
		return common.filter { fit($0) * 3 >= scale }.sorted { cost($0) < cost($1) }
	}

	private static var ranked: [PictureSize] {
		ranked(pixels: UIScreen.app.nativeBounds.size, scale: UIScreen.app.nativeScale)
	}

	static func start(_ peerID: String) {
		computer = peerID
		tried = []
		lastSeen = nil
		checks += 1
		size = saved ?? ranked.first ?? .own
	}

	/// Picked by hand, so what the computer did last time no longer counts.
	static func startOver() {
		saved = nil
		start(computer)
	}

	/// Called after each request. Changing a display takes a computer a few seconds.
	static func checkSoon() {
		checks += 1
		let check = checks
		guard SettingsHandler.resolution == .best, size != .own else { return }
		DispatchQueue.main.asyncAfter(deadline: .now() + 4) {
			var status = ParsecClientStatus()
			guard check == checks, SettingsHandler.resolution == .best, CParsec.getStatusEx(&status) == PARSEC_OK else { return }
			let seen = PictureSize(width: Int(status.decoder.0.width), height: Int(status.decoder.0.height))
			if seen.width > 0, seen.height > 0 { settle(seen) }
		}
	}

	private static func settle(_ seen: PictureSize) {
		appNote("[picture] best match asked for %dx%d and got %dx%d", size.width, size.height, seen.width, seen.height)
		guard !seen.isClose(to: size) else {
			saved = size
			return
		}
		tried.append(size)
		let ignored = seen == lastSeen
		lastSeen = seen
		let left = ranked.filter { !tried.contains($0) }
		let used = left.first { $0.isClose(to: seen) }
		if let next = ignored ? used : left.first {
			size = next
		} else {
			size = .own
			saved = .own
			onKeptOwnSize?(seen)
		}
		DataManager.model.resolutionX = size.width
		DataManager.model.resolutionY = size.height
		CParsec.applyConfig()
		CParsec.updateHostVideoConfig()
	}

	private static var saved: PictureSize? {
		get {
			guard let all = UserDefaults.standard.dictionary(forKey: savedKey) as? [String: [Int]], let size = all[computer], size.count == 2 else { return nil }
			let found = PictureSize(width: size[0], height: size[1])
			return found == .own || ranked.contains(found) ? found : nil
		}
		set {
			guard !computer.isEmpty else { return }
			var all = UserDefaults.standard.dictionary(forKey: savedKey) as? [String: [Int]] ?? [:]
			all[computer] = newValue.map { [$0.width, $0.height] }
			UserDefaults.standard.set(all, forKey: savedKey)
		}
	}

	static func forgetAll() {
		UserDefaults.standard.removeObject(forKey: savedKey)
	}
}
