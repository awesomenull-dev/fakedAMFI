//
//  main.swift
//  TCCProbe
//
//  A minimal local test app: every row asks for one macOS privacy permission,
//  so a single click ("Ask for everything") walks the whole TCC prompt set.
//  Used to check that AMFIPresence.kext makes the prompts appear again.
//

import AppKit
import AVFoundation
import ApplicationServices
import Contacts
import CoreBluetooth
import CoreGraphics
import CoreLocation
import EventKit
import Network
import Photos

final class AppDelegate: NSObject, NSApplicationDelegate, CLLocationManagerDelegate, CBCentralManagerDelegate {
	private let names = [
		"Camera", "Microphone", "Screen Recording", "Accessibility", "Full Disk Access",
		"Contacts", "Calendar", "Reminders", "Photos", "Location", "Bluetooth",
		"Automation (Apple Events)", "Local Network",
	]

	private var statusLabels: [NSTextField] = []
	private var eventStore: EKEventStore?
	private var locationManager: CLLocationManager?
	private var centralManager: CBCentralManager?
	private var browser: NWBrowser?
	private var window: NSWindow?

	func applicationDidFinishLaunching(_ notification: Notification) {
		buildUI()

		// "--auto" lets the test run itself: every request is made on launch
		// and each final verdict is written to the unified log, so the driven
		// test can be read back with log show instead of clicked through.
		if ProcessInfo.processInfo.arguments.contains("--auto") {
			DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
				self.askAllTapped()
			}
		}
	}

	func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool {
		return true
	}

	// MARK: - UI

	private func buildUI() {
		let title = NSTextField(labelWithString: "TCC permission probe")
		title.font = .systemFont(ofSize: 18, weight: .semibold)

		let subtitle = NSTextField(labelWithString: "Press “Ask” per permission, or ask for everything at once. Every prompt that appears means AMFI’s TCC path works.")
		subtitle.font = .systemFont(ofSize: 11)
		subtitle.textColor = .secondaryLabelColor
		subtitle.lineBreakMode = .byWordWrapping
		subtitle.maximumNumberOfLines = 2
		subtitle.preferredMaxLayoutWidth = 560

		let stack = NSStackView()
		stack.orientation = .vertical
		stack.alignment = .leading
		stack.spacing = 10
		stack.edgeInsets = NSEdgeInsets(top: 18, left: 20, bottom: 18, right: 20)
		stack.addArrangedSubview(title)
		stack.addArrangedSubview(subtitle)

		let separator = NSBox()
		separator.boxType = .separator
		separator.widthAnchor.constraint(equalToConstant: 580).isActive = true
		stack.addArrangedSubview(separator)

		for index in names.indices {
			stack.addArrangedSubview(makeRow(index))
		}

		let askAll = NSButton(title: "Ask for everything", target: self, action: #selector(askAllTapped))
		askAll.bezelStyle = .rounded
		askAll.keyEquivalent = "\r"

		let openSettings = NSButton(title: "Open Privacy settings", target: self, action: #selector(openPrivacySettings))
		openSettings.bezelStyle = .rounded

		let buttons = NSStackView(views: [askAll, openSettings])
		buttons.orientation = .horizontal
		buttons.spacing = 10
		stack.addArrangedSubview(buttons)

		let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 620, height: 600),
							  styleMask: [.titled, .closable, .miniaturizable],
							  backing: .buffered, defer: false)
		window.title = "TCC Probe"
		window.contentView = stack
		window.center()
		window.makeKeyAndOrderFront(nil)
		self.window = window
		NSApp.activate(ignoringOtherApps: true)
	}

	private func makeRow(_ index: Int) -> NSView {
		let name = NSTextField(labelWithString: names[index])
		name.font = .systemFont(ofSize: 12, weight: .medium)
		name.widthAnchor.constraint(equalToConstant: 160).isActive = true

		let status = NSTextField(labelWithString: "not requested")
		status.font = .systemFont(ofSize: 11)
		status.textColor = .secondaryLabelColor
		status.lineBreakMode = .byTruncatingTail
		status.setContentHuggingPriority(.defaultLow, for: .horizontal)
		status.setContentCompressionResistancePriority(.defaultLow, for: .horizontal)
		statusLabels.append(status)

		let button = NSButton(title: "Ask", target: self, action: #selector(askTapped(_:)))
		button.tag = index
		button.bezelStyle = .rounded

		let row = NSStackView(views: [name, status, button])
		row.orientation = .horizontal
		row.alignment = .centerY
		row.spacing = 8
		row.distribution = .fill
		row.widthAnchor.constraint(equalToConstant: 580).isActive = true
		return row
	}

	private func setStatus(_ index: Int, _ text: String) {
		DispatchQueue.main.async {
			guard index < self.statusLabels.count else { return }
			self.statusLabels[index].stringValue = text
			NSLog("TCCProbe result: %@ = %@", self.names[index], text)
		}
	}

	@objc private func askTapped(_ sender: NSButton) {
		ask(sender.tag)
	}

	@objc private func askAllTapped() {
		for index in names.indices {
			DispatchQueue.main.asyncAfter(deadline: .now() + Double(index) * 0.8) {
				self.ask(index)
			}
		}
	}

	@objc private func openPrivacySettings() {
		let url = URL(string: "x-apple.systempreferences:com.apple.settings.PrivacySecurity.extension")!
		NSWorkspace.shared.open(url)
	}

	// MARK: - Requests

	private func ask(_ index: Int) {
		switch names[index] {
		case "Camera":
			setStatus(index, "waiting for answer…")
			AVCaptureDevice.requestAccess(for: .video) { granted in
				self.setStatus(index, granted ? "allowed" : "denied")
			}

		case "Microphone":
			setStatus(index, "waiting for answer…")
			AVCaptureDevice.requestAccess(for: .audio) { granted in
				self.setStatus(index, granted ? "allowed" : "denied")
			}

		case "Screen Recording":
			setStatus(index, "waiting for answer…")
			DispatchQueue.global().async {
				let granted = CGPreflightScreenCaptureAccess() || CGRequestScreenCaptureAccess()
				self.setStatus(index, granted ? "allowed" : "denied — enable in Privacy settings, then relaunch")
			}

		case "Accessibility":
			let key = kAXTrustedCheckOptionPrompt.takeUnretainedValue() as String
			let options = [key: true] as CFDictionary
			if AXIsProcessTrustedWithOptions(options) {
				setStatus(index, "allowed")
			} else {
				setStatus(index, "prompted — enable in Privacy settings, then relaunch")
				DispatchQueue.main.asyncAfter(deadline: .now() + 2) {
					if AXIsProcessTrusted() { self.setStatus(index, "allowed") }
				}
			}

		case "Full Disk Access":
			// There is no FDA prompt API: reading the TCC database is the test.
			DispatchQueue.global().async {
				let path = "/Library/Application Support/com.apple.TCC/TCC.db"
				let fd = open(path, O_RDONLY)
				let granted = fd >= 0
				if fd >= 0 { close(fd) }
				self.setStatus(index, granted ? "granted (TCC.db readable)"
											  : "not granted — add the app in Privacy settings")
			}

		case "Contacts":
			setStatus(index, "waiting for answer…")
			CNContactStore().requestAccess(for: .contacts) { granted, error in
				self.setStatus(index, granted ? "allowed" : "denied \(error?.localizedDescription ?? "")")
			}

		case "Calendar":
			setStatus(index, "waiting for answer…")
			let store = EKEventStore()
			eventStore = store
			if #available(macOS 14.0, *) {
				store.requestFullAccessToEvents { granted, error in
					self.setStatus(index, granted ? "allowed" : "denied \(error?.localizedDescription ?? "")")
				}
			} else {
				store.requestAccess(to: .event) { granted, error in
					self.setStatus(index, granted ? "allowed" : "denied \(error?.localizedDescription ?? "")")
				}
			}

		case "Reminders":
			setStatus(index, "waiting for answer…")
			let store = EKEventStore()
			eventStore = store
			if #available(macOS 14.0, *) {
				store.requestFullAccessToReminders { granted, error in
					self.setStatus(index, granted ? "allowed" : "denied \(error?.localizedDescription ?? "")")
				}
			} else {
				store.requestAccess(to: .reminder) { granted, error in
					self.setStatus(index, granted ? "allowed" : "denied \(error?.localizedDescription ?? "")")
				}
			}

		case "Photos":
			setStatus(index, "waiting for answer…")
			PHPhotoLibrary.requestAuthorization(for: .readWrite) { status in
				self.setStatus(index, status == .authorized || status == .limited ? "allowed" : "denied (\(status.rawValue))")
			}

		case "Location":
			setStatus(index, "waiting for answer…")
			let manager = CLLocationManager()
			manager.delegate = self
			locationManager = manager
			manager.requestWhenInUseAuthorization()

		case "Bluetooth":
			setStatus(index, "waiting for answer…")
			centralManager = CBCentralManager(delegate: self, queue: .main)

		case "Automation (Apple Events)":
			setStatus(index, "waiting for answer…")
			DispatchQueue.global().async {
				var error: NSDictionary?
				let script = NSAppleScript(source: "tell application \"System Events\" to get name of first process")
				_ = script?.executeAndReturnError(&error)
				if let error = error {
					let message = error[NSAppleScript.errorMessage] as? String ?? "refused"
					self.setStatus(index, "denied — \(message)")
				} else {
					self.setStatus(index, "allowed")
				}
			}

		case "Local Network":
			setStatus(index, "browsing Bonjour…")
			let browser = NWBrowser(for: .bonjour(type: "_http._tcp", domain: nil), using: .tcp)
			browser.stateUpdateHandler = { state in
				switch state {
				case .ready:
					self.setStatus(index, "browsing — answer the Local Network prompt if shown")
				case .failed(let error):
					self.setStatus(index, "failed — \(error.localizedDescription)")
				default:
					break
				}
			}
			browser.start(queue: .main)
			self.browser = browser

		default:
			break
		}
	}

	// MARK: - Delegates

	func locationManagerDidChangeAuthorization(_ manager: CLLocationManager) {
		let index = names.firstIndex(of: "Location")!
		let text: String
		switch manager.authorizationStatus {
		case .authorizedAlways: text = "allowed (always)"
		case .authorizedWhenInUse: text = "allowed (while using)"
		case .denied: text = "denied"
		case .restricted: text = "restricted"
		case .notDetermined: text = "waiting for answer…"
		@unknown default: text = "unknown"
		}
		setStatus(index, text)
	}

	func centralManagerDidUpdateState(_ central: CBCentralManager) {
		let index = names.firstIndex(of: "Bluetooth")!
		let text: String
		switch central.authorization {
		case .allowedAlways: text = "allowed"
		case .denied: text = "denied"
		case .restricted: text = "restricted"
		case .notDetermined: text = "waiting for answer…"
		@unknown default: text = "unknown"
		}
		setStatus(index, text)
	}
}

let app = NSApplication.shared
let delegate = AppDelegate()
app.delegate = delegate
app.setActivationPolicy(.regular)
app.run()
