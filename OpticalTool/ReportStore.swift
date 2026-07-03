import SwiftUI
import Combine

struct MeasurementReport: Codable, Identifiable {
    let id: String
    let date: Date
    let measurements: FrameMeasurements
    let imageFileName: String

    // Customer info
    var customerName: String = ""
    var customerPhone: String = ""
    var notes: String = ""

    var imageURL: URL {
        ReportStore.reportsDirectory.appendingPathComponent(imageFileName)
    }
}

class ReportStore: ObservableObject {
    static let reportsDirectory: URL = {
        let docs = FileManager.default.urls(for: .documentDirectory, in: .userDomainMask)[0]
        let dir = docs.appendingPathComponent("Reports", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    private static let manifestURL = reportsDirectory.appendingPathComponent("manifest.json")

    @Published var reports: [MeasurementReport] = []

    init() {
        load()
    }

    func load() {
        guard let data = try? Data(contentsOf: Self.manifestURL),
              let list = try? JSONDecoder().decode([MeasurementReport].self, from: data) else {
            reports = []
            return
        }
        reports = list.sorted { $0.date > $1.date }
    }

    func save(_ report: MeasurementReport) {
        reports.insert(report, at: 0)
        persist()
    }

    func update(_ report: MeasurementReport) {
        guard let idx = reports.firstIndex(where: { $0.id == report.id }) else { return }
        reports[idx] = report
        persist()
    }

    func delete(_ report: MeasurementReport) {
        try? FileManager.default.removeItem(at: report.imageURL)
        reports.removeAll { $0.id == report.id }
        persist()
    }

    func deleteAll() {
        for r in reports {
            try? FileManager.default.removeItem(at: r.imageURL)
        }
        reports.removeAll()
        persist()
    }

    private func persist() {
        guard let data = try? JSONEncoder().encode(reports) else { return }
        try? data.write(to: Self.manifestURL)
    }

    static func saveImage(_ image: UIImage, fileName: String) {
        let url = reportsDirectory.appendingPathComponent(fileName)
        if let data = image.jpegData(compressionQuality: 0.85) {
            try? data.write(to: url)
        }
    }
}
