import Foundation
import Vision

// Check the rendered screen without giving the app server credentials.
let screenshot = URL(fileURLWithPath: CommandLine.arguments[1])
let request = VNRecognizeTextRequest()
request.usesLanguageCorrection = false
try VNImageRequestHandler(url: screenshot).perform([request])
let labels = (request.results ?? []).compactMap { $0.topCandidates(1).first?.string.lowercased() }
guard labels.contains("add your first torrent client"),
	labels.contains("add deluge server"),
	!labels.contains(where: { $0.contains("qbittorrent") })
else { exit(1) }
