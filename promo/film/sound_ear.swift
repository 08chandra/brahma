// A trained listener: Apple's built-in sound classifier says what each file sounds like. ear [window seconds] FILE...
import SoundAnalysis
import AVFoundation
class Ear: NSObject, SNResultsObserving {
  var sum: [String: Double] = [:], n = 0.0, lines: [String] = []
  func request(_ r: SNRequest, didProduce result: SNResult) {
    guard let c = result as? SNClassificationResult else { return }
    n += 1; for k in c.classifications { sum[k.identifier] = max(sum[k.identifier] ?? 0, k.confidence) }
    lines.append(String(format: "  %5.2f ", c.timeRange.start.seconds) + c.classifications.prefix(6).map { String(format: "%@ %.2f", $0.identifier, $0.confidence) }.joined(separator: ", "))
  }
}
var a = Array(CommandLine.arguments.dropFirst()); var w = 1.0
if a.first == "list" { let q = try SNClassifySoundRequest(classifierIdentifier: .version1); print(q.knownClassifications.joined(separator: " ")); exit(0) }
if let f = Double(a.first ?? "") { w = f; a.removeFirst() }
var want: [String] = []; if a.first == "-t" { want = a[1].split(separator: ",").map(String.init); a.removeFirst(2) }
let verbose = a.first == "-v"; if verbose { a.removeFirst() }
for p in a {
  let q = try SNClassifySoundRequest(classifierIdentifier: .version1); q.windowDuration = CMTime(seconds: w, preferredTimescale: 48000); q.overlapFactor = 0.75
  let e = Ear(), z = try SNAudioFileAnalyzer(url: URL(fileURLWithPath: p)); try z.add(q, withObserver: e); z.analyze()
  let top = e.sum.sorted { $0.value > $1.value }.prefix(want.isEmpty ? 7 : 4).map { String(format: "%@ %.2f", $0.key, $0.value) }.joined(separator: ", ")
  print((p as NSString).lastPathComponent.padding(toLength: 22, withPad: " ", startingAt: 0) + (want.isEmpty ? "" : want.map { String(format: "%@ %.2f", $0, e.sum[$0] ?? 0) }.joined(separator: " ") + "  | ") + top); if verbose { e.lines.forEach { print($0) } }
}
